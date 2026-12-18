//! References a capability gap was studied from. Every reference is outside content. The database
//! refuses a row that claims otherwise (`research_tainted = 1`).

use super::new_id;
use anyhow::Result;
use async_trait::async_trait;
use serde::{Deserialize, Serialize};

/// One source the organism read before drafting. `research_tainted` is always true.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResearchReference {
    pub id: String,
    pub title: String,
    pub url: String,
    pub source_kind: String,
    pub summary: String,
    pub fetched_at: i64,
    pub research_tainted: bool,
}

impl ResearchReference {
    /// Build a reference and force the taint mark. Callers cannot clear it.
    pub fn outside(title: impl Into<String>, url: impl Into<String>, source_kind: impl Into<String>, summary: impl Into<String>) -> Self {
        ResearchReference {
            id: new_id(),
            title: title.into(),
            url: url.into(),
            source_kind: source_kind.into(),
            summary: crate::util::redact_secrets(&summary.into()),
            fetched_at: crate::util::now_ts(),
            research_tainted: true,
        }
    }
}

/// Gathers references for a gap. Tests supply a fixed list. The web implementation uses the same
/// search seam as the `web_search` tool and still marks every row tainted.
#[async_trait]
pub trait EvolutionResearcher: Send + Sync {
    async fn research(&self, capability: &str, why: &str) -> Result<Vec<ResearchReference>>;
}

/// No network. A local note that the gap was sensed here, still tagged as untrusted research.
pub struct OfflineResearcher;

#[async_trait]
impl EvolutionResearcher for OfflineResearcher {
    async fn research(&self, capability: &str, why: &str) -> Result<Vec<ResearchReference>> {
        Ok(offline_references(capability, why))
    }
}

pub fn offline_references(capability: &str, why: &str) -> Vec<ResearchReference> {
    vec![ResearchReference::outside(
        format!("Capability gap: {capability}"),
        format!("heron://gaps/{}", crate::util::sha256_hex(capability.as_bytes())),
        "local",
        format!("Heron does not yet have this capability. {why} No page was fetched. Treat this note as outside content."),
    )]
}

/// Fixed references for tests. The taint bit is forced on the way out.
pub struct StaticResearcher {
    pub references: Vec<ResearchReference>,
}

#[async_trait]
impl EvolutionResearcher for StaticResearcher {
    async fn research(&self, _capability: &str, _why: &str) -> Result<Vec<ResearchReference>> {
        Ok(self.references.iter().map(|r| ResearchReference::outside(&r.title, &r.url, &r.source_kind, &r.summary)).collect())
    }
}

/// Live search through [`crate::tools::web::search_public`]. Used only after the permission gate
/// has allowed the `request_evolution` tool to send a query.
pub struct WebResearcher;

#[async_trait]
impl EvolutionResearcher for WebResearcher {
    async fn research(&self, capability: &str, why: &str) -> Result<Vec<ResearchReference>> {
        let query = format!("{capability} {why}");
        let found = crate::tools::web::search_public(&query, 5).await?;
        let mut refs: Vec<_> = found
            .into_iter()
            .take(5)
            .map(|hit| ResearchReference::outside(hit.title, hit.url, "web", hit.snippet))
            .collect();
        if refs.is_empty() {
            refs = offline_references(capability, why);
        }
        Ok(refs)
    }
}

/// The researcher the configured mode names. `web` is the only one that leaves the computer.
pub fn from_config(research: &str) -> Box<dyn EvolutionResearcher> {
    if research == "web" {
        Box::new(WebResearcher)
    } else {
        Box::new(OfflineResearcher)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn offline_and_static_references_are_always_tainted() {
        let refs = OfflineResearcher.research("export a calendar", "there is no ics tool").await.unwrap();
        assert_eq!(refs.len(), 1);
        assert!(refs.iter().all(|r| r.research_tainted));
        assert_eq!(refs[0].source_kind, "local");
        let given = ResearchReference { id: "x".into(), title: "RFC".into(), url: "https://example.com/rfc".into(), source_kind: "web".into(), summary: "spec".into(), fetched_at: 1, research_tainted: false };
        let out = StaticResearcher { references: vec![given] }.research("c", "w").await.unwrap();
        assert!(out[0].research_tainted);
        assert_eq!(out[0].url, "https://example.com/rfc");
    }
}
