use super::read::{about_money, domain, facts, flat_html, gist, Mail};
use super::*;
use crate::app::App;
use crate::llm::{Message, ScriptedLlm};
use crate::oauth::{AccountRef, FakeProvider, Provider, ProviderHttp};
use crate::util::now_ts;
use serde_json::{json, Value};
use std::sync::Arc;

/// Noon on a day, so a time zone cannot move it.
fn noon(day: &str) -> i64 {
    parse_day(day).unwrap().and_hms_opt(12, 0, 0).unwrap().and_local_timezone(chrono::Local).earliest().unwrap().timestamp()
}

fn usd(cents: i64) -> Option<Money> {
    Some(Money { cents, currency: "USD".into() })
}

pub(crate) fn a_fact(name: &str, what: What, cents: i64, every: Option<Every>, day: Option<&str>, at: i64) -> Found {
    let slug = plain_slug(name);
    Found {
        name: name.into(),
        address: format!("billing@{slug}.test"),
        fact: Fact { what, amount: usd(cents).filter(|m| m.cents > 0), before: None, every, day: day.map(Into::into), at, quote: format!("Your {name} plan costs this"), subject: "Your receipt".into(), origin: "gmail:x".into(), reference: format!("{slug}{what:?}{at}"), checked: true },
    }
}

fn plain_slug(name: &str) -> String {
    name.chars().filter(char::is_ascii_alphanumeric).collect::<String>().to_lowercase()
}

fn charge(name: &str, cents: i64, day: &str) -> Found {
    a_fact(name, What::Charge, cents, Some(Every::Month), None, noon(day))
}

fn only(store: &Store) -> Bill {
    let all = list(store);
    assert_eq!(all.len(), 1, "{all:?}");
    all[0].clone()
}

fn mail(subject: &str, text: &str) -> Mail {
    Mail { origin: "gmail:x".into(), reference: subject.into(), sender: "Streamly".into(), address: "no-reply@mail.streamly.test".into(), subject: subject.into(), text: text.into(), at: noon("2026-12-01"), checked: true }
}

#[test]
fn only_amounts_and_days_that_stand_in_the_mail_count() {
    let mails = [
        mail("Your receipt", "Thanks for your payment. Streamly Premium, monthly. Total $12.99. Your plan renews on 1 January 2027."),
        mail("New price", "From 15 January your plan goes from €9,99 to €1.299,00 a month."),
    ];
    let with = |item: &str, kind: &str, more: Value| {
        let mut v = json!({"item": item, "kind": kind, "name": "Streamly", "amount": "$12.99", "currency": "USD", "every": "month", "day": null, "quote": "Streamly Premium, monthly. Total $12.99."});
        v.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        facts(&json!([v]).to_string(), &mails).unwrap()
    };
    let good = with("M1", "charge", json!({}));
    assert_eq!((good[0].name.as_str(), &good[0].fact.amount, good[0].fact.every), ("Streamly", &usd(1299), Some(Every::Month)));
    assert!(with("M1", "charge", json!({"amount": "$2.99"})).is_empty(), "part of a number is not the number");
    assert!(with("M1", "charge", json!({"amount": "$499.00"})).is_empty());
    assert!(with("M1", "charge", json!({"currency": "EUR"})).is_empty(), "the mail shows no euro");
    assert!(with("M1", "charge", json!({"quote": "You owe us a lot of money"})).is_empty());
    assert_eq!(with("M1", "renews", json!({"day": "2027-01-01"}))[0].fact.day.as_deref(), Some("2027-01-01"));
    assert!(with("M1", "renews", json!({"day": "2027-01-23"})).is_empty(), "no 23 in the mail");
    assert!(with("M1", "renews", json!({"day": "2031-01-01"})).is_empty());
    let dearer = with("M2", "price", json!({"amount": "€1.299,00", "before": "€9,99", "currency": "EUR", "day": "2027-01-15", "quote": "your plan goes from €9,99 to €1.299,00 a month"}));
    let f = &dearer[0].fact;
    assert_eq!((f.amount.as_ref().unwrap().cents, f.before.as_ref().unwrap().cents, f.day.as_deref()), (129_900, 999, Some("2027-01-15")));
    assert!(with("M7", "charge", json!({})).is_empty());
    assert!(facts("I can't do that.", &mails).is_none());
    assert_eq!(facts("[]", &mails), Some(vec![]));
}

#[test]
fn a_name_never_carries_a_link_or_a_number_to_call() {
    let mut m = mail("Renewal", "Call +1 800 555 0199 about Antivirus. Total $499.99 charged today.");
    m.sender = "Call +1 800 555 0199".into();
    let named = |name: &str| facts(&json!([{"item": "M1", "kind": "charge", "name": name, "amount": "$499.99", "currency": "USD", "quote": "Total $499.99 charged today"}]).to_string(), std::slice::from_ref(&m)).unwrap()[0].name.clone();
    assert_eq!(named("+1 800 555 0199"), "Streamly", "the domain's own word");
    assert_eq!(named("Something else"), "Streamly", "a name the mail does not say");
    assert_eq!(named("Antivirus"), "Antivirus");
}

#[test]
fn long_receipts_keep_the_lines_that_matter() {
    let filler = "We love having you around and here is a story.\n".repeat(200);
    let kept = gist(&format!("Hello\n{filler}\nTotal   ₱549.00\nNext payment: 3 January 2027\n{filler}"));
    assert!(kept.contains("Total ₱549.00") && kept.contains("3 January 2027") && kept.len() < 800, "{kept}");
    assert!(about_money(&mail("Your statement", "You owe PHP 1,200.50")) && about_money(&mail("Your trial is ending", "Soon")) && !about_money(&mail("Payment of respects", "He was kind.")));
    assert_eq!([domain("a@mail.netflix.com"), domain("a@x.shop.co.uk"), domain("a@x.test"), domain("")], ["netflix.com", "shop.co.uk", "x.test", ""]);
}

#[test]
fn a_dearer_charge_is_seen_in_any_order_and_a_cheaper_one_is_not() {
    let now = noon("2026-12-20");
    for order in [["2026-10-05", "2026-11-05", "2026-12-05"], ["2026-12-05", "2026-10-05", "2026-11-05"]] {
        let store = Store::in_memory().unwrap();
        for day in order {
            add(&store, vec![charge("Streamly", if day == "2026-12-05" { 1499 } else { 1299 }, day)]).unwrap();
        }
        let v = only(&store).view(now);
        assert_eq!((&v.amount, v.every, v.last_paid.as_deref()), (&usd(1499), Some(Every::Month), Some("2026-12-05")));
        let [dearer] = v.events.as_slice() else { panic!("a monthly renewal is no news: {:?}", v.events) };
        let renews = v.next.as_ref().unwrap();
        assert_eq!((dearer.what, &dearer.before, &dearer.amount), (Happens::Dearer, &usd(1299), &usd(1499)));
        assert_eq!((renews.what, renews.day.as_str(), renews.guessed), (Happens::Renews, "2027-01-05", true));
    }
    let store = Store::in_memory().unwrap();
    add(&store, vec![charge("Streamly", 1499, "2026-11-05"), charge("Streamly", 1299, "2026-12-05")]).unwrap();
    assert!(only(&store).view(now).events.iter().all(|e| e.what != Happens::Dearer));
}

#[test]
fn one_payment_alone_is_not_a_subscription_and_two_a_month_apart_are() {
    let (store, now) = (Store::in_memory().unwrap(), noon("2026-12-20"));
    let bare = |cents, day| a_fact("Shop", What::Charge, cents, None, None, noon(day));
    add(&store, vec![bare(2000, "2026-11-10")]).unwrap();
    assert!(!only(&store).counts());
    add(&store, vec![bare(2000, "2026-12-10")]).unwrap();
    assert!(only(&store).counts() && only(&store).view(now).subscription);
    let other = Store::in_memory().unwrap();
    add(&other, vec![bare(2000, "2026-11-10"), bare(9000, "2026-12-10")]).unwrap();
    assert!(!only(&other).counts(), "two very different sums are two purchases");
}

#[test]
fn a_bill_is_due_until_it_is_paid() {
    let (store, now) = (Store::in_memory().unwrap(), noon("2026-12-20"));
    add(&store, vec![a_fact("Power Co", What::Due, 8000, None, Some("2026-12-28"), noon("2026-12-10"))]).unwrap();
    let b = only(&store);
    let v = b.view(now);
    assert_eq!((v.subscription, v.events[0].what, v.events[0].day.as_str()), (false, Happens::Due, "2026-12-28"));
    assert!(settle(&store, &b.id, false, now).unwrap().view(now).events.is_empty(), "the owner paid it");
    // The next one counts again, and a receipt closes it.
    add(&store, vec![a_fact("Power Co", What::Due, 9500, None, Some("2027-01-28"), noon("2027-01-10"))]).unwrap();
    let later = noon("2027-01-20");
    assert_eq!(only(&store).view(later).events.len(), 1, "a bill that varies is not a dearer subscription");
    add(&store, vec![a_fact("Power Co", What::Charge, 9500, None, None, noon("2027-01-19"))]).unwrap();
    assert!(only(&store).view(later).events.is_empty());
}

#[test]
fn a_charge_after_the_end_is_pointed_out_and_old_mail_changes_nothing() {
    let store = Store::in_memory().unwrap();
    add(&store, vec![a_fact("Streamly", What::Cancelled, 0, None, None, noon("2026-11-20"))]).unwrap();
    add(&store, vec![charge("Streamly", 1299, "2026-11-05"), a_fact("Streamly", What::Renews, 1299, None, Some("2026-12-05"), noon("2026-11-04"))]).unwrap();
    let now = noon("2026-12-20");
    assert!(only(&store).ended.is_some() && only(&store).view(now).events.is_empty(), "read out of order, it stays cancelled");
    add(&store, vec![charge("Streamly", 1299, "2026-12-05")]).unwrap();
    assert_eq!(only(&store).view(now).events[0].what, Happens::ChargedAfterEnd);
    add(&store, vec![a_fact("Streamly", What::Renews, 1299, None, Some("2027-02-05"), noon("2026-12-19"))]).unwrap();
    assert!(only(&store).ended.is_none(), "taken up again");
}

#[test]
fn a_month_adds_each_currency_and_leaves_out_what_is_not_confirmed() {
    let (store, now) = (Store::in_memory().unwrap(), noon("2026-12-20"));
    add(&store, vec![charge("Streamly", 1200, "2026-11-10"), charge("Streamly", 1200, "2026-12-10")]).unwrap();
    add(&store, vec![a_fact("Yearly", What::Charge, 12000, Some(Every::Year), None, noon("2026-06-01")), charge("Stopped", 700, "2026-07-01"), charge("Stopped", 700, "2026-08-01")]).unwrap();
    assert_eq!(a_month(&list(&store), now), [usd(1200).unwrap()], "Yearly was seen once, Stopped no longer comes");
    let yearly = list(&store).into_iter().find(|b| b.name == "Yearly").unwrap();
    change(&store, &yearly.id, |b| b.mine = true).unwrap();
    assert_eq!(a_month(&list(&store), now), [usd(2200).unwrap()]);
}

#[test]
fn rows_this_version_cannot_read_are_left_and_a_source_can_be_forgotten() {
    let store = Store::in_memory().unwrap();
    store.kv_set(ITEMS, "[{\"from\": \"a newer Heron\"}]").unwrap();
    assert!(add(&store, vec![charge("Streamly", 1, "2026-12-05")]).is_err());
    assert_eq!(store.kv_get(ITEMS).unwrap(), "[{\"from\": \"a newer Heron\"}]");
    let store = Store::in_memory().unwrap();
    add(&store, vec![charge("Streamly", 100, "2026-12-05")]).unwrap();
    forget_origin(&store, "other").unwrap();
    assert_eq!(list(&store).len(), 1);
    forget_origin(&store, "gmail:x").unwrap();
    assert!(list(&store).is_empty());
}

#[test]
fn a_name_that_is_not_the_senders_own_stays_a_question_and_says_where_it_is_from() {
    let store = Store::in_memory().unwrap();
    let from = |address: &str, name: &str, day: &str| Found { address: address.into(), ..charge(name, 49900, day) };
    add(&store, vec![from("pay@shop-x.test", "PayPal", "2026-11-05"), from("pay@shop-x.test", "PayPal", "2026-12-05")]).unwrap();
    assert!(only(&store).is_new());
    add(&store, vec![from("a@mail.streamly.test", "Streamly Premium", "2026-11-05"), from("a@mail.streamly.test", "Streamly Premium", "2026-12-05")]).unwrap();
    assert!(!list(&store).iter().find(|b| b.name.starts_with("Streamly")).unwrap().is_new());
    // At a mail service anyone can join, another address is another sender.
    let store = Store::in_memory().unwrap();
    add(&store, vec![from("coach@gmail.com", "Yoga", "2026-11-05"), from("other@gmail.com", "Yoga", "2026-12-05")]).unwrap();
    assert_eq!(list(&store).len(), 2);
}

#[test]
fn an_unchecked_mail_cannot_end_a_subscription() {
    let (store, now) = (Store::in_memory().unwrap(), noon("2026-12-20"));
    let mut ends = a_fact("Streamly", What::Cancelled, 0, None, None, noon("2026-12-15"));
    ends.fact.checked = false;
    add(&store, vec![charge("Streamly", 1299, "2026-11-05"), charge("Streamly", 1299, "2026-12-05"), ends]).unwrap();
    let b = only(&store);
    assert!(b.ended.is_none() && b.view(now).next.is_some());
    assert_eq!(b.view(now).events.iter().map(|e| e.what).collect::<Vec<_>>(), [Happens::SaysCancelled]);
    assert!(settle(&store, &b.id, true, now).unwrap().view(now).events.is_empty(), "the owner said it is active");
}

#[test]
fn html_becomes_its_words_whatever_it_is_built_of() {
    let html = "<html><head><title>x</title><style>p{color:red}</style></head><body><p>Hi &amp; hello</p><!-- <p>no</p> --><table><tr><td>Total</td><td>&euro;9,99 &#8369;5</td></tr></table>1 < 2<script>if (a<b) evil()</script><p>Bye</p></body></html>";
    let words: Vec<String> = flat_html(html).lines().map(|l| l.split_whitespace().collect::<Vec<_>>().join(" ")).filter(|l| !l.is_empty()).collect();
    assert_eq!(words, ["Hi & hello", "Total €9,99 ₱5", "1 < 2", "Bye"]);
    for tag in ["<ul><li>", "<blockquote>", "<div>", "<table><tr><td>", "<script>", "<", "</", "<!--"] {
        let started = std::time::Instant::now();
        assert!(gist(&flat_html(&(tag.repeat(100_000) + "<p>Total $5.00"))).len() <= 1600 * 4);
        assert!(started.elapsed().as_secs() < 10, "{tag}");
    }
}

const GMAIL: &str = "https://gmail.googleapis.com/gmail/v1/users/me/messages";

struct Rig {
    _dir: tempfile::TempDir,
    app: Arc<App>,
    llm: Arc<ScriptedLlm>,
    fake: Arc<FakeProvider>,
    account: AccountRef,
}

async fn rig(provider: Provider, replies: &[&str]) -> Rig {
    use base64::Engine as _;
    let dir = tempfile::tempdir().unwrap();
    let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    let llm = Arc::new(ScriptedLlm::new(replies.iter().map(|r| Message::assistant(*r)).collect()));
    let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), llm.clone()).await.unwrap();
    crate::risk_notice::accept_current(&app.store).unwrap();
    app.cfg().enroll_test_vault();
    let scope = if provider == Provider::Google { "https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/calendar.readonly" } else { "Mail.Read Calendars.Read" };
    let mut claims = crate::oauth::test_id_claims(provider, "cid", "user-1");
    claims["email"] = json!("me@example.com");
    let id = format!("e30.{}.s", base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(claims.to_string()));
    let token = json!({"scope": scope, "refresh_token": "refresh", "access_token": "access", "expires_in": 3600, "id_token": id});
    let account = crate::oauth::install(&app.cfg(), provider, "cid", &token, None).unwrap().account;
    let fake = FakeProvider::new();
    fake.token("refresh", 200, token);
    save_settings(&app.store, &Settings { on: true, days: 3 }).unwrap();
    Rig { _dir: dir, app: Arc::new(app), llm, fake, account }
}

impl Rig {
    fn received(&self, id: &str, subject: &str, text: &str, auth: &str, at: i64) {
        use base64::Engine as _;
        let data = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(text);
        self.fake.api("access", GMAIL, json!({"messages": [{"id": id}]}));
        self.fake.api("access", &format!("{GMAIL}/{id}"), json!({"id": id, "internalDate": (at * 1000).to_string(), "payload": {"mimeType": "text/plain", "body": {"data": data},
            "headers": [{"name": "From", "value": "Streamly <billing@streamly.test>"}, {"name": "Subject", "value": subject}, {"name": "Authentication-Results", "value": format!("mx.google.com; {auth}")}]}}));
    }
    async fn tick(&self) {
        run::look_soon(&self.app.store).unwrap();
        self.app.money_tick_with(&ProviderHttp::Fake(self.fake.clone())).await.unwrap();
    }
    fn asked(&self) -> usize {
        self.llm.requests.lock().unwrap().len()
    }
}

/// A mail and the reply about it: a trial that ends in two days.
fn trial() -> (String, String) {
    let day = day_of(now_ts() + 2 * DAY);
    let text = format!("Your free trial of Streamly ends on {}. Then it costs $12.99 a month.", day.format("%-d %B %Y"));
    let reply = json!([{"item": "M1", "kind": "trial", "name": "Streamly", "amount": "$12.99", "currency": "USD", "every": "month", "day": day.to_string(), "quote": "Then it costs $12.99 a month."}]);
    (text, reply.to_string())
}

#[tokio::test]
async fn a_trial_is_read_once_told_once_and_cancelled_only_as_a_draft() {
    let (text, reply) = trial();
    let r = rig(Provider::Google, &[&reply, "Please call +1 800 555 0199 to cancel.", "Hello,\nplease cancel my Streamly subscription."]).await;
    r.received("m1", "Your trial", &text, "dmarc=pass header.from=streamly.test", now_ts() - 3600);
    r.tick().await;
    let b = only(&r.app.store);
    assert_eq!((b.name.as_str(), b.is_new(), b.view(now_ts()).events[0].what), ("Streamly", true, Happens::TrialEnds), "{:?}", run::status(&r.app.store));
    let told = r.app.store.inbox(true, 10).unwrap();
    assert_eq!(told.len(), 1);
    {
        let asked = r.llm.requests.lock().unwrap();
        assert!(asked[0].tools.is_empty() && asked[0].messages[0].text().contains("<untrusted_content"));
    }
    r.tick().await;
    assert_eq!((r.asked(), r.app.store.inbox(true, 10).unwrap().len()), (1, 1), "read once, told once");
    assert!(r.app.draft_cancellation(&b.id).await.is_err(), "not before the owner knows the sender");
    change(&r.app.store, &b.id, |b| b.mine = true).unwrap();
    assert!(r.app.draft_cancellation(&b.id).await.is_err(), "a number to call never reaches a draft");
    assert_eq!(get(&r.app.store, &b.id).unwrap().draft, "");
    assert_eq!(r.app.draft_cancellation(&b.id).await.unwrap().draft, "Hello,\nplease cancel my Streamly subscription.");
    assert!(r.llm.requests.lock().unwrap().iter().all(|q| q.tools.is_empty()));
    crate::oauth::disconnect(&r.app, &r.account).unwrap();
    assert!(list(&r.app.store).is_empty());
}

#[tokio::test]
async fn nothing_is_read_while_it_is_off_and_forged_mail_never_reaches_the_model() {
    let (text, reply) = trial();
    let r = rig(Provider::Google, &[&reply]).await;
    save_settings(&r.app.store, &Settings::default()).unwrap();
    r.received("m1", "Your trial", &text, "dmarc=fail header.from=streamly.test", now_ts() - 3600);
    r.tick().await;
    assert_eq!((r.fake.token_request_count(), r.asked()), (0, 0));
    save_settings(&r.app.store, &Settings { on: true, days: 3 }).unwrap();
    r.tick().await;
    r.tick().await;
    assert_eq!((r.asked(), list(&r.app.store).len()), (0, 0));
}

#[tokio::test]
async fn a_model_that_gives_no_list_is_asked_three_times_and_then_left() {
    let (text, _) = trial();
    let r = rig(Provider::Google, &["no", "no", "no", "no"]).await;
    r.received("m1", "Your trial", &text, "dmarc=pass header.from=streamly.test", now_ts() - 3600);
    for _ in 0..5 {
        r.tick().await;
    }
    assert_eq!(r.asked(), 3);
}

#[tokio::test]
async fn a_mail_that_stopped_heron_twice_is_left() {
    let (text, reply) = trial();
    let r = rig(Provider::Google, &[&reply]).await;
    r.received("m1", "Your trial", &text, "dmarc=pass header.from=streamly.test", now_ts() - 3600);
    let left = format!("{} m1", r.account.mail_source());
    // As a pass that never came back leaves it, twice.
    r.app.store.kv_set("money:reading", &left).unwrap();
    r.app.store.kv_set("money:left", &left).unwrap();
    r.tick().await;
    assert_eq!((r.asked(), list(&r.app.store).len()), (0, 0));
    assert!(r.app.store.kv_get("money:reading").is_none());
}

#[tokio::test]
async fn microsoft_mail_is_searched_and_read_in_full() {
    let (text, reply) = trial();
    let r = rig(Provider::Microsoft, &[&reply]).await;
    let graph = "https://graph.microsoft.com/v1.0/me";
    let at = chrono::DateTime::from_timestamp(now_ts() - 3600, 0).unwrap().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
    let one = |id: &str, auth: &str| json!({"id": id, "subject": "Your trial", "from": {"emailAddress": {"name": "Streamly", "address": "billing@streamly.test"}}, "body": {"contentType": "html", "content": format!("<p>{text}</p>")}, "internetMessageHeaders": [{"name": "Authentication-Results", "value": auth}]});
    r.fake.api("access", &format!("{graph}/mailFolders/inbox/messages"), json!({"value": [{"id": "A/1=", "receivedDateTime": at}, {"id": "B", "receivedDateTime": at}]}));
    r.fake.api("access", &format!("{graph}/messages/A%2F1%3D"), one("A/1=", "spf=pass smtp.mailfrom=streamly.test; dmarc=pass action=none"));
    r.fake.api("access", &format!("{graph}/messages/B"), one("B", "spf=fail; dmarc=fail action=quarantine"));
    r.tick().await;
    assert_eq!(only(&r.app.store).name, "Streamly", "{:?}", run::status(&r.app.store));
    let asked = r.llm.requests.lock().unwrap()[0].messages[0].text().to_string();
    assert!(asked.contains("Item M1") && !asked.contains("Item M2"), "the forged one is left out");
}
