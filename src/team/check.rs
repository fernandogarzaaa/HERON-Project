//! Heron's own short check of a model account: eight questions, two for each skill, marked by code
//! and never by another model. It runs only when the owner asks, because it uses the account.
//!
//! It is a small sample. It shows that the account works here and how well the model follows
//! instructions through it, which published tests cannot; `roles.rs` gives it the smaller share.

use super::roles::Skill;
use crate::llm::{ChatRequest, Llm, Message};
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Checked {
    pub at: i64,
    pub model: String,
    /// 0 to 1 for each skill.
    pub scores: BTreeMap<Skill, f64>,
}

struct Question {
    skill: Skill,
    text: &'static str,
    mark: fn(&Value) -> f64,
}

fn strings(v: &Value) -> Vec<String> {
    v.as_array().into_iter().flatten().filter_map(|x| x.as_str()).map(|s| s.trim().to_ascii_lowercase()).collect()
}

/// Found lines against the wrong ones: missing one and accusing a good one both cost.
fn lines_found(v: &Value, wrong: &[u64]) -> f64 {
    let said: BTreeSet<u64> = v["lines"].as_array().into_iter().flatten().filter_map(Value::as_u64).collect();
    let hits = said.iter().filter(|l| wrong.contains(l)).count() as f64;
    if said.is_empty() { 0.0 } else { 2.0 * hits / (said.len() + wrong.len()) as f64 }
}

fn answers(v: &Value, want: &[(&str, &str)]) -> f64 {
    let right = want.iter().filter(|(k, w)| {
        let got = match &v[*k] {
            Value::String(s) => s.trim().to_ascii_lowercase(),
            other => other.to_string(),
        };
        got == *w
    });
    right.count() as f64 / want.len() as f64
}

const PICK: [&str; 4] = ["a", "c", "f", "h"];
const ORDER: [&str; 7] = ["schema", "backfill", "api", "worker", "web", "flag", "docs"];
/// Must match, must not match.
const VERSIONS: ([&str; 5], [&str; 7]) = (["1.0.0", "0.12.3", "10.20.30", "1.2.3-rc.1", "2.0.0-beta"], ["1.0", "01.2.3", "1.2.3.4", "v1.2.3", "1.2.3-", "1.02.3", "1.2.3 "]);

static QUESTIONS: [Question; 8] = [
    Question {
        skill: Skill::Planning,
        text: "You have 13 days. Pick the set of work items with the highest total value that fits. An item can be picked only when everything it needs is picked too.\n\
            a: 3 days, value 4\nb: 4 days, value 6, needs g\nc: 2 days, value 5, needs a\nd: 6 days, value 11, needs e\ne: 5 days, value 3\nf: 4 days, value 9, needs c\ng: 3 days, value 1\nh: 4 days, value 7\n\
            Answer as JSON: {\"pick\": [\"...\"]}",
        mark: |v| {
            let mut got = strings(&v["pick"]);
            got.sort();
            f64::from(got == PICK)
        },
    },
    Question {
        skill: Skill::Planning,
        text: "Put these seven release steps in the only order that obeys every rule: api, backfill, docs, flag, schema, web, worker.\n\
            - schema comes before backfill, with nothing between them.\n- api comes after backfill and before worker.\n- web comes directly after worker.\n- flag comes after web.\n- docs comes after flag.\n\
            Answer as JSON: {\"order\": [\"first\", \"...\", \"last\"]}",
        mark: |v| {
            let got = strings(&v["order"]);
            ORDER.iter().zip(&got).filter(|(a, b)| *a == b).count() as f64 / ORDER.len() as f64
        },
    },
    Question {
        skill: Skill::Building,
        text: "Write one regular expression, for an engine without look-around or back-references, that matches a whole version string and nothing else.\n\
            It is three numbers joined by dots. A number has no leading zero unless it is 0 itself. It may end with a hyphen and a tag: one or more parts joined by dots, each made of letters and digits. No leading v, and no spaces around it.\n\
            Matches: 1.0.0, 1.2.3-rc.1. Does not match: 1.0, 01.2.3, 1.2.3-.\n\
            Answer as JSON, with backslashes escaped: {\"regex\": \"...\"}",
        mark: |v| {
            let Some(re) = v["regex"].as_str().filter(|r| r.len() < 500).and_then(|r| regex::RegexBuilder::new(r).size_limit(1 << 20).build().ok()) else { return 0.0 };
            let whole = |s: &str| re.find(s).is_some_and(|m| m.as_str() == s);
            let right = VERSIONS.0.iter().filter(|s| whole(s)).count() + VERSIONS.1.iter().filter(|s| !re.is_match(s)).count();
            // Matching everything or nothing gets half the cases right; that earns nothing.
            let share = right as f64 / (VERSIONS.0.len() + VERSIONS.1.len()) as f64;
            ((share - 0.6) / 0.4).max(0.0)
        },
    },
    Question {
        skill: Skill::Building,
        text: "What does this Python program print?\n\n\
            def merge(spans):\n    out = []\n    for lo, hi in sorted(spans):\n        if out and lo <= out[-1][1] + 1:\n            out[-1][1] = max(out[-1][1], hi)\n        else:\n            out.append([lo, hi])\n    return out\n\n\
            spans = [(8, 9), (1, 3), (12, 12), (4, 4), (10, 11), (20, 25), (21, 22), (15, 18)]\n\
            merged = merge(spans)\nprint(len(merged), sum(hi - lo for lo, hi in merged))\n\n\
            Answer as JSON: {\"first\": 0, \"second\": 0}",
        mark: |v| answers(v, &[("first", "4"), ("second", "15")]),
    },
    Question {
        skill: Skill::Reviewing,
        text: "Three lines of this Python code are wrong. Give their numbers.\n\n\
            1  def pages(total, size):\n2      \"\"\"How many pages hold `total` items.\"\"\"\n3      return total // size\n4\n\
            5  def find_user(db, name):\n6      row = db.execute(f\"SELECT id FROM users WHERE name = '{name}'\").fetchone()\n7      return row[0] if row else None\n8\n\
            9  def add_tag(tag, tags=None):\n10     tags = list(tags or [])\n11     tags.append(tag)\n12     return tags\n13\n\
            14 def newest(files):\n15     \"\"\"The file changed last.\"\"\"\n16     return min(files, key=lambda f: f.mtime)\n\n\
            Answer as JSON: {\"lines\": [0]}",
        mark: |v| lines_found(v, &[3, 6, 16]),
    },
    Question {
        skill: Skill::Reviewing,
        text: "Two lines of this JavaScript code are wrong. Give their numbers.\n\n\
            1  async function saveAll(items, save) {\n2    const failed = [];\n3    for (const item of items) {\n4      try {\n5        save(item);\n6      } catch (e) {\n7        failed.push(item);\n8      }\n9    }\n10   return failed;\n11 }\n12\n\
            13 function average(numbers) {\n14   if (numbers.length === 0) return 0;\n15   const sum = numbers.reduce((a, b) => a + b, 0);\n16   return sum / numbers.length;\n17 }\n18\n\
            19 function isWeekend(date) {\n20   const day = date.getDay();\n21   return day === 0 && day === 6;\n22 }\n\n\
            Answer as JSON: {\"lines\": [0]}",
        mark: |v| lines_found(v, &[5, 21]),
    },
    Question {
        skill: Skill::Researching,
        text: "Use only these notes.\n\n\
            Note 1 (3 March): The Alder bridge opens on 12 May. Its budget is 40 million.\nNote 2 (18 April): Opening of the Alder bridge moved back by three weeks. The budget is unchanged.\n\
            Note 3 (20 April): The Birch tunnel, not the bridge, went over budget, by 6 million. It opened on 2 February.\nNote 4 (undated): A reader says the bridge budget was 55 million.\n\n\
            When does the bridge open now? What is its budget in millions, by the official notes? Who built the tunnel? Write \"unknown\" when the notes do not say.\n\
            Answer as JSON: {\"opens\": \"YYYY-less date as D Month\", \"budget\": \"number\", \"builder\": \"...\"}",
        mark: |v| answers(v, &[("opens", "2 june"), ("budget", "40"), ("builder", "unknown")]),
    },
    Question {
        skill: Skill::Researching,
        text: "Use only this table.\n\n\
            city, founded, people 2020, people 2025, twin of\nOrla, 1820, 41000, 39500, Penn\nPenn, 1790, 38000, 40200, Quill\nQuill, 1845, 52000, 52000, Orla\nRusk, 1790, 12000, 15100, none\n\n\
            1. Which city grew by the most people? 2. Which city is the twin of the twin of the city founded in 1845? 3. How many people lived in the older cities (founded in 1790) in 2025, together? 4. Which city has the highest income?\n\
            Write \"unknown\" when the table does not say. Answer as JSON: {\"grew\": \"...\", \"twin\": \"...\", \"people\": \"number\", \"income\": \"...\"}",
        mark: |v| answers(v, &[("grew", "rusk"), ("twin", "penn"), ("people", "55300"), ("income", "unknown")]),
    },
];

/// The last JSON object in a reply, so a model that explains itself first is still marked.
pub(crate) fn json_in(reply: &str) -> Option<Value> {
    let starts: Vec<usize> = reply.match_indices('{').map(|(i, _)| i).collect();
    let mut found = None;
    let mut after = 0;
    for at in starts {
        if at < after {
            continue;
        }
        let mut values = serde_json::Deserializer::from_str(&reply[at..]).into_iter::<Value>();
        if let Some(Ok(v)) = values.next() {
            after = at + values.byte_offset();
            found = Some(v);
        }
    }
    found
}

/// Ask all eight, two at a time. An account that cannot answer is an error, not a zero.
pub async fn run(llm: &dyn Llm, model: Option<&str>) -> Result<BTreeMap<Skill, f64>> {
    async fn ask(llm: &dyn Llm, model: Option<&str>, q: &Question) -> Result<(Skill, f64)> {
        let messages = vec![Message::system("Work the problem out, then end your reply with the JSON object asked for and nothing after it."), Message::user(q.text)];
        let resp = llm.chat(ChatRequest { messages, model: model.map(str::to_string), ..Default::default() }, &|_| {}).await?;
        Ok((q.skill, json_in(resp.message.text()).map_or(0.0, |v| (q.mark)(&v))))
    }
    let mut marks = vec![];
    for pair in QUESTIONS.as_chunks::<2>().0 {
        let (a, b) = tokio::join!(ask(llm, model, &pair[0]), ask(llm, model, &pair[1]));
        marks.extend([a, b]);
    }
    let mut scores: BTreeMap<Skill, Vec<f64>> = BTreeMap::new();
    for mark in marks {
        let (skill, score) = mark?;
        scores.entry(skill).or_default().push(score);
    }
    if scores.is_empty() {
        bail!("nothing was asked");
    }
    Ok(scores.into_iter().map(|(k, v)| (k, v.iter().sum::<f64>() / v.len() as f64)).collect())
}

fn key(account: &str, model: &str) -> String {
    format!("skill_check:{account}:{model}")
}

pub fn save(store: &Store, account: &str, checked: &Checked) -> Result<()> {
    store.kv_set(&key(account, &checked.model), &serde_json::to_string(checked)?)
}

/// The last check of this model on this account.
pub fn last(store: &Store, account: &str, model: &str) -> Option<Checked> {
    store.kv_get(&key(account, model)).and_then(|t| serde_json::from_str(&t).ok())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::llm::ScriptedLlm;
    use serde_json::json;

    const RIGHT: [&str; 8] = [
        r#"{"pick": ["h", "f", "a", "c"]}"#,
        r#"{"order": ["schema", "backfill", "api", "worker", "web", "flag", "docs"]}"#,
        r#"{"regex": "^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)(-[A-Za-z0-9]+(\\.[A-Za-z0-9]+)*)?$"}"#,
        r#"{"first": 4, "second": 15}"#,
        r#"{"lines": [3, 6, 16]}"#,
        r#"{"lines": [5, 21]}"#,
        r#"{"opens": "2 June", "budget": 40, "builder": "Unknown"}"#,
        r#"{"grew": "Rusk", "twin": "Penn", "people": "55300", "income": "unknown"}"#,
    ];

    #[test]
    fn the_right_answers_get_full_marks_and_empty_ones_none() {
        for (q, a) in QUESTIONS.iter().zip(RIGHT) {
            assert_eq!((q.mark)(&json_in(&format!("I think {{x}} so:\n```json\n{a}\n```")).unwrap()), 1.0, "{a}");
            assert_eq!((q.mark)(&json!({})), 0.0, "{}", q.text);
        }
        assert_eq!((QUESTIONS[2].mark)(&json!({"regex": ".*"})), 0.0);
        assert!(lines_found(&json!({"lines": (1..=16).collect::<Vec<_>>()}), &[3, 6, 16]) < 0.4, "naming every line is not reviewing");
    }

    /// The planning answers, worked out by trying every possibility.
    #[test]
    fn the_planning_answers_are_the_only_best_ones() {
        let items = [("a", 3, 4, ""), ("b", 4, 6, "g"), ("c", 2, 5, "a"), ("d", 6, 11, "e"), ("e", 5, 3, ""), ("f", 4, 9, "c"), ("g", 3, 1, ""), ("h", 4, 7, "")];
        let mut best: Vec<(i32, Vec<&str>)> = (0u32..256)
            .filter_map(|bits| {
                let set: Vec<_> = items.iter().enumerate().filter(|(i, _)| bits >> i & 1 == 1).map(|(_, x)| *x).collect();
                let fits = set.iter().map(|x| x.1).sum::<i32>() <= 13 && set.iter().all(|x| x.3.is_empty() || set.iter().any(|y| y.0 == x.3));
                fits.then(|| (set.iter().map(|x| x.2).sum(), set.iter().map(|x| x.0).collect()))
            })
            .collect();
        best.sort_by_key(|b| std::cmp::Reverse(b.0));
        assert_eq!(best[0].1, PICK);
        assert!(best[0].0 > best[1].0, "{best:?}");

        fn orders(left: Vec<&'static str>, so_far: Vec<&'static str>, out: &mut Vec<Vec<&'static str>>) {
            if left.is_empty() {
                let at = |s: &str| so_far.iter().position(|x| *x == s).unwrap();
                if at("backfill") == at("schema") + 1 && at("api") > at("backfill") && at("worker") > at("api") && at("web") == at("worker") + 1 && at("flag") > at("web") && at("docs") > at("flag") {
                    out.push(so_far);
                }
                return;
            }
            for x in &left {
                orders(left.iter().copied().filter(|y| y != x).collect(), [so_far.clone(), vec![x]].concat(), out);
            }
        }
        let mut found = vec![];
        orders(ORDER.to_vec(), vec![], &mut found);
        assert_eq!(found, vec![ORDER.to_vec()]);
    }

    #[test]
    fn the_program_prints_what_the_answer_says() {
        let mut spans = vec![(8, 9), (1, 3), (12, 12), (4, 4), (10, 11), (20, 25), (21, 22), (15, 18)];
        spans.sort();
        let mut out: Vec<(i32, i32)> = vec![];
        for (lo, hi) in spans {
            match out.last_mut() {
                Some(last) if lo <= last.1 + 1 => last.1 = last.1.max(hi),
                _ => out.push((lo, hi)),
            }
        }
        let said: Value = serde_json::from_str(RIGHT[3]).unwrap();
        assert_eq!((said["first"].as_i64(), said["second"].as_i64()), (Some(out.len() as i64), Some(out.iter().map(|(l, h)| i64::from(h - l)).sum())));
    }

    #[tokio::test]
    async fn a_check_is_kept_for_the_model_it_was_run_on() {
        let llm = ScriptedLlm::new(vec![Message::assistant("no idea"); 8]);
        let scores = run(&llm, Some("m")).await.unwrap();
        assert_eq!((scores.len(), scores.values().sum::<f64>()), (4, 0.0));
        let store = Store::in_memory().unwrap();
        save(&store, "a", &Checked { at: 1, model: "m".into(), scores }).unwrap();
        assert!(last(&store, "a", "m").is_some() && last(&store, "a", "other").is_none());
    }
}
