use crate::{
    app::App,
    config::Config,
    oauth::{AccountRef, Provider},
    util::sha256_hex,
};
use anyhow::{ensure, Result};
use std::{
    collections::{BTreeMap, HashMap},
    sync::{Arc, Mutex, MutexGuard},
};
use uuid::Uuid;

#[derive(Default)]
pub(crate) struct Access {
    accounts: Mutex<HashMap<AccountRef, String>>,
    pub(crate) email: Feed,
    pub(crate) calendar: Feed,
    local: [Mutex<Uuid>; 2],
}

#[derive(Clone)]
pub(super) struct Grant {
    pub revision: String,
    pub references: Option<Arc<str>>,
}

impl Grant {
    fn whole(revision: String) -> Self {
        Self {
            revision,
            references: None,
        }
    }
}

#[derive(Default)]
pub(crate) struct Feed(Mutex<Batch>);

#[derive(Default)]
pub(crate) struct Batch {
    generation: Uuid,
    saved: Option<(String, Grant)>,
}

impl Feed {
    pub(crate) fn generation(&self) -> Uuid {
        self.0.lock().unwrap_or_else(|e| e.into_inner()).generation
    }

    fn reset(&self) {
        *self.0.lock().unwrap_or_else(|e| e.into_inner()) = Batch::fresh();
    }

    pub(crate) fn failed(&self, generation: Uuid) {
        let mut batch = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if batch.generation == generation {
            batch.saved = None;
        }
    }

    fn checked(&self, generation: Option<Uuid>) -> Result<MutexGuard<'_, Batch>> {
        let batch = self.0.lock().unwrap_or_else(|e| e.into_inner());
        ensure!(
            generation.is_none_or(|expected| expected == batch.generation),
            "The account changed while syncing. Refresh its connection."
        );
        Ok(batch)
    }

    pub(crate) fn commit(&self, generation: Uuid) -> Result<MutexGuard<'_, Batch>> {
        let mut batch = self.checked(Some(generation))?;
        batch.saved = None;
        Ok(batch)
    }

    pub(crate) fn replace(&self, generation: Option<Uuid>, save: impl FnOnce(&mut Batch) -> Result<()>) -> Result<()> {
        let mut batch = self.checked(generation)?;
        let mut next = Batch::fresh();
        save(&mut next)?;
        *batch = next;
        Ok(())
    }

    fn verified(&self, config: &str) -> Option<Grant> {
        let batch = self.0.lock().unwrap_or_else(|e| e.into_inner());
        let (expected, grant) = batch.saved.as_ref()?;
        (expected == config).then(|| grant.clone())
    }
}

fn email_id(cfg: &Config) -> Result<Option<String>> {
    cfg.sources
        .email
        .as_ref()
        .map(|e| {
            let key = serde_json::to_vec(&(&e.host, e.port, e.tls, &e.username))?;
            Ok(sha256_hex(&key))
        })
        .transpose()
}

fn calendars_id(cfg: &Config) -> Result<String> {
    Ok(sha256_hex(&serde_json::to_vec(&cfg.sources.calendars)?))
}

impl Batch {
    fn fresh() -> Self {
        Self { generation: Uuid::new_v4(), saved: None }
    }

    fn record(&mut self, config: String, identity: &str, references: &[&str]) -> Result<()> {
        let mut visible = references.to_vec();
        visible.sort_unstable();
        visible.dedup();
        let refs = serde_json::to_string(&visible)?;
        let revision = sha256_hex(&serde_json::to_vec(&(self.generation.to_string(), identity, sha256_hex(refs.as_bytes())))?);
        let references = Some(Arc::from(refs));
        self.saved = Some((config, Grant { revision, references }));
        Ok(())
    }

    pub(crate) fn email(&mut self, cfg: &Config, references: &[&str]) -> Result<()> {
        if let Some(key) = email_id(cfg)? {
            self.record(key.clone(), &key, references)?;
        }
        Ok(())
    }

    pub(crate) fn calendar(&mut self, cfg: &Config, answered: &[(String, Vec<String>)]) -> Result<()> {
        if !answered.is_empty() {
            let mut links: Vec<_> = answered.iter().map(|(key, _)| key.as_str()).collect();
            links.sort_unstable();
            let references: Vec<_> = answered.iter().flat_map(|(_, refs)| refs.iter().map(String::as_str)).collect();
            self.record(calendars_id(cfg)?, &links.join("\n"), &references)?;
        }
        Ok(())
    }
}

impl Access {
    pub(crate) fn replace_accounts(&self, provider: Provider, verified: HashMap<AccountRef, String>) {
        let mut accounts = self.accounts.lock().unwrap_or_else(|e| e.into_inner());
        accounts.retain(|account, _| account.provider != provider);
        accounts.extend(verified);
    }

    pub(crate) fn confirm(&self, account: &AccountRef, generation: String) {
        self.accounts
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(account.clone(), generation);
    }

    pub(crate) fn revoke(&self, account: &AccountRef) {
        self.accounts.lock().unwrap_or_else(|e| e.into_inner()).remove(account);
    }

    pub(crate) fn with_local_revision<T>(&self, source: &str, apply: impl FnOnce(&mut Uuid) -> T) -> T {
        let slot = &self.local[usize::from(source == "calendar_local")];
        let mut revision = slot.lock().unwrap_or_else(|e| e.into_inner());
        if revision.is_nil() {
            *revision = Uuid::new_v4();
        }
        apply(&mut revision)
    }

    pub(crate) fn reset(&self, source: &str) {
        match source {
            "email" => self.email.reset(),
            "calendar" => self.calendar.reset(),
            "mail_local" | "calendar_local" => {
                self.with_local_revision(source, |current| *current = Uuid::new_v4());
            }
            _ => {}
        }
    }
}

pub(super) fn grants(app: &App, cfg: &Config) -> Result<BTreeMap<String, Grant>> {
    let evidence = &app.search_access;
    let mut result = BTreeMap::new();
    for name in ["mail_local", "calendar_local"] {
        if let Some(grant) = evidence.with_local_revision(name, |revision| -> Result<_> {
            Ok((app.store.kv_read(name)?.as_deref() == Some("1")).then(|| Grant::whole(revision.to_string())))
        })? {
            result.insert(name.into(), grant);
        }
    }
    if let Some(grant) = email_id(cfg)?.and_then(|id| evidence.email.verified(&id)) {
        result.insert("email".into(), grant);
    }
    if let Some(grant) = evidence.calendar.verified(&calendars_id(cfg)?) {
        result.insert("calendar".into(), grant);
    }
    for (account, generation) in evidence.accounts.lock().unwrap_or_else(|e| e.into_inner()).iter() {
        result.insert(account.mail_source(), Grant::whole(generation.clone()));
        result.insert(account.calendar_source(), Grant::whole(generation.clone()));
    }
    Ok(result)
}
