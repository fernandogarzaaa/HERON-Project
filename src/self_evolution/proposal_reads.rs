use super::{distill, persist, timeline, MemoryProposal, ProposalStatus, TimelineItem};
use crate::config::Config;
use crate::evolution::{signals, SignalKind};
use crate::store::Store;
use anyhow::Result;
use serde_json::json;

fn skills(store: &Store) -> Result<()> {
    store.with_conn(|db| {
        db.execute_batch(
            "INSERT INTO skill_proposals(id, kind, status, name, title, body, diff, signal_ids, origin_tainted, created_at)
             VALUES ('z','skill','pending','weekly','Review','body','+review','[]',0,12),
                    ('a','preference','pending','buffer','Buffer','body','+buffer','[]',1,12),
                    ('b','skill','pending','monthly','Next','body','+next','[]',0,12),
                    ('m','skill','pending','weekly','Earlier','body','+earlier','[]',0,11),
                    ('r','skill','rolled_back','daily','Daily','body','+daily','[]',1,15);",
        )?;
        Ok(())
    })
}

#[test]
fn pending_names_keep_ties_and_duplicates_and_ignore_decided_rows() -> Result<()> {
    let store = Store::in_memory()?;
    assert!(persist::pending_skill_names(&store)?.is_empty());
    skills(&store)?;
    store.with_conn(|db| {
        db.execute("UPDATE skill_proposals SET name=x'ff' WHERE id='r'", [])?;
        Ok(())
    })?;
    assert!(persist::list_skill_proposals(&store).is_err());
    assert_eq!(persist::pending_skill_names(&store)?, ["buffer", "monthly", "weekly", "weekly"]);
    store.with_conn(|db| {
        db.execute("UPDATE skill_proposals SET created_at='invalid' WHERE id='a'", [])?;
        Ok(())
    })?;
    assert!(persist::pending_skill_names(&store).is_err());
    store.with_conn(|db| {
        db.execute("UPDATE skill_proposals SET created_at=12, name=x'ff' WHERE id='a'", [])?;
        Ok(())
    })?;
    assert!(persist::pending_skill_names(&store).is_err());
    assert!(timeline::list(&store).is_err());
    Ok(())
}

#[test]
fn timeline_preserves_nested_details_taint_rollback_and_cross_kind_ties() -> Result<()> {
    let store = Store::in_memory()?;
    assert!(timeline::list(&store)?.is_empty());
    skills(&store)?;
    let memory = MemoryProposal {
        id: "b".into(), kind: "duplicate".into(), status: ProposalStatus::Rejected,
        valid_until: None,
        memory_ids: vec![4, 9], summary: "Older notes".into(),
        detail: json!({"keep_id": 4, "nested": {"labels": ["one", "two"], "source": "outside"}}),
        origin_tainted: false, outside: true, created_at: 12, decided_at: 14,
    };
    persist::insert_memory_proposal(&store, &memory)?;
    store.with_conn(|db| {
        db.execute("UPDATE skill_proposals SET body=x'ff' WHERE id='r'", [])?;
        Ok(())
    })?;
    assert!(persist::list_skill_proposals(&store).is_err());
    let items = timeline::list(&store)?;
    assert_eq!(items.iter().map(|item| item.id.as_str()).collect::<Vec<_>>(), [
        "skill_proposal:r", "memory_proposal:b", "skill_proposal:a", "skill_proposal:b", "skill_proposal:z", "skill_proposal:m",
    ]);
    assert_eq!(items[0], TimelineItem {
        id: "skill_proposal:r".into(), kind: "skill_proposal".into(), at: 15,
        title: "Daily".into(), status: "rolled_back".into(), tainted: true,
        valid_until: None,
        detail: json!({"proposal_id": "r", "name": "daily", "diff": "+daily"}),
    });
    assert_eq!(items[1], TimelineItem {
        id: "memory_proposal:b".into(), kind: "memory_proposal".into(), at: 12,
        title: "Older notes".into(), status: "rejected".into(), tainted: true,
        valid_until: None,
        detail: json!({"proposal": memory}),
    });
    assert!(!items[3].tainted);
    Ok(())
}

#[test]
fn distillation_rechecks_names_queued_in_the_same_pass() -> Result<()> {
    let store = Store::in_memory()?;
    let home = tempfile::tempdir()?;
    let cfg = Config { home: home.path().join("home"), ..Config::default() };
    cfg.ensure_home()?;
    for summary in ["Check the date.", "Check the date!"] {
        for _ in 0..2 {
            signals::record(&store, signals::Capture {
                kind: SignalKind::Limitation, location: "report".into(), summary: summary.into(),
                origin_tainted: false, version: "test".into(), commit: "test".into(),
            })?;
        }
    }
    assert_eq!(signals::list(&store)?.len(), 2);
    assert_eq!(distill::run(&store, &cfg)?.len(), 1);
    assert!(distill::run(&store, &cfg)?.is_empty());
    assert_eq!(persist::pending_skill_names(&store)?, ["report-check-the-date"]);
    Ok(())
}
