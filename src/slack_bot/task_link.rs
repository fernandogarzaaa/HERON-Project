use super::{bot_channel, App, Slack, Surface, API};
use crate::channel_pair::Paired;
use crate::store::Store;
use anyhow::{anyhow, ensure, Result};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::LazyLock;
use std::time::Duration;

#[cfg(test)]
mod tests;

struct Selection {
    host: String,
    channel: String,
    message_ts: String,
    thread: Option<String>,
}

impl Selection {
    fn parse(url: &str) -> Option<Self> {
        static ARCHIVE: LazyLock<Regex> = LazyLock::new(|| Regex::new(
            r"\Ahttps://([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.slack\.com)/archives/([CGD][A-Z0-9]{1,63})/p([0-9]{10})([0-9]{6})(?:\?([a-zA-Z0-9_=&.]+))?\z",
        ).unwrap());
        if url.len() > 512 {
            return None;
        }
        let parts = ARCHIVE.captures(url)?;
        let channel = parts[2].to_string();
        let mut thread = None;
        let mut cid = false;
        if let Some(query) = parts.get(5) {
            for field in query.as_str().split('&') {
                match field.split_once('=')? {
                    ("cid", id) if !cid && id == channel => cid = true,
                    ("thread_ts", ts) if thread.is_none() => {
                        let (seconds, fraction) = ts.split_once('.')?;
                        if seconds.len() != 10 || fraction.len() != 6 || !seconds.bytes().chain(fraction.bytes()).all(|c| c.is_ascii_digit()) {
                            return None;
                        }
                        thread = Some(ts.to_string());
                    }
                    _ => return None,
                }
            }
        }
        Some(Self { host: parts[1].into(), channel, message_ts: format!("{}.{}", &parts[3], &parts[4]), thread })
    }

    fn url(&self) -> String {
        let mut url = format!("https://{}/archives/{}/p{}", self.host, self.channel, self.message_ts.replace('.', ""));
        if let Some(ts) = &self.thread {
            url.push_str(&format!("?thread_ts={ts}&cid={}", self.channel));
        }
        url
    }
}

#[derive(Serialize, Deserialize)]
struct Link {
    team: String,
    owner: String,
    bot: String,
    permalink: String,
}

#[derive(PartialEq)]
struct Access {
    owner: Paired,
    generation: String,
}

fn unavailable() -> anyhow::Error {
    anyhow!("Slack message unavailable")
}

impl Access {
    fn current(store: &Store) -> Result<Self> {
        ensure!(bot_channel::is_on(store, Surface::Slack), unavailable());
        Ok(Self {
            owner: bot_channel::owner(store, Surface::Slack).ok_or_else(unavailable)?,
            generation: bot_channel::generation(store, Surface::Slack),
        })
    }

    async fn lookup(&self, store: &Store, slack: &Slack, selected: &Selection, saved: Option<&Link>) -> Result<Link> {
        ensure!(Self::current(store)? == *self, unavailable());
        if let Some(saved) = saved {
            ensure!(saved.team == self.owner.account_id && saved.owner == self.owner.sender_id, unavailable());
        }
        let auth = slack.call("auth.test", &slack.bot_token, json!({})).await?;
        let bot = auth["bot_id"].as_str().filter(|s| !s.is_empty()).ok_or_else(unavailable)?;
        let workspace = auth["url"].as_str().ok_or_else(unavailable)?;
        ensure!(auth["team_id"].as_str() == Some(self.owner.account_id.as_str()), unavailable());
        ensure!(workspace.trim_end_matches('/') == format!("https://{}", selected.host), unavailable());
        ensure!(saved.is_none_or(|link| link.bot == bot), unavailable());
        ensure!(Self::current(store)? == *self, unavailable());
        let response = slack.client.get(format!("{}/chat.getPermalink", slack.base))
            .bearer_auth(&slack.bot_token)
            .query(&[("channel", &selected.channel), ("message_ts", &selected.message_ts)])
            .send().await?.error_for_status()?.json::<Value>().await?;
        ensure!(response["ok"] == true && response["channel"].as_str() == Some(selected.channel.as_str()), unavailable());
        let found = response["permalink"].as_str().and_then(Selection::parse).ok_or_else(unavailable)?;
        ensure!(found.host == selected.host && found.channel == selected.channel && found.message_ts == selected.message_ts, unavailable());
        ensure!(selected.thread.is_none() || found.thread == selected.thread, unavailable());
        let permalink = found.url();
        ensure!(saved.is_none_or(|link| link.permalink == permalink), unavailable());
        ensure!(Self::current(store)? == *self, unavailable());
        Ok(Link { team: self.owner.account_id.clone(), owner: self.owner.sender_id.clone(), bot: bot.into(), permalink })
    }
}

async fn resolve(app: &App, url: &str, saved: Option<&Link>) -> Result<Link> {
    let selected = Selection::parse(url).ok_or_else(unavailable)?;
    let access = Access::current(&app.store)?;
    let cfg = app.cfg();
    ensure!(bot_channel::connected(&cfg, Surface::Slack), unavailable());
    let slack = Slack {
        client: reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).timeout(Duration::from_secs(10)).build()?,
        base: API.into(),
        bot_token: bot_channel::secret(&cfg, "slack_bot_token")?,
    };
    access.lookup(&app.store, &slack, &selected, saved).await
}

pub(crate) async fn create(app: &App, title: &str, url: &str) -> Result<i64> {
    let link = resolve(app, url, None).await?;
    app.store.add_slack_task(title, &serde_json::to_string(&link)?)
}

pub(crate) async fn open(app: &App, id: i64) -> Result<String> {
    let raw = app.store.slack_task_source(id)?.ok_or_else(unavailable)?;
    let saved: Link = serde_json::from_str(&raw)?;
    let link = resolve(app, &saved.permalink, Some(&saved)).await?;
    ensure!(app.store.slack_task_source(id)?.as_deref() == Some(raw.as_str()), unavailable());
    Ok(link.permalink)
}
