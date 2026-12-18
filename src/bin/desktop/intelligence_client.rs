use super::bridge::HeronClient;
use anyhow::{bail, Result};
use heron::intelligence::{ContextEntry, Criterion, Execution, ExecutionDetail, Project};
use reqwest::Method;
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Clone)]
pub struct IntelligenceClient(pub HeronClient);

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlanDraft {
    pub project_id: Option<i64>,
    pub workflow: heron::workflow::Workflow,
    pub inputs: Value,
    pub criteria: Vec<Criterion>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct MemoryExplanation {
    pub memory: Value,
    pub history: Vec<String>,
    pub basis: String,
    pub evidence_refs: Vec<Value>,
    pub evidence_status: String,
}

#[derive(Deserialize)]
struct Projects {
    projects: Vec<Project>,
}
#[derive(Deserialize)]
struct Context {
    entries: Vec<ContextEntry>,
}
#[derive(Deserialize)]
struct Executions {
    executions: Vec<Execution>,
}
#[derive(Deserialize)]
struct Binding {
    project_id: Option<i64>,
}
#[derive(Deserialize)]
struct NewSession {
    id: String,
}

fn segment(value: &str) -> String {
    value
        .bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

impl IntelligenceClient {
    async fn request<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
    ) -> Result<T> {
        Ok(serde_json::from_value(
            self.0.api(method, path, body).await?,
        )?)
    }
    pub async fn projects(&self) -> Result<Vec<Project>> {
        Ok(self
            .request::<Projects>(Method::GET, "/api/projects", None)
            .await?
            .projects)
    }
    pub async fn create_project(&self, name: &str, summary: &str) -> Result<Project> {
        self.request(
            Method::POST,
            "/api/projects",
            Some(json!({"name":name,"summary":summary})),
        )
        .await
    }
    pub async fn update_project(&self, project: &Project) -> Result<Project> {
        self.request(
            Method::POST,
            &format!("/api/projects/{}", project.id),
            Some(
                json!({"name":project.name,"summary":project.summary,"archived":project.archived}),
            ),
        )
        .await
    }
    pub async fn context(&self, project: i64) -> Result<Vec<ContextEntry>> {
        Ok(self
            .request::<Context>(
                Method::GET,
                &format!("/api/projects/{project}/context"),
                None,
            )
            .await?
            .entries)
    }
    pub async fn add_context(
        &self,
        project: i64,
        kind: heron::intelligence::ContextKind,
        content: &str,
        source_ref: Option<&str>,
    ) -> Result<ContextEntry> {
        self.request(
            Method::POST,
            &format!("/api/projects/{project}/context"),
            Some(
                json!({"kind":kind,"content":content,"source_ref":source_ref,"provenance":"owner"}),
            ),
        )
        .await
    }
    pub async fn remove_context(&self, project: i64, entry: i64) -> Result<()> {
        self.0
            .api(
                Method::DELETE,
                &format!("/api/projects/{project}/context/{entry}"),
                None,
            )
            .await?;
        Ok(())
    }
    pub async fn conversation_project(&self, session: &str) -> Result<Option<i64>> {
        Ok(self
            .request::<Binding>(
                Method::GET,
                &format!("/api/sessions/{}/project", segment(session)),
                None,
            )
            .await?
            .project_id)
    }
    pub async fn new_conversation(&self, project: Option<i64>) -> Result<String> {
        let session: NewSession = self
            .request(Method::POST, "/api/sessions", Some(json!({})))
            .await?;
        self.request::<Binding>(
            Method::POST,
            &format!("/api/sessions/{}/project", segment(&session.id)),
            Some(json!({"project_id":project})),
        )
        .await?;
        Ok(session.id)
    }
    pub async fn explain_memory(&self, id: i64) -> Result<MemoryExplanation> {
        self.request(
            Method::GET,
            &format!("/api/memories/{id}/explanation"),
            None,
        )
        .await
    }
    pub async fn propose_plan(
        &self,
        task: i64,
        project: Option<i64>,
        instruction: &str,
    ) -> Result<Execution> {
        let reply = self
            .0
            .api(
                Method::POST,
                &format!("/api/tasks/{task}/plan"),
                Some(json!({"project_id":project,"instruction":instruction})),
            )
            .await?;
        if reply["status"] == "proposing" {
            bail!("The plan is still being written. It will appear in this task's plans when it is ready.");
        }
        Ok(serde_json::from_value(reply)?)
    }
    pub async fn create_plan(&self, task: i64, draft: &PlanDraft) -> Result<Execution> {
        self.request(
            Method::POST,
            &format!("/api/tasks/{task}/plan"),
            Some(serde_json::to_value(draft)?),
        )
        .await
    }
    pub async fn edit_plan(&self, id: &str, draft: &PlanDraft) -> Result<ExecutionDetail> {
        self.request(
            Method::POST,
            &format!("/api/executions/{}/plan", segment(id)),
            Some(
                json!({"workflow":draft.workflow,"inputs":draft.inputs,"criteria":draft.criteria}),
            ),
        )
        .await
    }
    pub async fn executions(&self, project: Option<i64>) -> Result<Vec<Execution>> {
        let path = project
            .map(|id| format!("/api/executions?project_id={id}"))
            .unwrap_or_else(|| "/api/executions".into());
        Ok(self
            .request::<Executions>(Method::GET, &path, None)
            .await?
            .executions)
    }
    pub async fn execution(&self, id: &str) -> Result<ExecutionDetail> {
        self.request(
            Method::GET,
            &format!("/api/executions/{}", segment(id)),
            None,
        )
        .await
    }
    pub async fn transition(&self, id: &str, action: &str) -> Result<ExecutionDetail> {
        if !matches!(action, "start" | "resume" | "cancel") {
            bail!("Unknown execution action");
        }
        self.request(
            Method::POST,
            &format!("/api/executions/{}/{action}", segment(id)),
            Some(json!({})),
        )
        .await
    }
    pub async fn confirm_criterion(&self, id: &str, criterion: &str) -> Result<ExecutionDetail> {
        self.request(
            Method::POST,
            &format!("/api/executions/{}/confirm-criterion", segment(id)),
            Some(json!({"criterion_id":criterion})),
        )
        .await
    }
    pub async fn request_retry(
        &self,
        id: &str,
        address: &str,
        acknowledged: bool,
    ) -> Result<ExecutionDetail> {
        if !acknowledged {
            bail!("Confirm that retrying could repeat the earlier action.");
        }
        self.request(
            Method::POST,
            &format!("/api/executions/{}/reconcile", segment(id)),
            Some(json!({"address":address,"action":"retry","acknowledge_duplicate_risk":true})),
        )
        .await
    }
    pub async fn save_recipe(
        &self,
        id: &str,
        name: &str,
        description: &str,
        when: &str,
    ) -> Result<Value> {
        self.0
            .api(
                Method::POST,
                &format!("/api/executions/{}/save-recipe", segment(id)),
                Some(json!({"name":name,"description":description,"when":when})),
            )
            .await
    }
    pub async fn create_trigger(
        &self,
        name: &str,
        kind: &str,
        pattern: &str,
        prompt: &str,
    ) -> Result<Value> {
        if !matches!(kind, "file" | "email" | "calendar" | "message") {
            bail!("Choose a supported event type.");
        }
        self.0.api(Method::POST,"/api/triggers",Some(json!({"name":name,"kind":kind,"pattern":pattern,"prompt":prompt,"workflow":null}))).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fixtures_preserve_verification_and_uncertainty() {
        let verified: ExecutionDetail = serde_json::from_str(include_str!(
            "../../../tests/fixtures/api/intelligence/execution-detail.json"
        ))
        .unwrap();
        let interrupted: ExecutionDetail = serde_json::from_str(include_str!(
            "../../../tests/fixtures/api/intelligence/execution-interrupted.json"
        ))
        .unwrap();
        assert_eq!(
            verified.execution.phase,
            heron::intelligence::ExecutionPhase::Verified
        );
        assert_eq!(
            interrupted.execution.phase,
            heron::intelligence::ExecutionPhase::Interrupted
        );
        assert!(interrupted
            .steps
            .iter()
            .any(|s| s.phase == heron::intelligence::StepPhase::Uncertain));
        let memory: MemoryExplanation = serde_json::from_str(include_str!(
            "../../../tests/fixtures/api/intelligence/memory-explanation.json"
        ))
        .unwrap();
        assert_eq!(memory.evidence_status, "unavailable");
        assert!(memory.evidence_refs.is_empty());
    }
    #[test]
    fn identifiers_cannot_change_request_routes() {
        assert_eq!(segment("a/b?x#y"), "a%2Fb%3Fx%23y");
    }
}
