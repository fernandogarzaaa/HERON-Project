use super::ChatResponse;
use crate::spending::routes;
use crate::store::Store;
use crate::trace::{ModelAttempt, UsageView};
use anyhow::Result;
use std::cell::RefCell;
use std::time::Instant;

struct Meter {
    store: Store,
    provider: String,
    paid: bool,
    active: Option<Request>,
}

struct Request {
    start: Instant,
    requested: Option<String>,
    wire: Option<Wire>,
}

#[derive(Clone, Copy)]
pub(crate) struct ReportedTokens {
    pub input: bool,
    pub output: bool,
}

#[derive(Default)]
pub(super) struct FinalCounts {
    input: u64,
    output: u64,
}

impl FinalCounts {
    pub(super) fn observe(&mut self, input: u64, output: u64) -> Result<()> {
        anyhow::ensure!(input >= self.input && output >= self.output, "The comparison received conflicting final token counts.");
        self.input = input;
        self.output = output;
        Ok(())
    }
}

struct Wire {
    reported: Option<String>,
    tokens: ReportedTokens,
    complete: bool,
}

tokio::task_local! {
    static CURRENT: RefCell<Option<Meter>>;
}

fn with_meter<T>(f: impl FnOnce(&mut Meter) -> T) -> Option<T> {
    CURRENT.try_with(|slot| slot.borrow_mut().as_mut().map(f)).ok().flatten()
}

pub(super) fn received(reported: &str, tokens: ReportedTokens, complete: bool) {
    with_meter(|m| {
        if let Some(active) = m.active.as_mut() {
            active.wire = Some(Wire {
                reported: (!reported.trim().is_empty()).then(|| routes::identifier(reported)),
                tokens,
                complete,
            });
        }
    });
}

pub(super) fn failed(mut receipt: Option<ChatResponse>) -> Result<()> {
    with_meter(|m| {
        let wire = m.active.as_ref().and_then(|r| r.wire.as_ref());
        let complete = wire.is_some_and(|w| w.complete);
        if let (Some(reply), Some(w)) = (&mut receipt, wire) {
            if !w.tokens.input {
                reply.usage.prompt_tokens = 0;
                reply.usage.cache_read_tokens = 0;
                reply.usage.cache_creation_tokens = 0;
            }
            if !w.tokens.output {
                reply.usage.completion_tokens = 0;
            }
        }
        let asked = m.end(receipt.as_ref());
        let (Some(asked), Some(reply)) = (asked, receipt) else { return Ok(()) };
        let cost = crate::spend_guardrails::note_unanswered(&m.store, &m.provider, &asked, &reply, complete);
        crate::spending::check_failed_charge(&m.store, cost)
    }).unwrap_or(Ok(()))
}

pub(super) fn starting(model: &str, retry: bool) -> Result<()> {
    with_meter(|m| {
        if retry && m.paid {
            routes::before(&m.store, &m.provider, model)?;
        }
        m.active = Some(Request { start: Instant::now(), requested: Some(model.into()), wire: None });
        Ok(())
    }).unwrap_or(Ok(()))
}

pub(crate) async fn price_retries(
    store: Option<&Store>,
    provider: &str,
    billed: &mut Option<String>,
    call: impl std::future::Future<Output = Result<ChatResponse>>,
) -> Result<(ChatResponse, Option<ReportedTokens>)> {
    let meter = store.map(|store| Meter {
        store: store.clone(),
        provider: provider.into(),
        paid: billed.is_some(),
        active: Some(Request { start: Instant::now(), requested: billed.clone(), wire: None }),
    });
    CURRENT.scope(RefCell::new(meter), async {
        let response = call.await;
        let tokens = with_meter(|m| {
            let fields = m.active.as_ref().and_then(|r| r.wire.as_ref()).map(|w| w.tokens);
            *billed = m.end(response.as_ref().ok());
            fields
        }).flatten();
        response.map(|reply| (reply, tokens))
    }).await
}

impl Meter {
    fn end(&mut self, reply: Option<&ChatResponse>) -> Option<String> {
        let req = self.active.take()?;
        let elapsed_ms = req.start.elapsed().as_millis() as u64;
        let asked = req.requested.as_deref().unwrap_or_default();
        let reported = match &req.wire {
            Some(w) => w.reported.clone(),
            None => reply.map(|r| routes::identifier(&r.model)),
        };
        if self.paid && reported.as_deref().is_some_and(|id| routes::observe(&self.store, &self.provider, asked, id).is_err()) {
            let _ = self.store.add_inbox("Model price warning", "The last model could not be saved. Check Usage before sending more work.");
        }
        if let Some(run) = crate::agent::current_run() {
            let has_counts = req.wire.as_ref().is_some_and(|w| w.tokens.input || w.tokens.output);
            let usage = reply.map(|r| &r.usage).filter(|u| has_counts || u.prompt_tokens != 0 || u.completion_tokens != 0);
            let to = routes::destination(&self.provider, asked, reported.as_deref().unwrap_or_default());
            let price = if self.paid { routes::verified_price(&self.store, asked, to).ok().flatten() } else { None };
            let status = match reply {
                None => "failed",
                Some(_) if !self.paid => "unmetered",
                Some(_) if usage.is_none() || req.wire.is_some_and(|w| !w.complete) => "missing_usage",
                Some(_) if price.is_none() => "unpriced",
                Some(_) => "priced",
            };
            let estimate_micros = if status == "priced" { price.as_ref().zip(usage).map(|(p, u)| p.micros(u)) } else { None };
            let attempt = ModelAttempt {
                provider: crate::trace::redact::text(&self.provider),
                requested: req.requested.as_deref().map(routes::identifier),
                billable: price.map(|_| routes::identifier(to)),
                reported,
                usage: usage.map(UsageView::from),
                elapsed_ms,
                status: status.into(),
                estimate_micros,
            };
            crate::trace::note_attempt(&self.store, &run.run_id, attempt);
        }
        req.requested.filter(|_| self.paid)
    }
}
