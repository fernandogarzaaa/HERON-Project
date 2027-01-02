//! Scheduled jobs running side by side, a few at a time, so a slow one holds up neither the other
//! reminders nor the scheduler's own upkeep (the brief, the watchers, crash recovery, health notes).
//!
//! The scheduler loop owns the pool. Dropping the loop drops the pool, which cancels its jobs, as
//! cancelling the loop always has.

use crate::app::App;
use crate::job_opts::JobOpts;
use crate::store::Schedule;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use tokio::task::{Id, JoinSet};

/// Scheduled jobs that may run at once. Each can hold a model call and a shell, so this is small.
pub const MAX_RUNNING: usize = 3;

/// The `job_runs` note, and the owner's inbox note, for a job that ended by panicking.
const CRASHED: &str = "This job stopped because of an error inside Heron. It was not started again.";

struct Running {
    schedule: i64,
    name: String,
    run: i64,
}

#[derive(Default)]
pub struct JobPool {
    tasks: JoinSet<()>,
    running: HashMap<Id, Running>,
}

/// Each job with the one whose last result it reads. That one comes first when both are due, whichever
/// was due earlier. Its last result also says when it failed. Jobs that read each other keep their order.
fn in_order(due: Vec<Schedule>) -> Vec<(Schedule, Option<i64>)> {
    let mut left: Vec<_> = due.into_iter().map(|job| {
        let source = JobOpts::from_stored(&job.workflow).context_from.filter(|id| *id != job.id);
        (job, source)
    }).collect();
    let mut out = Vec::with_capacity(left.len());
    while !left.is_empty() {
        let next = left.iter().position(|(_, source)| !left.iter().any(|(job, _)| Some(job.id) == *source)).unwrap_or(0);
        out.push(left.remove(next));
    }
    out
}

impl JobPool {
    /// Start what is due, up to [`MAX_RUNNING`] at once, and return how many started. A job stays
    /// due, unclaimed, while the pool is full, while its own last run is still going, or while the
    /// job whose result it reads is running or waiting ahead of it.
    pub fn start_due(&mut self, app: &Arc<App>) -> usize {
        self.reap(app);
        let mut busy: HashSet<i64> = self.running.values().map(|r| r.schedule).collect();
        let mut started = 0;
        for (job, source) in in_order(app.due_jobs()) {
            if self.running.len() >= MAX_RUNNING || busy.contains(&job.id) || source.is_some_and(|id| busy.contains(&id)) {
                // Waiting counts as busy, so a job that reads this one's result waits behind it.
                busy.insert(job.id);
                continue;
            }
            // Read before every start: pausing stops the next job, not the ones already running.
            if app.paused() {
                break;
            }
            // Before the claim: a job this Heron leaves behind stays due for the next one.
            let Some(turn) = app.turns.begin() else { break };
            let Some(run) = app.claim_job(&job) else { continue };
            busy.insert(job.id);
            let entry = Running { schedule: job.id, name: job.name.clone(), run };
            let app = app.clone();
            let task = self.tasks.spawn(async move {
                let _turn = turn;
                app.run_claimed_job(&job, run).await
            });
            self.running.insert(task.id(), entry);
            started += 1;
        }
        started
    }

    /// Wait for a running job to end. Never returns while nothing is running.
    pub async fn job_ended(&mut self, app: &App) {
        match self.tasks.join_next_with_id().await {
            Some(ended) => self.settle(app, ended),
            None => std::future::pending().await,
        }
    }

    pub fn running(&self) -> usize {
        self.running.len()
    }

    fn reap(&mut self, app: &App) {
        while let Some(ended) = self.tasks.try_join_next_with_id() {
            self.settle(app, ended);
        }
    }

    /// Forget a job that ended. One that panicked could not close its own record, so it is closed here.
    fn settle(&mut self, app: &App, ended: Result<(Id, ()), tokio::task::JoinError>) {
        let (id, crashed) = match &ended {
            Ok((id, ())) => (*id, false),
            Err(e) => (e.id(), e.is_panic()),
        };
        let Some(job) = self.running.remove(&id) else { return };
        if crashed {
            app.job_crashed(job.schedule, &job.name, job.run, CRASHED);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;
    use crate::llm::{ChatRequest, ChatResponse, DeltaFn, Llm, Message};
    use crate::store::Store;
    use std::sync::Mutex;
    use std::time::Duration;

    /// A model that answers a job at once, unless its prompt says `slow` (it waits to be released)
    /// or `crash` (it panics). It keeps the prompts it was sent.
    #[derive(Default)]
    struct JobModel {
        release: tokio::sync::Notify,
        prompts: Mutex<Vec<String>>,
    }

    impl JobModel {
        fn asked(&self, text: &str) -> usize {
            self.prompts.lock().unwrap().iter().filter(|p| p.contains(text)).count()
        }
    }

    #[async_trait::async_trait]
    impl Llm for JobModel {
        async fn chat(&self, req: ChatRequest, _on_delta: DeltaFn<'_>) -> anyhow::Result<ChatResponse> {
            let prompt = format!("{:?}", req.messages.last().unwrap());
            self.prompts.lock().unwrap().push(prompt.clone());
            if prompt.contains("slow") {
                self.release.notified().await;
            }
            assert!(!prompt.contains("crash"), "the model blew up");
            Ok(ChatResponse { message: Message::assistant("Done."), usage: Default::default(), model: "jobs".into() })
        }
    }

    async fn app(dir: &std::path::Path) -> (Arc<App>, Arc<JobModel>) {
        let mut cfg = Config { home: dir.join("home"), ..Default::default() };
        cfg.agent.auto_memory = false;
        let model = Arc::new(JobModel::default());
        let app = App::assemble(cfg, dir.join("ws"), Store::in_memory().unwrap(), model.clone()).await.unwrap();
        crate::risk_notice::accept_current(&app.store).unwrap();
        (Arc::new(app), model)
    }

    async fn within<T>(work: impl std::future::Future<Output = T>) -> T {
        tokio::time::timeout(Duration::from_secs(20), work).await.expect("timed out")
    }

    /// Wait until the model was asked about `text`.
    async fn asked(model: &JobModel, text: &str) {
        within(async {
            while model.asked(text) == 0 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
    }

    fn statuses(app: &App) -> Vec<(String, String)> {
        let mut rows: Vec<_> = app.store.job_runs(20).unwrap().into_iter().map(|r| (r.0, r.4)).collect();
        rows.sort();
        rows
    }

    #[tokio::test]
    async fn a_heron_that_leaves_finishes_its_job_and_leaves_the_next_one_due() {
        let dir = tempfile::tempdir().unwrap();
        let (app, model) = app(dir.path()).await;
        let mut jobs = JobPool::default();
        app.store.add_schedule("slow one", "0 9 * * *", "slow", 1, "").unwrap();
        assert_eq!(jobs.start_due(&app), 1);
        while model.asked("slow") == 0 {
            tokio::task::yield_now().await;
        }
        let leaving = tokio::spawn({
            let turns = app.turns.clone();
            async move { turns.leave().await }
        });
        while app.turns.begin().is_some() {
            tokio::task::yield_now().await;
        }
        let late = app.store.add_schedule("late one", "0 9 * * *", "late", 1, "").unwrap();
        assert_eq!(jobs.start_due(&app), 0);
        assert!(!leaving.is_finished(), "the running job is not cut off");
        model.release.notify_one();
        jobs.job_ended(&app).await;
        leaving.await.unwrap();
        assert_eq!(app.store.job_runs(10).unwrap().len(), 1, "the late job was never claimed");
        let due: Vec<i64> = app.store.due_schedules(crate::util::now_ts()).unwrap().iter().map(|j| j.id).collect();
        assert_eq!(due, [late], "so the next Heron runs it, once");
    }

    #[tokio::test]
    async fn a_slow_job_does_not_hold_up_another_reminder_or_the_rest_of_the_tick() {
        let dir = tempfile::tempdir().unwrap();
        let (app, model) = app(dir.path()).await;
        app.store.add_schedule("report", "", "slow report", 1, "").unwrap();
        app.store.add_schedule("stretch", "", "stretch now", 2, "").unwrap();
        let mut jobs = JobPool::default();
        assert!(within(app.scheduler_tick(&mut jobs)).await, "the tick ends while the slow job runs");
        asked(&model, "slow report").await;
        within(jobs.job_ended(&app)).await;
        assert_eq!(jobs.running(), 1, "the reminder ended first; the report is still going");
        let titles: Vec<String> = app.store.inbox(true, 10).unwrap().into_iter().map(|i| i.title).collect();
        assert_eq!(titles, ["stretch"]);
        model.release.notify_one();
        within(jobs.job_ended(&app)).await;
        assert_eq!(statuses(&app), [("report".to_string(), "ok".to_string()), ("stretch".into(), "ok".into())]);
    }

    #[tokio::test]
    async fn a_full_pool_leaves_the_next_job_due_and_a_freed_place_takes_it() {
        let dir = tempfile::tempdir().unwrap();
        let (app, model) = app(dir.path()).await;
        for i in 0..MAX_RUNNING {
            app.store.add_schedule(&format!("s{i}"), "", &format!("slow {i}"), 1, "").unwrap();
        }
        let last = app.store.add_schedule("last", "", "quick", 2, "").unwrap();
        let mut jobs = JobPool::default();
        assert_eq!(jobs.start_due(&app), MAX_RUNNING);
        assert_eq!(jobs.start_due(&app), 0);
        let waiting = app.store.get_schedule(last).unwrap();
        assert_eq!((waiting.enabled, waiting.next_run, waiting.last_run), (true, Some(2), None), "it is still due, not claimed");
        asked(&model, "slow 0").await;
        model.release.notify_one();
        within(jobs.job_ended(&app)).await;
        assert_eq!(jobs.start_due(&app), 1);
        asked(&model, "quick").await;
    }

    #[tokio::test]
    async fn a_job_never_overlaps_its_own_last_run() {
        let dir = tempfile::tempdir().unwrap();
        let (app, model) = app(dir.path()).await;
        let id = app.store.add_schedule("poll", "* * * * *", "slow poll", 1, "").unwrap();
        let mut jobs = JobPool::default();
        assert_eq!(jobs.start_due(&app), 1);
        asked(&model, "slow poll").await;
        app.store.advance_schedule(id, Some(1)).unwrap();
        assert_eq!(jobs.start_due(&app), 0, "due again while it still runs");
        model.release.notify_one();
        within(jobs.job_ended(&app)).await;
        assert_eq!(jobs.start_due(&app), 1, "and it runs once that one ends");
    }

    #[tokio::test]
    async fn a_job_that_reads_anothers_result_waits_for_it() {
        let dir = tempfile::tempdir().unwrap();
        let (app, model) = app(dir.path()).await;
        let first = app.store.add_schedule("collect", "", "slow collect", 1, "").unwrap();
        let workflow = serde_json::json!({"context_from": first, "steps": [{"id": "sum", "do": "ask", "prompt": "summarise {{ trigger.event }}"}]}).to_string();
        crate::workflow::Workflow::parse(&serde_json::from_str(&workflow).unwrap()).unwrap();
        let second = app.store.add_schedule("summary", "", "", 2, "").unwrap();
        app.store.set_schedule_workflow(second, &workflow).unwrap();
        let mut jobs = JobPool::default();
        assert_eq!(jobs.start_due(&app), 1, "only the job it reads from starts");
        asked(&model, "slow collect").await;
        model.release.notify_one();
        within(jobs.job_ended(&app)).await;
        assert_eq!(jobs.start_due(&app), 1);
        within(jobs.job_ended(&app)).await;
        assert_eq!(model.asked("summarise"), 1);
        assert!(model.prompts.lock().unwrap().iter().any(|p| p.contains("summarise") && p.contains("Done.")), "it read the finished result");
    }

    /// After a computer was off for a while, both can be overdue in any order.
    #[tokio::test]
    async fn a_job_waits_for_the_one_it_reads_from_whichever_was_due_first() {
        for (collect_due, summary_due) in [(2, 1), (1, 1)] {
            let dir = tempfile::tempdir().unwrap();
            let (app, model) = app(dir.path()).await;
            let second = app.store.add_schedule("summary", "", "", summary_due, "").unwrap();
            let first = app.store.add_schedule("collect", "", "slow collect", collect_due, "").unwrap();
            let reads = |id: i64| serde_json::json!({"context_from": id, "steps": [{"id": "sum", "do": "ask", "prompt": "summarise {{ trigger.event }}"}]}).to_string();
            app.store.set_schedule_workflow(second, &reads(first)).unwrap();
            let mut jobs = JobPool::default();
            assert_eq!(jobs.start_due(&app), 1);
            asked(&model, "slow collect").await;
            model.release.notify_one();
            within(jobs.job_ended(&app)).await;
            assert_eq!(jobs.start_due(&app), 1);
            within(jobs.job_ended(&app)).await;
            assert!(model.prompts.lock().unwrap().iter().any(|p| p.contains("summarise") && p.contains("Done.")));

            // Two that read each other still run, in the order they were due.
            let (a, b) = (app.store.add_schedule("a", "", "", 1, "").unwrap(), app.store.add_schedule("b", "", "", 2, "").unwrap());
            app.store.set_schedule_workflow(a, &reads(b)).unwrap();
            app.store.set_schedule_workflow(b, &reads(a)).unwrap();
            assert_eq!(jobs.start_due(&app), 1);
            within(jobs.job_ended(&app)).await;
            assert_eq!(jobs.start_due(&app), 1);
            within(jobs.job_ended(&app)).await;
        }
    }

    #[tokio::test]
    async fn pausing_starts_nothing_more_and_resuming_runs_what_waited() {
        let dir = tempfile::tempdir().unwrap();
        let (app, model) = app(dir.path()).await;
        app.store.add_schedule("report", "", "slow report", 1, "").unwrap();
        let mut jobs = JobPool::default();
        assert_eq!(jobs.start_due(&app), 1);
        asked(&model, "slow report").await;
        app.store.add_schedule("stretch", "", "stretch now", 2, "").unwrap();
        app.set_paused(true);
        assert_eq!(jobs.start_due(&app), 0);
        app.set_paused(false);
        assert_eq!(jobs.start_due(&app), 1);
    }

    #[tokio::test]
    async fn a_job_that_panics_is_closed_and_reported_and_the_pool_goes_on() {
        let dir = tempfile::tempdir().unwrap();
        let (app, _model) = app(dir.path()).await;
        app.store.add_schedule("bad", "", "crash please", 1, "").unwrap();
        let mut jobs = JobPool::default();
        assert_eq!(jobs.start_due(&app), 1);
        within(jobs.job_ended(&app)).await;
        assert_eq!(jobs.running(), 0);
        assert_eq!(statuses(&app), [("bad".to_string(), "failed".to_string())]);
        assert_eq!(app.store.inbox(true, 10).unwrap()[0].body, CRASHED);
        app.store.add_schedule("good", "", "quick", 1, "").unwrap();
        assert_eq!(jobs.start_due(&app), 1);
    }

    #[tokio::test]
    async fn a_job_stuck_for_half_an_hour_is_reported_while_it_is_stuck() {
        let dir = tempfile::tempdir().unwrap();
        let (app, model) = app(dir.path()).await;
        app.store.add_schedule("report", "", "slow report", 1, "").unwrap();
        let mut jobs = JobPool::default();
        assert!(within(app.scheduler_tick(&mut jobs)).await);
        asked(&model, "slow report").await;
        app.store.with_conn(|c| c.execute("UPDATE job_runs SET started_at=started_at-3600", []).map_err(Into::into)).unwrap();
        assert!(within(app.scheduler_tick(&mut jobs)).await);
        assert!(app.store.inbox(true, 10).unwrap().iter().any(|i| i.title == "Stuck job"));
    }
}
