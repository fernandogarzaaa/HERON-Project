use super::*;

#[derive(Serialize)]
struct StepAt<'a> {
    number: usize,
    step: &'a Step,
}

#[derive(Serialize)]
struct InputChange<'a> {
    name: &'a str,
    before: Option<bool>,
    after: Option<bool>,
}

#[derive(Serialize)]
struct Comparison<'a> {
    key: String,
    name: &'a str,
    at: i64,
    linked_bot: bool,
    local_inputs: Vec<&'a str>,
    new_destinations: Vec<String>,
    inserted_steps: Vec<StepAt<'a>>,
    removed_steps: Vec<StepAt<'a>>,
    changed_inputs: Vec<InputChange<'a>>,
    previous_rules: Option<&'a str>,
    previous_about: Option<&'a str>,
}

fn step_changes<'a>(old: &'a [Step], new: &'a [Step]) -> (Vec<StepAt<'a>>, Vec<StepAt<'a>>) {
    let mut common = vec![vec![0; new.len() + 1]; old.len() + 1];
    for (i, left) in old.iter().enumerate().rev() {
        for (j, right) in new.iter().enumerate().rev() {
            common[i][j] = if left == right {
                1 + common[i + 1][j + 1]
            } else {
                common[i + 1][j].max(common[i][j + 1])
            };
        }
    }
    let (mut inserted, mut removed) = (Vec::new(), Vec::new());
    let (mut i, mut j) = (0, 0);
    while i < old.len() || j < new.len() {
        if old.get(i) == new.get(j) {
            i += 1;
            j += 1;
        } else if j == new.len() || (i < old.len() && common[i + 1][j] >= common[i][j + 1]) {
            removed.push(StepAt { number: i + 1, step: &old[i] });
            i += 1;
        } else {
            inserted.push(StepAt { number: j + 1, step: &new[j] });
            j += 1;
        }
    }
    (inserted, removed)
}

fn destinations(job: &Job) -> BTreeSet<String> {
    let mut set = BTreeSet::new();
    addresses(&json!([job.steps, job.rules]), &mut set);
    set
}

fn inputs(job: &Job) -> BTreeMap<&str, bool> {
    job.inputs.iter().map(|item| (item.name.as_str(), item.changes)).collect()
}

pub(super) fn preview(store: &Store, thing: &Thing, installed: &[Added]) -> Result<(String, Value)> {
    let Thing::Job(job) = thing else { return Ok((thing.check(), json!([]))) };
    let name = looks_like(&job.name);
    let matches = installed.iter().rev().filter(|entry| {
        entry.job.name == job.name || (!name.is_empty() && looks_like(&entry.job.name) == name)
    });
    let saved = remembered(store);
    let after = inputs(job);
    let incoming = destinations(job);
    let mut comparisons = vec![];
    for entry in matches {
        let old = &entry.job;
        let key = format!("file:{}", entry.id);
        let before = inputs(old);
        let names: BTreeSet<_> = before.keys().chain(after.keys()).copied().collect();
        let changed_inputs = names.into_iter().filter(|name| before.get(name) != after.get(name)).map(|name| InputChange {
            name,
            before: before.get(name).copied(),
            after: after.get(name).copied(),
        }).collect();
        let local_inputs = old.inputs.iter().filter(|i| {
            !i.value.is_empty() || saved.get(&key).is_some_and(|values| values.contains_key(&i.name))
        }).map(|i| i.name.as_str()).collect();
        let (inserted_steps, removed_steps) = step_changes(&old.steps, &job.steps);
        comparisons.push(Comparison {
            key,
            name: &old.name,
            at: entry.at,
            linked_bot: entry.bot.is_some(),
            local_inputs,
            new_destinations: incoming.difference(&destinations(old)).cloned().collect(),
            inserted_steps,
            removed_steps,
            changed_inputs,
            previous_rules: (old.rules != job.rules).then_some(old.rules.as_str()),
            previous_about: (old.about != job.about).then_some(old.about.as_str()),
        });
    }
    let check = if comparisons.is_empty() {
        thing.check()
    } else {
        crate::util::sha256_hex(&serde_json::to_vec(&(thing.check(), &comparisons))?)
    };
    Ok((check, serde_json::to_value(comparisons)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inserting_an_external_step_among_repeated_steps_keeps_other_steps_in_order() {
        let store = Store::in_memory().unwrap();
        let first = json!({"heron":"job","format":1,"job":{"name":"List","steps":[
            {"text":"Check","how":"you"},{"text":"Check","how":"you"},{"text":"Save","how":"files"}
        ]}});
        let text = first.to_string();
        add(&store, &text, &Thing::read(&text).unwrap().check(), None, 3).unwrap();
        let mut revised = first;
        revised["job"]["steps"].as_array_mut().unwrap().insert(1, json!({"text":"Open new.example","how":"browser"}));
        let preview = review(&store, &revised.to_string()).unwrap();
        let changes = &preview["comparisons"][0];
        assert_eq!(changes["removed_steps"], json!([]));
        assert_eq!(changes["inserted_steps"], json!([{"number":2,"step":{"text":"Open new.example","how":"browser","asks":true}}]));
        revised["job"]["name"] = json!("Monthly plan");
        assert_eq!(review(&store, &revised.to_string()).unwrap()["comparisons"], json!([]));
        assert_eq!(added(&store).unwrap().len(), 1);
    }
}
