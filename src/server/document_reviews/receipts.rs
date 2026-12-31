use super::*;

#[derive(Serialize, Deserialize, PartialEq)]
pub(super) enum State {
    NoReceipt,
    Waiting { response_id: String, active: bool },
    Done { text: String },
    Stopped,
}

#[derive(Serialize, Deserialize)]
pub(super) struct Job {
    id: String,
    model: String,
    owner: String,
    window: Window,
    pub(super) created: i64,
    pub(super) state: State,
    held: Option<Hold>,
    reserved_usd: f64,
    charged_usd: Option<f64>,
}

impl Job {
    pub(super) fn check_account(&self, cfg: &Config, key: &str) -> Result<()> {
        ensure!(direct(cfg) && self.model == cfg.llm.model && self.owner == sha256_hex(key.as_bytes()),
            "Choose the same OpenAI API account and model to check this review.");
        Ok(())
    }

    pub(super) fn public(&self) -> Value {
        let (status, text) = match &self.state {
            State::NoReceipt => ("unconfirmed", None),
            State::Waiting { active, .. } => (if *active { "working" } else { "queued" }, None),
            State::Done { text } => ("completed", Some(text)),
            State::Stopped => ("stopped", None),
        };
        json!({"id":self.id,"model":self.model,"created":self.created,"window":self.window,"status":status,
            "text":text,"reserved_usd":self.reserved_usd,"charged_usd":self.charged_usd})
    }
}

pub(super) fn receipt(store: &Store, key: &str, raw: &str) -> Result<Job> {
    let job: Job = store.open_intelligence(raw)?;
    ensure!(key.strip_prefix(PREFIX) == Some(job.id.as_str()), "This review record changed.");
    Ok(job)
}

pub(super) fn load(store: &Store, id: &str) -> Result<Option<Job>> {
    ensure!(id.len() == 64 && id.bytes().all(|b| b.is_ascii_hexdigit()), "Invalid review ID.");
    let key = format!("{PREFIX}{id}");
    store.kv_read(&key)?.map(|v| receipt(store, &key, &v)).transpose()
}

pub(super) fn claim(store: &Store, cfg: &Config, owner: &str, doc: &Document, window: Window, quote: &Quote) -> Result<(Job, bool)> {
    let id = doc.id();
    let key = format!("{PREFIX}{id}");
    store.with_conn(|db| {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if tx.execute("INSERT INTO kv(k,v) VALUES (?1,'') ON CONFLICT(k) DO NOTHING", [&key])? == 0 {
            let raw: String = tx.query_row("SELECT v FROM kv WHERE k=?", [&key], |row| row.get(0))?;
            return Ok((receipt(store, &key, &raw)?, false));
        }
        let held = quote.reserve(&tx, cfg)?;
        let job = Job {
            id, model:cfg.llm.model.clone(), owner:sha256_hex(owner.as_bytes()), window,
            created:now_ts(), state:State::NoReceipt, held:Some(held),
            reserved_usd:quote.hold_usd(), charged_usd:None,
        };
        tx.execute("UPDATE kv SET v=? WHERE k=?", params![store.seal_intelligence(&job)?, key])?;
        tx.commit()?;
        Ok((job, true))
    })
}

/// The provider turned the request down before doing any work: take it back as if it was never sent.
pub(super) fn withdraw(store: &Store, id: &str) -> Result<()> {
    remove(store, id, |job| matches!(job.state, State::NoReceipt), false)
}

/// The owner is done with a review that has no answer, and says whether the provider charged for it.
/// One the provider still works on will be charged, so its estimate can't be taken back.
pub(super) fn discard(store: &Store, id: &str, charged: bool, now: i64) -> Result<()> {
    remove(store, id, |job| now - job.created >= paid_text::STILL_OPEN && match job.state {
        State::NoReceipt | State::Stopped => true,
        State::Waiting { .. } => charged,
        State::Done { .. } => false,
    }, charged)
}

fn remove(store: &Store, id: &str, fits: impl Fn(&Job) -> bool, charged: bool) -> Result<()> {
    let key = format!("{PREFIX}{id}");
    store.with_conn(|db| {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let raw: String = tx.query_row("SELECT v FROM kv WHERE k=?", [&key], |row| row.get(0))?;
        let job = receipt(store, &key, &raw)?;
        ensure!(fits(&job), "Only a review without an answer can be removed, a quarter of an hour after it was sent. One that the provider has started will be charged.");
        if let Some(held) = &job.held {
            held.resolve(&tx, charged)?;
        }
        tx.execute("DELETE FROM kv WHERE k=?", [&key])?;
        Ok(tx.commit()?)
    })
}

/// The reservations that a saved review still holds.
pub(super) fn held(store: &Store) -> Result<Vec<i64>> {
    let rows = store.kv_with_prefix(PREFIX)?;
    let jobs = rows.iter().map(|(k, v)| receipt(store, k, v)).collect::<Result<Vec<_>>>()?;
    Ok(jobs.iter().filter_map(|job| job.held.as_ref()).map(Hold::event).collect())
}

pub(super) fn save(store: &Store, prior: Job, raw: &Value) -> Result<Value> {
    let key = format!("{PREFIX}{}", prior.id);
    let window = &raw["background_options"]["completion_window"];
    ensure!(window.is_null() || *window == json!(prior.window)
        || (prior.window == Window::Standard && *window == "soonest"),
        "The provider returned another processing window. Check the provider bill.");
    ensure!(raw["service_tier"].is_null() || raw["service_tier"] == "default",
        "The provider returned a different rate. Check the provider bill.");
    let (state, usage) = provider::result(store, raw, &prior.model, &prior.state)?;
    store.with_conn(|db| {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let stored: String = tx.query_row("SELECT v FROM kv WHERE k=?", [&key], |row| row.get(0))?;
        let mut current = receipt(store, &key, &stored)?;
        if current.state != prior.state || matches!(current.state, State::Done { .. } | State::Stopped) {
            return Ok(current.public());
        }
        ensure!(current.owner == prior.owner && current.model == prior.model && current.window == prior.window
            && current.created == prior.created, "The saved review changed.");
        current.state = state;
        if let Some(usage) = usage {
            let held = current.held.take().ok_or_else(|| anyhow!("This review was already counted."))?;
            current.charged_usd = Some(held.settle(&tx, &usage)?);
        }
        tx.execute("UPDATE kv SET v=? WHERE k=?", params![store.seal_intelligence(&current)?, key])?;
        tx.commit()?;
        Ok(current.public())
    })
}
