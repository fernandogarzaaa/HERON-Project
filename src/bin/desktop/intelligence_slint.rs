use super::{
    bridge::Bridge,
    intelligence_client::{IntelligenceClient, PlanDraft},
    IntelligenceRow, MainWindow,
};
use anyhow::{bail, Context, Result};
use heron::intelligence::{Check, Criterion, ExecutionDetail, Project};
use serde_json::json;
use slint::{ComponentHandle, ModelRc, VecModel};
use std::sync::{Arc, Mutex};

#[derive(Default, Clone)]
struct Selection {
    project: Option<i64>,
    execution: Option<String>,
    generation: u64,
}

fn rows(values: impl IntoIterator<Item = (String, String)>) -> ModelRc<IntelligenceRow> {
    ModelRc::new(VecModel::from(
        values
            .into_iter()
            .map(|(id, title)| IntelligenceRow {
                id: id.into(),
                title: title.into(),
            })
            .collect::<Vec<_>>(),
    ))
}

fn manual_plan(project_id: Option<i64>, output: &str, expected: &str) -> Result<PlanDraft> {
    if output.trim().is_empty() || expected.trim().is_empty() {
        bail!("Enter the step's text and a nonempty expected result.");
    }
    Ok(PlanDraft {
        project_id,
        workflow: serde_json::from_value(
            json!({"steps":[{"id":"result","do":"set","value":output}]}),
        )?,
        inputs: json!({}),
        criteria: vec![Criterion {
            id: "result-content".into(),
            description: format!("Result contains {expected}"),
            check: Check::OutputContains {
                step: "result".into(),
                text: expected.into(),
            },
        }],
    })
}

fn describe_steps(steps: &[heron::workflow::Step], depth: usize, text: &mut String) {
    use heron::workflow::StepKind;
    for step in steps {
        let action = match &step.kind {
            StepKind::Tool { tool, args } => format!("Call {tool} with {args}"),
            StepKind::Ask { prompt } => format!("Ask owner: {prompt}"),
            StepKind::Agent { prompt } => format!("Ask model: {prompt}"),
            StepKind::Set { value } => format!("Set result: {value}"),
            StepKind::Notify { text, .. } => format!("Notify: {text}"),
            StepKind::Stop { reason } => format!("Stop: {reason}"),
            StepKind::If { condition, .. } => format!("If {condition}"),
            StepKind::ForEach { items, max, .. } => format!("For each {items} (limit {max:?})"),
        };
        text.push_str(&format!("\n{}{}: {}", "  ".repeat(depth), step.id, action));
        match &step.kind {
            StepKind::If {
                then, otherwise, ..
            } => {
                describe_steps(then, depth + 1, text);
                text.push_str("\nOtherwise:");
                describe_steps(otherwise, depth + 1, text);
            }
            StepKind::ForEach { steps, .. } => describe_steps(steps, depth + 1, text),
            _ => {}
        }
    }
}

fn describe(detail: &ExecutionDetail) -> String {
    let e = &detail.execution;
    let mut text = format!("Task {} · {:?}\nCompleted means execution ended; Verified means its checks passed.\nPlan: {}\n",e.task_id,e.phase, e.workflow.steps.iter().map(|s| s.id.clone()).collect::<Vec<_>>().join(" → "));
    describe_steps(&e.workflow.steps, 0, &mut text);
    for criterion in &e.criteria {
        text.push_str(&format!(
            "\nCriterion {}: {} ({:?})",
            criterion.id, criterion.description, criterion.check
        ));
    }
    for step in &detail.steps {
        text.push_str(&format!(
            "\n\nStep {} · {:?}\n{}\nEvidence: {}",
            step.address,
            step.phase,
            step.output,
            step.evidence_ref.as_deref().unwrap_or("Unavailable")
        ));
    }
    for check in &detail.checks {
        let outcome = match check.outcome {
            heron::intelligence::CheckOutcome::Passed => "Machine checked: passed",
            heron::intelligence::CheckOutcome::OwnerConfirmed => {
                "Owner confirmed (not machine checked)"
            }
            heron::intelligence::CheckOutcome::Failed => "Check failed",
            heron::intelligence::CheckOutcome::Unverified => "Unverified",
        };
        text.push_str(&format!(
            "\n\n{} · {}\n{}\nEvidence: {}",
            check.criterion_id,
            outcome,
            check.observed,
            check.evidence_ref.as_deref().unwrap_or("Unavailable")
        ));
    }
    text
}

pub fn bind(window: &MainWindow, bridge: &Bridge) {
    let selection = Arc::new(Mutex::new(Selection::default()));
    let gate = Arc::new(tokio::sync::Mutex::new(()));
    let weak = window.as_weak();
    let client = IntelligenceClient(bridge.client().clone());
    let worker = bridge.clone();
    let callback_selection = selection.clone();
    let callback_client = client.clone();
    let callback_weak = weak.clone();
    let callback_gate = gate.clone();
    window.on_intelligence_action(move |action, a, b, c| {
        let action = action.to_string();
        let a = a.to_string();
        let b = b.to_string();
        let c = c.to_string();
        let selection = callback_selection.clone();
        let client = callback_client.clone();
        let weak = callback_weak.clone();
        let gate = callback_gate.clone();
        {
            let mut s = selection.lock().unwrap();
            s.generation += 1;
            if action == "project" {
                s.project = a.parse().ok();
                s.execution = None;
            }
            if action == "execution" {
                s.execution = Some(a.clone());
            }
        }
        worker.spawn(async move {
            let _guard = gate.lock().await;
            let result: Result<()> = async {
                match action.as_str() {
                    "refresh" | "project" | "execution" => {}
                    "create-project" => {
                        let p = client.create_project(&b, &c).await?;
                        selection.lock().unwrap().project = Some(p.id);
                    }
                    "update-project" | "archive-project" => {
                        let id = a.parse::<i64>().context("Select a project")?;
                        let mut p: Project = client
                            .projects()
                            .await?
                            .into_iter()
                            .find(|p| p.id == id)
                            .context("Project no longer exists")?;
                        if action == "archive-project" {
                            p.archived = true;
                        } else {
                            p.name = b;
                            p.summary = c;
                        }
                        client.update_project(&p).await?;
                    }
                    "add-context" => {
                        client
                            .add_context(a.parse()?, serde_json::from_value(json!(b))?, &c, None)
                            .await?;
                    }
                    "remove-context" => {
                        client.remove_context(a.parse()?, b.parse()?).await?;
                    }
                    "plan" | "propose" => {
                        let project = selection.lock().unwrap().project;
                        let task = a.parse().context("Enter a task number from Tasks")?;
                        let e = if action == "plan" {
                            client
                                .create_plan(task, &manual_plan(project, &b, &c)?)
                                .await?
                        } else {
                            client.propose_plan(task, project, &b).await?
                        };
                        selection.lock().unwrap().execution = Some(e.id);
                    }
                    "edit-plan" => {
                        let project = selection.lock().unwrap().project;
                        client.edit_plan(&a, &manual_plan(project, &b, &c)?).await?;
                    }
                    "start" | "resume" | "cancel" => {
                        client.transition(&a, &action).await?;
                    }
                    _ => bail!("Unknown action"),
                }
                refresh(&client, &weak, &selection).await
            }
            .await;
            if let Err(error) = result {
                let message = format!("{error:#}");
                let _ =
                    weak.upgrade_in_event_loop(move |w| w.set_intelligence_error(message.into()));
            }
        });
    });
    bridge.spawn(async move {
        let mut timer = tokio::time::interval(std::time::Duration::from_secs(3));
        loop {
            timer.tick().await;
            if weak.upgrade_in_event_loop(|_| {}).is_err() {
                break;
            }
            if selection.lock().unwrap().execution.is_none() {
                continue;
            }
            let _guard = gate.lock().await;
            if let Err(error) = refresh(&client, &weak, &selection).await {
                let message = format!("Refresh failed: {error:#}");
                let _ =
                    weak.upgrade_in_event_loop(move |w| w.set_intelligence_error(message.into()));
            }
        }
    });
}

async fn refresh(
    client: &IntelligenceClient,
    weak: &slint::Weak<MainWindow>,
    selection: &Arc<Mutex<Selection>>,
) -> Result<()> {
    let chosen = selection.lock().unwrap().clone();
    let projects = client.projects().await?;
    let executions = client.executions(chosen.project).await?;
    let entries = if let Some(id) = chosen.project {
        client.context(id).await?
    } else {
        vec![]
    };
    let detail = if let Some(id) = &chosen.execution {
        Some(client.execution(id).await?)
    } else {
        None
    };
    let guard = selection.clone();
    weak.upgrade_in_event_loop(move |w| {
        if guard.lock().unwrap().generation != chosen.generation {
            return;
        }
        w.set_intelligence_projects(rows(projects.into_iter().map(|p| {
            (
                p.id.to_string(),
                format!(
                    "{}{} — {}",
                    p.name,
                    if p.archived { " (archived)" } else { "" },
                    p.summary
                ),
            )
        })));
        w.set_intelligence_entries(rows(
            entries
                .into_iter()
                .map(|e| (e.id.to_string(), format!("{:?}: {}", e.kind, e.content))),
        ));
        w.set_intelligence_executions(rows(executions.into_iter().map(|e| {
            (
                e.id.clone(),
                format!("Task {} · {:?} · {}", e.task_id, e.phase, e.id),
            )
        })));
        w.set_intelligence_project(
            chosen
                .project
                .map(|id| id.to_string())
                .unwrap_or_default()
                .into(),
        );
        w.set_intelligence_execution(chosen.execution.unwrap_or_default().into());
        w.set_intelligence_detail(
            detail
                .as_ref()
                .map(describe)
                .unwrap_or_else(|| {
                    "Select an execution to inspect its plan, checks and evidence.".into()
                })
                .into(),
        );
        w.set_intelligence_error("".into());
    })
    .map_err(|e| anyhow::anyhow!("{e}"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn evidence_is_rendered_and_completion_is_not_verification() {
        let d: ExecutionDetail = serde_json::from_str(include_str!(
            "../../../tests/fixtures/api/intelligence/execution-detail.json"
        ))
        .unwrap();
        let text = describe(&d);
        assert!(text.contains("Machine checked: passed"));
        assert!(text.contains("The milestone is Friday."));
        assert!(text.contains("Evidence: step:draft"));
        assert!(text.contains("Completed means execution ended"));
    }
    #[test]
    fn manual_plan_requires_meaningful_check() {
        assert!(manual_plan(None, "hello", "").is_err());
        let plan = manual_plan(Some(9), "hello", "hello").unwrap();
        assert_eq!(plan.project_id, Some(9));
        assert_eq!(plan.criteria.len(), 1);
    }
}
