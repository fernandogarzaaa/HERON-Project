//! Structured eval runs, baseline-vs-candidate diffs, and judge calibration.
//!
//! Scoring recorded outputs needs no model and no network. Calibration takes human labels and
//! judge verdicts and reports agreement, precision, recall and Cohen's kappa.

use crate::store::Store;
use crate::trace::redact;
use crate::util::now_ts;
use anyhow::{anyhow, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const KEEP: usize = 100;
const INDEX: &str = "evalruns:order";

fn rec_key(id: &str) -> String {
    format!("evalrun:{id}")
}

/// One item in a structured eval spec. `output` is the recorded candidate answer.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EvalItem {
    pub id: String,
    #[serde(default)]
    pub input: Value,
    #[serde(default)]
    pub expected: Value,
    #[serde(default)]
    pub output: Value,
    #[serde(default)]
    pub latency_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Scorer {
    ExactMatch,
    Contains { value: String, #[serde(default)] case_sensitive: bool },
    Regex { pattern: String },
    Latency { max_ms: u64 },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EvalSpec {
    pub name: String,
    #[serde(default)]
    pub items: Vec<EvalItem>,
    #[serde(default)]
    pub scorers: Vec<Scorer>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Score {
    pub name: String,
    pub value: f64,
    pub passed: bool,
    pub reason: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ItemResult {
    pub item_id: String,
    pub passed: bool,
    pub scores: Vec<Score>,
    pub latency_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latency_recorded: Option<bool>,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct EvalRun {
    pub id: String,
    pub name: String,
    pub started: i64,
    pub ended: i64,
    pub passed: usize,
    pub failed: usize,
    pub errors: usize,
    pub results: Vec<ItemResult>,
}

impl EvalRun {
    // Also apply this when opening a recording from an earlier version.
    fn redacted(mut self) -> Self {
        self.name = redact::text(&self.name);
        for item in &mut self.results {
            item.item_id = redact::text(&item.item_id);
            item.error = item.error.as_deref().map(redact::text);
            for score in &mut item.scores {
                score.reason = redact::text(&score.reason);
            }
        }
        self
    }

    pub fn summary(&self) -> Value {
        json!({
            "id": self.id,
            "name": self.name,
            "started": self.started,
            "ended": self.ended,
            "passed": self.passed,
            "failed": self.failed,
            "errors": self.errors,
            "items": self.results.len(),
        })
    }
}

fn as_text(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

fn score_item(item: &EvalItem, scorers: &[Scorer]) -> ItemResult {
    let list: &[Scorer] = if scorers.is_empty() { &[Scorer::ExactMatch] } else { scorers };
    let mut result = ItemResult {
        item_id: item.id.clone(),
        passed: false,
        scores: Vec::new(),
        latency_ms: item.latency_ms.unwrap_or_default(),
        latency_recorded: Some(item.latency_ms.is_some()),
        error: None,
    };
    result.error = if item.output.is_null() {
        Some("no recorded output".into())
    } else if item.expected.is_null() && list.iter().any(|s| matches!(s, Scorer::ExactMatch)) {
        Some("no expected output for exact match".into())
    } else if item.latency_ms.is_none() && list.iter().any(|s| matches!(s, Scorer::Latency { .. })) {
        Some("no recorded latency".into())
    } else {
        None
    };
    if result.error.is_some() {
        return result;
    }
    let output = as_text(&item.output);
    for scorer in list {
        result.scores.push(match scorer {
            Scorer::ExactMatch => {
                let passed = item.output == item.expected;
                Score { name: "exact_match".into(), value: if passed { 1.0 } else { 0.0 }, passed, reason: if passed { "matched".into() } else { "output differs from expected".into() } }
            }
            Scorer::Contains { value, case_sensitive } => {
                let (hay, needle) = if *case_sensitive { (output.clone(), value.clone()) } else { (output.to_lowercase(), value.to_lowercase()) };
                let passed = hay.contains(&needle);
                Score { name: "contains".into(), value: if passed { 1.0 } else { 0.0 }, passed, reason: if passed { "found".into() } else { format!("missing {value}") } }
            }
            Scorer::Regex { pattern } => match regex::Regex::new(pattern) {
                Ok(re) => {
                    let passed = re.is_match(&output);
                    Score { name: "regex".into(), value: if passed { 1.0 } else { 0.0 }, passed, reason: if passed { "matched".into() } else { "no match".into() } }
                }
                Err(e) => Score { name: "regex".into(), value: 0.0, passed: false, reason: format!("bad pattern: {e}") },
            },
            Scorer::Latency { max_ms } => {
                let latency_ms = result.latency_ms;
                let passed = latency_ms <= *max_ms;
                Score { name: "latency".into(), value: latency_ms as f64, passed, reason: format!("{latency_ms} ms") }
            }
        });
    }
    result.passed = result.scores.iter().all(|s| s.passed);
    result
}

/// Score a spec's recorded outputs and store the run.
pub fn run_spec(store: &Store, spec: &EvalSpec) -> Result<EvalRun> {
    let started = now_ts();
    let id = format!("eval-{}", uuid::Uuid::new_v4().simple());
    let mut results = Vec::new();
    for item in &spec.items {
        results.push(score_item(item, &spec.scorers));
    }
    let passed = results.iter().filter(|r| r.passed && r.error.is_none()).count();
    let errors = results.iter().filter(|r| r.error.is_some()).count();
    let failed = results.len() - passed - errors;
    let run = EvalRun { id: id.clone(), name: spec.name.clone(), started, ended: now_ts(), passed, failed, errors, results }.redacted();
    store.kv_set(&rec_key(&id), &serde_json::to_string(&run)?)?;
    let mut dropped = Vec::new();
    store.kv_update(INDEX, |old| {
        let mut ids: Vec<String> = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
        ids.insert(0, id.clone());
        if ids.len() > KEEP {
            dropped = ids.split_off(KEEP);
        }
        serde_json::to_string(&ids).unwrap_or_else(|_| "[]".into())
    })?;
    for old in dropped {
        let _ = store.kv_delete(&rec_key(&old));
    }
    Ok(run)
}

pub fn load_run(store: &Store, id: &str) -> Result<Option<EvalRun>> {
    match store.kv_read(&rec_key(id))? {
        None => Ok(None),
        Some(text) => Ok(Some(serde_json::from_str::<EvalRun>(&text)?.redacted())),
    }
}

pub fn list_runs(store: &Store) -> Result<Vec<Value>> {
    let ids: Vec<String> = store.kv_get(INDEX).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    let mut out = Vec::new();
    for id in ids {
        if let Some(run) = load_run(store, &id)? {
            out.push(run.summary());
        }
    }
    Ok(out)
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ItemDelta {
    pub item_id: String,
    pub baseline_passed: bool,
    pub candidate_passed: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct RegressionDiff {
    pub baseline_id: String,
    pub candidate_id: String,
    pub regressions: Vec<ItemDelta>,
    pub improvements: Vec<ItemDelta>,
    pub unchanged: usize,
    #[serde(default)]
    pub baseline_only: Vec<String>,
    #[serde(default)]
    pub candidate_only: Vec<String>,
    #[serde(default)]
    pub unscored: Vec<String>,
}

/// Per-item comparison: a regression passed in the baseline and failed in the candidate.
pub fn diff_runs(baseline: &EvalRun, candidate: &EvalRun) -> Result<RegressionDiff> {
    fn index(run: &EvalRun) -> Result<std::collections::HashMap<&str, &ItemResult>> {
        let mut rows = std::collections::HashMap::with_capacity(run.results.len());
        for item in &run.results {
            if item.item_id.trim().is_empty() || item.item_id.contains("[REDACTED]") || rows.insert(item.item_id.as_str(), item).is_some() {
                return Err(anyhow!("Give each eval item a unique, non-sensitive ID before comparing these runs."));
            }
        }
        Ok(rows)
    }
    let originals = index(baseline)?;
    let candidates = index(candidate)?;
    let mut regressions = Vec::new();
    let mut improvements = Vec::new();
    let mut unchanged = 0;
    let mut baseline_only = Vec::new();
    let mut unscored = Vec::new();
    let candidate_only = candidate.results.iter()
        .filter(|item| !originals.contains_key(item.item_id.as_str()))
        .map(|item| item.item_id.clone())
        .collect();
    for base in &baseline.results {
        let Some(next) = candidates.get(base.item_id.as_str()) else {
            baseline_only.push(base.item_id.clone());
            continue;
        };
        if base.error.is_some() || next.error.is_some() {
            unscored.push(base.item_id.clone());
            continue;
        }
        let passed = next.passed;
        let delta = ItemDelta { item_id: base.item_id.clone(), baseline_passed: base.passed, candidate_passed: passed };
        match (base.passed, passed) {
            (true, false) => regressions.push(delta),
            (false, true) => improvements.push(delta),
            _ => unchanged += 1,
        }
    }
    if unchanged == 0 && regressions.is_empty() && improvements.is_empty() {
        return Err(anyhow!("No shared eval items have a verdict in both runs."));
    }
    Ok(RegressionDiff {
        baseline_id: baseline.id.clone(), candidate_id: candidate.id.clone(),
        regressions, improvements, unchanged, baseline_only, candidate_only, unscored,
    })
}

/// Diff two Heron eval `summary.json` files from `eval/` (schema 1: tasks[].runs[].pass).
pub fn diff_summaries(baseline: &Value, candidate: &Value) -> Result<RegressionDiff> {
    let base = summary_as_run("baseline", baseline)?;
    let cand = summary_as_run("candidate", candidate)?;
    diff_runs(&base, &cand)
}

fn summary_as_run(id: &str, summary: &Value) -> Result<EvalRun> {
    let tasks = summary.get("tasks").and_then(Value::as_array).ok_or_else(|| anyhow!("summary has no tasks"))?;
    let mut results = Vec::new();
    for task in tasks {
        let task_id = task.get("id").and_then(Value::as_str).filter(|id| !id.trim().is_empty())
            .ok_or_else(|| anyhow!("Each summary task needs a nonempty ID."))?;
        let runs = task.get("runs").and_then(Value::as_array).ok_or_else(|| anyhow!("Each summary task needs a runs array."))?;
        for (i, run) in runs.iter().enumerate() {
            let passed = run.get("pass").and_then(Value::as_bool).ok_or_else(|| anyhow!("Each summary verdict must be true or false."))?;
            let error = match run.get("error") {
                Some(Value::String(s)) if !s.is_empty() => Some(s.clone()),
                Some(Value::String(_) | Value::Null) | None => None,
                _ => return Err(anyhow!("A summary error must be text or null.")),
            };
            results.push(ItemResult {
                item_id: format!("{task_id}#{i}"),
                passed,
                scores: vec![Score { name: "pass".into(), value: if passed { 1.0 } else { 0.0 }, passed, reason: String::new() }],
                latency_ms: 0,
                latency_recorded: Some(false),
                error,
            });
        }
    }
    let passed = results.iter().filter(|r| r.passed).count();
    Ok(EvalRun { id: id.into(), name: id.into(), started: 0, ended: 0, passed, failed: results.len() - passed, errors: 0, results })
}

/// One labelled example: human verdict and the judge's verdict.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Labelled {
    pub item_id: String,
    pub human: bool,
    pub judge: bool,
    #[serde(default)]
    pub score: f64,
    #[serde(default)]
    pub reason: Option<String>,
    #[serde(default)]
    pub critique: Option<String>,
    #[serde(default)]
    pub output: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Confusion {
    pub tp: usize,
    pub tn: usize,
    pub fp: usize,
    pub fn_: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct CalibrationReport {
    pub n: usize,
    pub agreement: f64,
    pub precision: Option<f64>,
    pub recall: Option<f64>,
    pub true_positive_rate: Option<f64>,
    pub true_negative_rate: Option<f64>,
    pub kappa: f64,
    pub confusion: Confusion,
    pub disagreements: Vec<Value>,
    pub advice: Vec<String>,
}

impl CalibrationReport {
    pub fn json(&self) -> Value {
        json!({
            "n": self.n,
            "agreement": self.agreement,
            "precision": self.precision,
            "recall": self.recall,
            "true_positive_rate": self.true_positive_rate,
            "true_negative_rate": self.true_negative_rate,
            "kappa": (self.confusion.tp < self.n && self.confusion.tn < self.n).then_some(self.kappa),
            "confusion": {"tp": self.confusion.tp, "tn": self.confusion.tn, "fp": self.confusion.fp, "fn": self.confusion.fn_},
            "disagreements": self.disagreements,
            "advice": self.advice,
        })
    }
}

/// Parse a human label: true/false, pass/fail, or `{ "pass": bool }`.
pub fn human_verdict(expected: &Value) -> Option<bool> {
    match expected {
        Value::Bool(b) => Some(*b),
        Value::String(s) => {
            let t = s.trim();
            if t.eq_ignore_ascii_case("pass") || t.eq_ignore_ascii_case("true") || t.eq_ignore_ascii_case("yes") || t.eq_ignore_ascii_case("ok") || t == "1" {
                Some(true)
            } else if t.eq_ignore_ascii_case("fail") || t.eq_ignore_ascii_case("false") || t.eq_ignore_ascii_case("no") || t == "0" {
                Some(false)
            } else {
                None
            }
        }
        Value::Object(map) => map.get("pass").and_then(Value::as_bool),
        _ => None,
    }
}

/// Agreement, precision, recall, Cohen's kappa. Positive class is "pass".
pub fn calibrate(items: &[Labelled]) -> CalibrationReport {
    let mut c = Confusion { tp: 0, tn: 0, fp: 0, fn_: 0 };
    let mut disagreements = Vec::new();
    for item in items {
        match (item.human, item.judge) {
            (true, true) => c.tp += 1,
            (false, false) => c.tn += 1,
            (false, true) => c.fp += 1,
            (true, false) => c.fn_ += 1,
        }
        if item.human != item.judge {
            disagreements.push(json!({
                "item_id": redact::text(&item.item_id),
                "human": item.human,
                "judge": item.judge,
                "score": item.score,
                "reason": item.reason.as_deref().map(redact::text),
                "critique": item.critique.as_deref().map(redact::text),
                "output": item.output.as_deref().map(|s| redact::text(s).chars().take(400).collect::<String>()),
            }));
        }
    }
    let n = items.len();
    let agreement = if n == 0 { 0.0 } else { (c.tp + c.tn) as f64 / n as f64 };
    let precision = if c.tp + c.fp == 0 { None } else { Some(c.tp as f64 / (c.tp + c.fp) as f64) };
    let recall = if c.tp + c.fn_ == 0 { None } else { Some(c.tp as f64 / (c.tp + c.fn_) as f64) };
    let tnr = if c.tn + c.fp == 0 { None } else { Some(c.tn as f64 / (c.tn + c.fp) as f64) };
    let p_human = if n == 0 { 0.0 } else { (c.tp + c.fn_) as f64 / n as f64 };
    let p_judge = if n == 0 { 0.0 } else { (c.tp + c.fp) as f64 / n as f64 };
    let pe = p_human * p_judge + (1.0 - p_human) * (1.0 - p_judge);
    let kappa = if (pe - 1.0).abs() < f64::EPSILON { 1.0 } else { (agreement - pe) / (1.0 - pe) };
    let mut advice = Vec::new();
    if n < 60 {
        advice.push(format!("only {n} labelled examples; below about 60 the rates move a lot from one item. Aim for about 100 per failure mode."));
    }
    if agreement < 0.9 {
        advice.push(format!("agreement {:.0}% is below the 90% bar; refine the rubric from the disagreements and run this set again.", agreement * 100.0));
    }
    if tnr.is_some_and(|v| v < 0.8) {
        advice.push("the judge passes outputs humans failed (low true-negative rate); make the rubric's failure conditions explicit.".into());
    }
    if recall.is_some_and(|v| v < 0.8) {
        advice.push("the judge fails outputs humans passed (low recall); the rubric may be marking style rather than content.".into());
    }
    if kappa < 0.6 && n >= 20 {
        advice.push(format!("Cohen's kappa {kappa:.2} is weak agreement beyond chance, even if raw agreement looks fine."));
    }
    if advice.is_empty() {
        advice.push("the judge agrees with the human labels on this set; pin the judge model and re-run the set to catch drift.".into());
    }
    CalibrationReport { n, agreement, precision, recall, true_positive_rate: recall, true_negative_rate: tnr, kappa, confusion: c, disagreements, advice }
}

/// Load labelled items from JSON: an array of `{item_id, human, judge}` or golden `{expected, judge}`.
pub fn labelled_from_json(v: &Value) -> Result<Vec<Labelled>> {
    let arr = v.as_array().or_else(|| v.get("items").and_then(Value::as_array)).ok_or_else(|| anyhow!("calibration needs an array of labelled items"))?;
    if arr.is_empty() {
        return Err(anyhow!("calibration needs at least one labelled item"));
    }
    let mut out = Vec::new();
    for (i, item) in arr.iter().enumerate() {
        let item_id = item.get("item_id").or_else(|| item.get("id")).and_then(Value::as_str).unwrap_or("").to_string();
        let item_id = if item_id.is_empty() { format!("item-{i}") } else { item_id };
        let human = item.get("human").and_then(Value::as_bool).or_else(|| item.get("expected").and_then(human_verdict)).ok_or_else(|| anyhow!("item {} has no human label", i + 1))?;
        let judge = item.get("judge").and_then(Value::as_bool).or_else(|| item.get("judge_pass").and_then(Value::as_bool)).ok_or_else(|| anyhow!("item {} has no judge label", i + 1))?;
        out.push(Labelled {
            item_id,
            human,
            judge,
            score: item.get("score").and_then(Value::as_f64).unwrap_or(0.0),
            reason: item.get("reason").and_then(Value::as_str).map(str::to_string),
            critique: item.get("critique").and_then(Value::as_str).map(str::to_string),
            output: item.get("output").map(as_text),
        });
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kappa_and_precision_match_a_worked_table() {
        // 8 items: tp 3, tn 3, fp 1, fn 1. Agreement 0.75.
        // pe = 0.5*0.5 + 0.5*0.5 = 0.5; kappa = (0.75-0.5)/(0.5) = 0.5
        // precision = 3/4 = 0.75; recall = 3/4 = 0.75
        let items: Vec<Labelled> = [
            (true, true),
            (true, true),
            (true, true),
            (true, false),
            (false, false),
            (false, false),
            (false, false),
            (false, true),
        ]
        .into_iter()
        .enumerate()
        .map(|(i, (human, judge))| Labelled { item_id: format!("{i}"), human, judge, score: 0.0, reason: None, critique: None, output: None })
        .collect();
        let report = calibrate(&items);
        assert_eq!(report.n, 8);
        assert!((report.agreement - 0.75).abs() < 1e-9);
        assert!((report.precision.unwrap() - 0.75).abs() < 1e-9);
        assert!((report.recall.unwrap() - 0.75).abs() < 1e-9);
        assert!((report.kappa - 0.5).abs() < 1e-9);
        assert_eq!(report.confusion, Confusion { tp: 3, tn: 3, fp: 1, fn_: 1 });
        assert_eq!(report.disagreements.len(), 2);
    }

    #[test]
    fn perfect_agreement_has_kappa_one() {
        let items = vec![
            Labelled { item_id: "a".into(), human: true, judge: true, score: 1.0, reason: None, critique: None, output: None },
            Labelled { item_id: "b".into(), human: false, judge: false, score: 0.0, reason: None, critique: None, output: None },
        ];
        let report = calibrate(&items);
        assert_eq!(report.agreement, 1.0);
        assert_eq!(report.kappa, 1.0);
        assert_eq!(report.precision, Some(1.0));
        assert_eq!(report.recall, Some(1.0));
    }

    #[test]
    fn a_regression_is_a_pass_that_became_a_fail() {
        let store = Store::in_memory().unwrap();
        let baseline = run_spec(&store, &EvalSpec {
            name: "base".into(),
            items: vec![
                EvalItem { id: "a".into(), input: json!("q"), expected: json!("yes"), output: json!("yes"), latency_ms: Some(4) },
                EvalItem { id: "b".into(), input: json!("q"), expected: json!("yes"), output: json!("no"), latency_ms: Some(4) },
            ],
            scorers: vec![Scorer::ExactMatch],
        }).unwrap();
        let candidate = run_spec(&store, &EvalSpec {
            name: "cand".into(),
            items: vec![
                EvalItem { id: "a".into(), input: json!("q"), expected: json!("yes"), output: json!("no"), latency_ms: Some(4) },
                EvalItem { id: "b".into(), input: json!("q"), expected: json!("yes"), output: json!("yes"), latency_ms: Some(4) },
            ],
            scorers: vec![Scorer::ExactMatch],
        }).unwrap();
        let diff = diff_runs(&baseline, &candidate).unwrap();
        assert_eq!(diff.regressions.len(), 1);
        assert_eq!(diff.regressions[0].item_id, "a");
        assert_eq!(diff.improvements.len(), 1);
        assert_eq!(diff.improvements[0].item_id, "b");
    }

    #[test]
    fn an_exact_match_is_of_the_same_kind_too() {
        let item = |expected: Value, output: Value| EvalItem { id: "a".into(), input: json!("q"), expected, output, latency_ms: None };
        for (expected, output, same) in [(json!(true), json!("true"), false), (json!(5), json!("5"), false), (json!({"a": 1}), json!("{\"a\":1}"), false), (json!({"a": 1, "b": 2}), json!({"b": 2, "a": 1}), true), (json!("5"), json!("5"), true)] {
            assert_eq!(score_item(&item(expected.clone(), output.clone()), &[]).passed, same, "{expected} and {output}");
        }
    }

    #[test]
    fn a_missing_time_is_not_a_measured_zero() {
        let store = Store::in_memory().unwrap();
        let spec = serde_json::from_value(json!({
            "name": "times",
            "scorers": [{"type": "latency", "max_ms": 0}],
            "items": [
                {"id": "missing", "output": "yes"},
                {"id": "immediate", "output": "yes", "latency_ms": 0},
                {"id": "late", "output": "yes", "latency_ms": 1}
            ]
        })).unwrap();
        let saved = run_spec(&store, &spec).unwrap();
        let run = load_run(&store, &saved.id).unwrap().unwrap();
        assert_eq!((run.passed, run.failed, run.errors), (1, 1, 1));
        assert!(!run.results[0].passed && run.results[0].error.is_some());
        assert!(run.results[1].passed && run.results[1].error.is_none());
        assert!(!run.results[2].passed && run.results[2].error.is_none());
        let rows = json!(run.results);
        assert_eq!(rows[0]["latency_recorded"], false);
        assert_eq!(rows[1]["latency_recorded"], true);
        assert_eq!(rows[1]["latency_ms"], 0);
    }

    #[test]
    fn missing_and_explicitly_empty_outputs_have_different_verdicts() {
        let store = Store::in_memory().unwrap();
        let mut spec: EvalSpec = serde_json::from_value(json!({
            "name": "blank",
            "items": [
                {"id": "absent", "expected": ""},
                {"id": "present", "expected": "", "output": ""},
                {"id": "unknown", "output": ""}
            ]
        })).unwrap();
        let run = run_spec(&store, &spec).unwrap();
        assert_eq!((run.passed, run.failed, run.errors), (1, 0, 2));
        assert!(run.results[1].passed);
        spec.scorers = vec![Scorer::Regex { pattern: "^$".into() }];
        let run = run_spec(&store, &spec).unwrap();
        assert_eq!((run.passed, run.failed, run.errors), (2, 0, 1));
        assert!(run.results[0].error.is_some());
    }

    #[test]
    fn comparing_results_reports_coverage_and_requires_a_shared_verdict() {
        let baseline = json!({"tasks":[
            {"id":"same","runs":[{"pass":true}]},
            {"id":"old","runs":[{"pass":true}]},
            {"id":"missing","runs":[{"pass":false,"error":"not recorded"}]}
        ]});
        let candidate = json!({"tasks":[
            {"id":"same","runs":[{"pass":true}]},
            {"id":"new","runs":[{"pass":true}]},
            {"id":"missing","runs":[{"pass":true}]}
        ]});
        let diff = diff_summaries(&baseline, &candidate).unwrap();
        assert_eq!(diff.unchanged, 1);
        assert!(diff.regressions.is_empty() && diff.improvements.is_empty());
        let report = json!(diff);
        assert_eq!(report["baseline_only"], json!(["old#0"]));
        assert_eq!(report["candidate_only"], json!(["new#0"]));
        assert_eq!(report["unscored"], json!(["missing#0"]));
        for other in ["unrelated", "missing"] {
            let disjoint = json!({"tasks":[{"id":other,"runs":[{"pass":true}]}]});
            assert!(diff_summaries(&baseline, &disjoint).is_err());
        }
    }

    #[test]
    fn malformed_summaries_do_not_supply_missing_ids_or_verdicts() {
        let valid = json!({"id":"t","runs":[{"pass":true}]});
        let baseline = json!({"tasks":[valid]});
        for invalid in [
            json!({"runs":[{"pass":false}]}),
            json!({"id":" ","runs":[{"pass":true}]}),
            json!({"id":"other","runs":null}),
            json!({"id":"other","runs":[{"pass":"false"}]}),
            json!({"id":"other","runs":[{}]})
        ] {
            assert!(diff_summaries(&baseline, &json!({"tasks":[valid,invalid]})).is_err());
        }
    }

    #[test]
    fn a_spec_run_is_listed_from_a_file_store() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(&dir.path().join("heron.db")).unwrap();
        let run = run_spec(&store, &EvalSpec {
            name: "kept".into(),
            items: vec![EvalItem { id: "a".into(), input: json!("q"), expected: json!("yes"), output: json!("yes"), latency_ms: Some(1) }],
            scorers: vec![Scorer::ExactMatch],
        }).unwrap();
        let listed = list_runs(&store).unwrap();
        assert_eq!(listed[0]["id"], run.id);
        assert_eq!(load_run(&store, &run.id).unwrap().unwrap().passed, 1);
    }

    #[test]
    fn human_labels_accept_pass_fail_words() {
        assert_eq!(human_verdict(&json!("pass")), Some(true));
        assert_eq!(human_verdict(&json!("FAIL")), Some(false));
        assert_eq!(human_verdict(&json!({"pass": false, "critique": "wrong"})), Some(false));
        assert_eq!(human_verdict(&json!("maybe")), None);
    }
}
