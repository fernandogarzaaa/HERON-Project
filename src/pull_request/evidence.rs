use super::{Place, Store};
use crate::project_copy;
use anyhow::{anyhow, ensure, Result};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};
use std::path::PathBuf;

fn active_copy(store: &Store, session: &str) -> Result<project_copy::ProjectCopy> {
    ensure!(store.session_exists(session), "This conversation is no longer available.");
    project_copy::working_in(store, session)?
        .filter(|c| c.state == project_copy::State::Open && store.session_exists(&c.session_id))
        .ok_or_else(|| anyhow!("This conversation has no active project copy."))
}

fn source(store: &Store, session: &str) -> Result<(PathBuf, String)> {
    let copy = active_copy(store, session)?;
    let pull = super::of(store, &copy.session_id)?.ok_or_else(|| anyhow!("This copy has no pull request."))?;
    Ok((copy.project, pull.url))
}

pub(crate) fn for_session(store: &Store, session: &str) -> Result<Value> {
    let copy = active_copy(store, session)?;
    let pull = read_pull(store, session).ok();
    let current = active_copy(store, session)?;
    ensure!(copy.session_id == current.session_id && copy.project == current.project && copy.branch == current.branch,
            "The active copy changed. Refresh to try again.");
    let local_head = current.head().ok().and_then(|s| sha(&Value::String(s)));
    Ok(json!({"local_head":local_head, "pull":pull}))
}

fn read_pull(store: &Store, session: &str) -> Result<Value> {
    let (project, url) = source(store, session)?;
    let place = Place::parse(&url)?;
    let result = snapshot(&url, place.number, |path| {
        let reply = place.ask(&project, path, &["--method", "GET"])?;
        Ok(serde_json::from_str(&reply)?)
    })?;
    ensure!(source(store, session)? == (project, url), "The project copy changed. Refresh to try again.");
    Ok(result)
}

#[derive(PartialEq)]
struct Revision {
    head: String,
    base: String,
    expected_files: Option<usize>,
}

fn sha(value: &Value) -> Option<String> {
    let text = value.as_str()?;
    (matches!(text.len(), 40 | 64) && text.bytes().all(|b| b.is_ascii_hexdigit()) && text.bytes().any(|b| b != b'0')).then(|| text.to_ascii_lowercase())
}

fn revision(url: &str, pull: Result<Value>) -> Result<Revision> {
    let pull = pull.map_err(|_| anyhow!("Unable to read this pull request. Check GitHub access and try again."))?;
    let missing = || anyhow!("Could not verify the pull request and its commits.");
    ensure!(pull["html_url"].as_str().is_some_and(|s| s.eq_ignore_ascii_case(url)), "The pull request address changed.");
    Ok(Revision {
        head: sha(&pull["head"]["sha"]).ok_or_else(missing)?,
        base: sha(&pull["base"]["sha"]).ok_or_else(missing)?,
        expected_files: pull["changed_files"].as_u64().and_then(|n| n.try_into().ok()),
    })
}

#[derive(Serialize)]
struct File {
    path: String,
    sha: String,
    status: String,
    previous_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    patch_hash: Option<String>,
}

fn label(value: &Value) -> Option<&str> {
    let s = value.as_str()?;
    let unsafe_display = |c: char| c.is_control() || matches!(c, '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{fffd}');
    (!s.trim().is_empty() && !s.chars().any(unsafe_display) && crate::util::redact_secrets(s) == s).then_some(s)
}

fn file(row: &Value) -> Option<File> {
    let path = label(&row["filename"])?;
    let status = row["status"].as_str()?;
    let previous_path = match status {
        "renamed" | "copied" => Some(label(&row["previous_filename"])?.to_owned()),
        "added" | "modified" | "removed" | "changed" | "unchanged" => None,
        _ => return None,
    };
    let patch_hash = match &row["patch"] {
        Value::Null => None,
        Value::String(patch) => Some(crate::util::sha256_hex(patch.as_bytes())),
        _ => return None,
    };
    Some(File { path: path.to_owned(), sha: sha(&row["sha"])?, status: status.to_owned(), previous_path, patch_hash })
}

#[derive(Serialize)]
struct Check {
    run_id: u64,
    name: String,
    head: String,
    state: &'static str,
}

fn check(row: &Value, head: &str) -> Option<Check> {
    if sha(&row["head_sha"])?.as_str() != head {
        return None;
    }
    let state = match (row["status"].as_str(), row["conclusion"].as_str()) {
        (Some("completed"), Some("success")) => "passed",
        (Some("completed"), Some("skipped")) => "skipped",
        (Some("completed"), Some("failure" | "timed_out" | "action_required" | "startup_failure")) => "failed",
        (Some("completed"), Some("cancelled")) => "cancelled",
        (Some("queued" | "in_progress" | "requested" | "waiting" | "pending"), _) => "pending",
        _ => "unknown",
    };
    let run_id = row["id"].as_u64().filter(|&n| n != 0)?;
    Some(Check { run_id, name: label(&row["name"])?.to_owned(), head: head.to_owned(), state })
}

fn snapshot(url: &str, number: u64, mut get: impl FnMut(&str) -> Result<Value>) -> Result<Value> {
    let pull = format!("pulls/{number}");
    let rev = revision(url, get(&pull))?;
    let mut paths = BTreeMap::new();
    let mut seen = 0;
    let mut files_complete = false;
    for page in 1..=10 {
        let Ok(answer) = get(&format!("{pull}/files?per_page=100&page={page}")) else { break };
        let Some(rows) = answer.as_array().filter(|a| a.len() <= 100) else { break };
        seen += rows.len();
        for item in rows.iter().filter_map(file) {
            paths.entry(item.path.clone()).and_modify(|v| *v = None).or_insert(Some(item));
        }
        if rows.len() < 100 || rev.expected_files.is_some_and(|n| seen >= n) {
            files_complete = seen > 0 && Some(seen) == rev.expected_files;
            break;
        }
    }

    let files: Vec<_> = paths.into_values().flatten().collect();
    files_complete &= seen == files.len();

    let mut names = BTreeMap::new();
    let mut ids = HashSet::new();
    let mut seen = 0;
    let mut checks_complete = false;
    let mut expected_checks = None;
    for page in 1..=10 {
        let Ok(answer) = get(&format!("commits/{}/check-runs?per_page=100&page={page}", rev.head)) else { break };
        let total = answer["total_count"].as_u64().and_then(|n| usize::try_from(n).ok());
        if page == 1 {
            expected_checks = total;
        } else if total != expected_checks {
            names.clear();
            break;
        }
        let Some(rows) = answer["check_runs"].as_array().filter(|a| a.len() <= 100) else { break };
        seen += rows.len();
        for row in rows {
            if let Some(item) = check(row, &rev.head) {
                if !ids.insert(item.run_id) {
                    names.clear();
                    break;
                }
                names.entry(item.name.clone()).and_modify(|v| *v = None).or_insert(Some(item));
            }
        }
        if names.is_empty() || rows.len() < 100 || total.is_some_and(|n| seen >= n) {
            checks_complete = seen > 0 && Some(seen) == total;
            break;
        }
    }
    let checks: Vec<_> = names.into_values().flatten().collect();
    checks_complete &= seen == checks.len();
    ensure!(revision(url, get(&pull))? == rev, "The pull request changed while loading. Refresh to try again.");
    Ok(json!({
        "url": url, "head": rev.head, "base": rev.base,
        "expected_files": rev.expected_files, "files_complete": files_complete, "files": files,
        "expected_checks": expected_checks, "checks_complete": checks_complete, "checks": checks,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    const URL: &str = "https://github.com/example/project/pull/7";
    const HEAD: &str = "1111111111111111111111111111111111111111";
    const BASE: &str = "2222222222222222222222222222222222222222";

    fn pull(count: usize) -> Value {
        json!({"html_url":URL, "head":{"sha":HEAD}, "base":{"sha":BASE}, "changed_files":count})
    }

    fn changed(path: &str) -> Value {
        json!({"filename":path, "status":"modified", "sha":HEAD, "patch":"private diff"})
    }

    fn run(id: u64, name: &str, conclusion: &str) -> Value {
        json!({"head_sha":HEAD, "id":id, "name":name, "status":"completed", "conclusion":conclusion, "output":{"text":"private log"}})
    }

    fn read(pr: Value, files: Value, runs: Value) -> Value {
        let checks = format!("commits/{HEAD}/check-runs?per_page=100&page=1");
        snapshot(URL, 7, |path| match path {
            "pulls/7" => Ok(pr.clone()),
            "pulls/7/files?per_page=100&page=1" => Ok(files.clone()),
            p if p == checks => Ok(runs.clone()),
            _ => panic!("Unexpected repository request {path}"),
        })
        .unwrap()
    }

    #[test]
    fn only_file_identities_and_exact_head_checks_leave_the_reader() {
        let files = json!([changed("a"), {"filename":"b", "previous_filename":"c", "status":"renamed", "sha":BASE}]);
        let runs = json!({"total_count":3, "check_runs":[run(1,"Build","success"), run(2,"Mac","skipped"), run(3,"Phone","neutral")]});
        let v = read(pull(2), files, runs);
        assert_eq!(v["url"], URL);
        assert_eq!(v["head"], HEAD);
        assert_eq!(v["base"], BASE);
        assert_eq!(v["files_complete"], true);
        assert_eq!(v["files"][1], json!({"path":"b", "previous_path":"c", "sha":BASE, "status":"renamed"}));
        assert_eq!(v["checks_complete"], true);
        assert_eq!(v["checks"][0], json!({"name":"Build", "head":HEAD, "state":"passed", "run_id":1}));
        assert_eq!(v["checks"][1]["state"], "skipped");
        assert_eq!(v["checks"][2]["state"], "unknown");
        assert!(!v.to_string().contains("private"));
    }

    #[test]
    fn changed_diff_or_rerun_invalidates_the_evidence_even_with_matching_totals() {
        let capture = |patch: &str, id: u64| {
            let mut row = changed("same");
            row["patch"] = json!(patch);
            read(pull(1), json!([row]), json!({"total_count":1, "check_runs":[run(id, "Build", "success")]}))
        };
        let original = capture("private diff A", 17);
        let revised = capture("private diff B", 17);
        let rerun = capture("private diff A", 18);
        assert_eq!(original["files"][0]["sha"], revised["files"][0]["sha"]);
        assert_ne!(original["files"], revised["files"]);
        assert_eq!(original["files"], rerun["files"]);
        assert_eq!(original["checks"][0]["state"], rerun["checks"][0]["state"]);
        assert_ne!(original["checks"], rerun["checks"]);
        assert!(!revised.to_string().contains("private"));
    }

    #[test]
    fn incomplete_file_lists_never_claim_full_coverage_even_with_a_pass() {
        let runs = json!({"total_count":1, "check_runs":[run(1,"Build","success")]});
        let mut unknown = pull(1);
        unknown["changed_files"] = Value::Null;
        for (pr, files) in [
            (pull(0), json!([])),
            (unknown, json!([changed("a")])),
            (pull(2), json!([changed("a")])),
            (pull(2), json!([changed("a"), changed("a")])),
            (pull(1), json!([{"filename":"a", "status":"modified", "sha":"abc"}])),
            (pull(1), json!([changed("a"), {}])),
            (pull(1), json!([{"filename":"a", "status":"modified", "sha":HEAD, "patch":42}])),
        ] {
            let v = read(pr, files, runs.clone());
            assert_eq!(v["files_complete"], false, "{v}");
            assert_eq!(v["checks_complete"], true);
        }
    }

    #[test]
    fn missing_stale_or_ambiguous_checks_are_not_passes() {
        let mut stale = run(3, "Old", "success");
        stale["head_sha"] = json!(BASE);
        for runs in [
            json!({"total_count":0, "check_runs":[]}),
            json!({"total_count":1, "check_runs":[stale]}),
            json!({"total_count":1, "check_runs":[run(0,"Build","success")]}),
            json!({"total_count":2, "check_runs":[run(1,"Rust","success"), run(2,"Rust","failure")]}),
            json!({"total_count":2, "check_runs":[run(1,"Rust","success"), run(1,"Swift","success")]}),
        ] {
            let v = read(pull(1), json!([changed("a")]), runs);
            assert_eq!(v["checks_complete"], false);
            assert_eq!(v["checks"], json!([]));
            assert_eq!(v["files_complete"], true);
        }
    }

    #[test]
    fn paginated_results_require_the_last_page_and_stable_metadata() {
        let first: Vec<_> = (0..100).map(|i| changed(&format!("src/{i}"))).collect();
        for available in [true, false] {
            let v = snapshot(URL, 7, |path| match path {
                "pulls/7" => Ok(pull(101)),
                "pulls/7/files?per_page=100&page=1" => Ok(json!(first)),
                "pulls/7/files?per_page=100&page=2" if available => Ok(json!([changed("src/100")])),
                _ => Err(anyhow!("private transport error")),
            })
            .unwrap();
            assert_eq!(v["files_complete"], available);
            assert_eq!(v["expected_files"], 101);
            assert_eq!(v["checks_complete"], false);
            assert!(!v.to_string().contains("private"));
        }
        for field in ["head", "base"] {
            let mut second = false;
            let result = snapshot(URL, 7, |path| {
                if path != "pulls/7" {
                    return Ok(json!([]));
                }
                let mut pr = pull(0);
                if second {
                    pr[field]["sha"] = json!("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
                }
                second = true;
                Ok(pr)
            });
            assert!(result.is_err());
        }
    }

    #[test]
    fn attached_conversations_use_the_active_owners_saved_pull_only() {
        let store = Store::in_memory().unwrap();
        let owner = store.create_session("Owner", "user").unwrap();
        let child = store.create_session("Child", "user").unwrap();
        let key = format!("copy:{owner}");
        let mut record = json!({
            "session_id":owner, "project":"project", "path":"copy", "git_dir":"metadata", "branch":"branch",
            "from_branch":"main", "base":BASE, "conflicts":[], "state":"open", "created_at":1
        });
        store.kv_set(&key, &record.to_string()).unwrap();
        assert!(source(&store, &owner).is_err());
        super::super::opened(&store, &owner, URL, HEAD).unwrap();
        project_copy::attach(&store, &child, &owner).unwrap();
        assert_eq!(source(&store, &child).unwrap(), (PathBuf::from("project"), URL.to_owned()));
        record["state"] = json!("discarded");
        store.kv_set(&key, &record.to_string()).unwrap();
        assert!(source(&store, &child).is_err());
    }
}
