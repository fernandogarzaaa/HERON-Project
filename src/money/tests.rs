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
        fact: Fact { what, amount: usd(cents).filter(|m| m.cents > 0), before: None, every, day: day.map(Into::into), at, quote: format!("Your {name} plan costs this"), subject: "Your receipt".into(), origin: "gmail:x".into(), reference: format!("{slug}{what:?}{at}"), checked: true, address: String::new() },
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
fn a_bill_the_owner_marked_as_theirs_is_not_pushed_out_by_newer_ones() {
    let store = Store::in_memory().unwrap();
    add(&store, vec![charge("Streamly", 999, "2026-01-01")]).unwrap();
    edit(&store, |items| items[0].mine = true).unwrap();
    add(&store, (0..KEEP).map(|n| charge(&format!("Sender{n}"), 100, "2026-12-01")).collect()).unwrap();
    let all = list(&store);
    assert_eq!(all.len(), KEEP);
    assert!(all.iter().any(|b| b.name == "Streamly"));
}

#[test]
fn a_philippine_bill_is_found_by_its_subject_and_its_peso_amount() {
    for (subject, word) in [("Your BDO eSOA is here", "esoa"), ("Meralco eBill", "ebill"), ("SOA for May", "soa"), ("BPI eStatement", "estatement")] {
        assert!(subject.to_lowercase().split(' ').any(|w| w == word) && super::read::SUBJECT_WORDS.contains(&word), "{subject}");
    }
    for written in ["P1,234.50", "P 1,234.50", "Php1,234.50", "PHP 1,234.50", "₱1,234.50"] {
        let m = mail("Streamly eBill", &format!("Total amount due: {written}. Please pay by June 5, 2026."));
        let m = Mail { at: noon("2026-05-20"), ..m };
        assert!(about_money(&m), "{written}");
        let reply = json!([{"item": "M1", "kind": "due", "name": "Streamly", "amount": written, "currency": "PHP", "day": "2026-06-05", "quote": "Please pay by June 5, 2026."}]).to_string();
        let found = facts(&reply, &[m]).unwrap();
        assert_eq!(found[0].fact.amount, Some(Money { cents: 123_450, currency: "PHP".into() }), "{written}");
    }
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
fn an_amount_counts_only_with_the_currency_beside_it() {
    let read = |text: &str, amount: &str, currency: &str| {
        let reply = json!([{"item": "M1", "kind": "charge", "name": "Streamly", "amount": amount, "currency": currency, "quote": "Thanks for your payment"}]).to_string();
        facts(&reply, &[mail("Your receipt", &format!("Thanks for your payment. {text}"))]).unwrap().first().and_then(|f| f.fact.amount.clone()).map(|m| m.text())
    };
    let receipt = "Order 4821. Total $12.99. Your plan renews on 1 January 2027.";
    assert_eq!(read(receipt, "$2027", "USD"), None, "a year is not a price");
    assert_eq!(read(receipt, "$4821", "USD"), None, "an order number is not a price");
    for (text, amount, currency, want) in [
        (receipt, "$12.99", "USD", Some("USD 12.99")),
        ("Total: USD 1,299.00", "1,299.00", "USD", Some("USD 1299")),
        ("Total 12,99 € incl. VAT", "12,99", "EUR", Some("EUR 12.99")),
        ("You paid 1 299 kr today", "1 299", "SEK", Some("SEK 1299")),
        ("Total PHP549.00", "549.00", "PHP", Some("PHP 549")),
        ("Total ₱549.00", "₱549.00", "PHP", Some("PHP 549")),
        ("Total R$ 39,90", "R$ 39,90", "BRL", Some("BRL 39.90")),
        ("Total 30 euros", "30", "EUR", Some("EUR 30")),
        ("Was €9.99 $5.00 now", "9.99", "USD", None),
        ("Total $12.99 CAD", "$12.99", "CAD", Some("CAD 12.99")),
        ("Total $12.99 CAD", "$12.99", "USD", None),
        ("Pay 12.99 in total. We take USD.", "12.99", "USD", None),
        ("2 kraken tickets", "2", "SEK", None),
    ] {
        assert_eq!(read(text, amount, currency).as_deref(), want, "{text} as {currency}");
    }
}

#[test]
fn a_day_counts_only_as_a_whole_date() {
    // The mail came on 1 December 2026.
    let read = |text: &str, day: &str| {
        let reply = json!([{"item": "M1", "kind": "renews", "name": "Streamly", "day": day, "quote": "Your plan renews"}]).to_string();
        facts(&reply, &[mail("Renewal", &format!("Your plan renews {text}"))]).unwrap().len() == 1
    };
    let receipt = "on 1 January 2027. Total $12.99, order 14.";
    assert!(read(receipt, "2027-01-01"));
    for wrong in ["2027-02-01", "2026-12-14", "2026-12-12", "2026-12-01"] {
        assert!(!read(receipt, wrong), "{wrong}");
    }
    for (text, day) in [
        ("January 5, 2027", "2027-01-05"),
        ("on Jan. 5th", "2027-01-05"),
        ("on the 5th of January", "2027-01-05"),
        ("2027-01-05", "2027-01-05"),
        ("05/01/2027", "2027-01-05"),
        ("1/5/27", "2027-01-05"),
        ("5.1.2027", "2027-01-05"),
        ("el 5 de enero de 2027", "2027-01-05"),
        ("le 5 février 2027", "2027-02-05"),
        ("am 5. März 2027", "2027-03-05"),
        ("2027年1月5日", "2027-01-05"),
        ("5 января 2027", "2027-01-05"),
        ("in 14 days", "2026-12-15"),
        ("tomorrow", "2026-12-02"),
    ] {
        assert!(read(text, day), "{text}");
    }
    for (text, day) in [("5 January 2028", "2027-01-05"), ("in 5 months", "2027-01-05"), ("5 marketing tips", "2027-03-05"), ("January 15", "2027-01-05"), ("version 1.5.2", "2027-01-05"), ("15 days", "2026-12-15")] {
        assert!(!read(text, day), "{text}");
    }
}

#[test]
fn a_disconnected_accounts_cancellation_goes_with_it() {
    let from = |origin: &str, mut f: Found| {
        f.fact.origin = origin.into();
        f
    };
    let now = noon("2026-12-20");
    let renews = || from("gmail:a", a_fact("Streamly", What::Renews, 12000, Some(Every::Year), Some("2027-01-05"), noon("2026-11-04")));
    let ends = || from("gmail:b", a_fact("Streamly", What::Cancelled, 0, None, None, noon("2026-12-10")));
    for both in [vec![renews(), ends()], vec![ends(), renews()]] {
        let store = Store::in_memory().unwrap();
        add(&store, both).unwrap();
        assert!(only(&store).ended.is_some());
        forget_origin(&store, "gmail:b").unwrap();
        let b = only(&store);
        assert_eq!((b.ended, b.view(now).events.first().map(|e| e.what)), (None, Some(Happens::Renews)));
    }
    // Its own cancellation, and what the owner said, stay.
    let store = Store::in_memory().unwrap();
    add(&store, vec![renews(), from("gmail:a", a_fact("Streamly", What::Cancelled, 0, None, None, noon("2026-12-12"))), ends()]).unwrap();
    forget_origin(&store, "gmail:b").unwrap();
    assert_eq!(only(&store).ended, Some(noon("2026-12-12")));
    let store = Store::in_memory().unwrap();
    add(&store, vec![renews()]).unwrap();
    let id = only(&store).id;
    let at = Some(noon("2026-12-15"));
    change(&store, &id, |b| (b.ended, b.ended_by_owner) = (at, at)).unwrap();
    add(&store, vec![ends()]).unwrap();
    forget_origin(&store, "gmail:b").unwrap();
    assert_eq!(only(&store).ended, Some(noon("2026-12-15")), "the owner said it ended");
    // The address to write to is one the account that is left has seen.
    let store = Store::in_memory().unwrap();
    add(&store, vec![renews(), Found { address: "other@streamly.test".into(), ..ends() }]).unwrap();
    forget_origin(&store, "gmail:b").unwrap();
    assert_eq!(only(&store).address, "billing@streamly.test");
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

/// Stands in for a model service: it gives what the script says, and an error for "outage".
struct Unsteady(Arc<ScriptedLlm>);

#[async_trait::async_trait]
impl crate::llm::Llm for Unsteady {
    async fn chat(&self, req: crate::llm::ChatRequest, on_delta: crate::llm::DeltaFn<'_>) -> Result<crate::llm::ChatResponse> {
        let reply = self.0.chat(req, on_delta).await?;
        if reply.message.text() == "outage" {
            bail!("the service is down");
        }
        Ok(reply)
    }
    fn audit_identity(&self) -> (String, String) {
        self.0.audit_identity()
    }
}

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
    let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), Arc::new(Unsteady(llm.clone()))).await.unwrap();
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
    save_settings(&app.store, &Settings { on: true, ..Settings::default() }).unwrap();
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
    save_settings(&r.app.store, &Settings { on: true, ..Settings::default() }).unwrap();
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
async fn a_trial_that_came_during_an_outage_is_read_after_it() {
    let (text, reply) = trial();
    let r = rig(Provider::Google, &["outage", "outage", "outage", "outage", &reply]).await;
    // Two passes fail on another mail before the trial comes.
    r.received("m0", "Your receipt", "Total $5.00", "dmarc=pass header.from=streamly.test", now_ts() - 7200);
    r.tick().await;
    r.tick().await;
    r.received("m1", "Your trial", &text, "dmarc=pass header.from=streamly.test", now_ts() - 3600);
    for _ in 0..3 {
        r.tick().await;
        r.app.store.kv_set("money:failures", "").unwrap();
    }
    assert_eq!(only(&r.app.store).name, "Streamly", "{:?}", run::status(&r.app.store));
}

#[tokio::test]
async fn a_bill_reminder_the_inbox_did_not_take_goes_out_once_at_the_next_look() {
    let r = rig(Provider::Google, &[]).await;
    let day = day_of(now_ts() + DAY).to_string();
    let due = |name: &str| a_fact(name, What::Due, 8000, None, Some(&day), now_ts() - DAY);
    add(&r.app.store, vec![due("Power Co"), due("Water Co")]).unwrap();
    r.app.store.execute_batch_for_test("CREATE TRIGGER no_inbox BEFORE INSERT ON inbox BEGIN SELECT RAISE(ABORT, 'disk busy'); END;");
    assert!(r.app.money_tick_with(&ProviderHttp::Fake(r.fake.clone())).await.is_err());
    r.app.store.execute_batch_for_test("DROP TRIGGER no_inbox");
    r.tick().await;
    r.tick().await;
    let told = r.app.store.inbox(true, 10).unwrap();
    assert_eq!(told.len(), 1);
    assert!(told[0].body.contains("Power Co") && told[0].body.contains("Water Co"));
}

/// 150 mails that match on the first page and one more after it, the oldest, about a trial.
#[tokio::test]
async fn bills_beyond_the_first_page_of_results_are_read() {
    let (text, _) = trial();
    let r = rig(Provider::Google, &[]).await;
    let page = |ids: Vec<String>, next: Option<&str>| (200, json!({"messages": ids.iter().map(|id| json!({"id": id})).collect::<Vec<_>>(), "nextPageToken": next}));
    let old: Vec<String> = (0..100).map(|n| format!("r{n}")).collect();
    let read: Vec<String> = old.iter().map(|id| format!("{} {id}", r.account.mail_source())).collect();
    r.app.store.kv_set("money:read", &read.join("\n")).unwrap();
    r.received("last", "Your trial", &text, "dmarc=pass header.from=streamly.test", now_ts() - 300 * DAY);
    r.fake.pages("access", GMAIL, vec![page(old, Some("two")), page(vec!["last".into()], None)]);
    r.tick().await;
    assert!(r.app.store.kv_get("money:read").unwrap().contains("last") || r.asked() == 1, "{:?}", run::status(&r.app.store));
    assert_eq!(r.asked(), 1);
}

#[tokio::test]
async fn a_microsoft_mailbox_is_searched_past_its_first_page() {
    let (text, reply) = trial();
    let r = rig(Provider::Microsoft, &[&reply]).await;
    let graph = "https://graph.microsoft.com/v1.0/me";
    let at = chrono::DateTime::from_timestamp(now_ts() - 3600, 0).unwrap().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
    let (inbox, two) = (format!("{graph}/mailFolders/inbox/messages"), format!("{graph}/mailFolders/inbox/messages?$skiptoken=two"));
    r.fake.api("access", &inbox, json!({"value": [], "@odata.nextLink": two}));
    r.fake.api("access", &two, json!({"value": [{"id": "B", "receivedDateTime": at}]}));
    r.fake.api("access", &format!("{graph}/messages/B"), json!({"id": "B", "subject": "Your trial", "from": {"emailAddress": {"name": "Streamly", "address": "billing@streamly.test"}}, "body": {"contentType": "text", "content": text}}));
    r.tick().await;
    assert_eq!(only(&r.app.store).name, "Streamly", "{:?}", run::status(&r.app.store));
    // A next page that is not this mailbox's is not followed.
    let r = rig(Provider::Microsoft, &[]).await;
    r.fake.api("access", &inbox, json!({"value": [], "@odata.nextLink": "https://evil.test/messages"}));
    r.tick().await;
    assert!(r.fake.requests_for("https://evil.test/messages").is_empty());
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

// ---- statements in the mail. Every one is made up. ----

const LOCKED_WALLET: &[u8] = include_bytes!("../../tests/fixtures/documents/wallet_statement_locked.pdf");
const BANK_CSV: &str = "Date,Description,Debit,Credit,Balance\n2026-05-02,Salary,,20000.00,20100.00\n2026-05-03,Groceries,1500.00,,18600.00\n";

impl Rig {
    fn mailed(&self, id: &str, from: &str, auth: &str, files: &[(&str, &[u8])]) {
        use base64::Engine as _;
        let b64 = |b: &[u8]| base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(b);
        let mut parts = vec![json!({"mimeType": "text/plain", "filename": "", "body": {"data": b64(b"Your statement is here.")}})];
        for (n, (name, bytes)) in files.iter().enumerate() {
            parts.push(json!({"mimeType": "application/octet-stream", "filename": name, "body": {"attachmentId": format!("a{n}"), "size": bytes.len()}}));
            self.fake.api("access", &format!("{GMAIL}/{id}/attachments/a{n}"), json!({"data": b64(bytes)}));
        }
        self.fake.api("access", &format!("{GMAIL}/{id}"), json!({"id": id, "internalDate": ((now_ts() - 3600) * 1000).to_string(), "payload": {"mimeType": "multipart/mixed", "parts": parts,
            "headers": [{"name": "From", "value": from}, {"name": "Authentication-Results", "value": format!("mx.google.com; {auth}")}]}}));
    }
    fn inbox_of(&self, ids: &[&str]) {
        self.fake.api("access", GMAIL, json!({"messages": ids.iter().map(|id| json!({"id": id})).collect::<Vec<_>>()}));
    }
    async fn look(&self) -> statement::mail::Shown {
        statement::mail::look_soon(&self.app.store).unwrap();
        self.app.money_tick_with(&ProviderHttp::Fake(self.fake.clone())).await.unwrap();
        statement::mail::shown(&self.app)
    }
    async fn open(&self, bank: &str, password: &str) -> Result<statement::mail::Opened> {
        self.app.open_statements_with(&ProviderHttp::Fake(self.fake.clone()), bank, password).await
    }
    fn accounts(&self) -> Vec<(String, usize)> {
        statement::list(&self.app.store, &self.app.cfg().home).unwrap().iter().map(|a| (a.name.clone(), a.rows.len())).collect()
    }
    fn switch(&self, on: bool) {
        save_settings(&self.app.store, &Settings { on: false, statements_mail: on, ..Settings::default() }).unwrap();
        statement::mail::switched(&self.app.store).unwrap();
    }
}

#[tokio::test]
async fn statements_in_the_mail_are_added_and_a_locked_one_waits_for_its_password() {
    let r = rig(Provider::Google, &[]).await;
    r.inbox_of(&["w", "b"]);
    r.mailed("w", "GCash <noreply@mail.gcash.com>", "dmarc=pass header.from=mail.gcash.com", &[("logo.png", b"x"), ("history.pdf", LOCKED_WALLET)]);
    r.mailed("b", "BDO <soa@bdo.com.ph>", "dmarc=pass header.from=bdo.com.ph", &[("May.csv", BANK_CSV.as_bytes())]);
    r.switch(false);
    r.look().await;
    assert!(r.accounts().is_empty() && r.fake.requests_for(GMAIL).is_empty(), "nothing is looked at while it is off");
    r.switch(true);
    let shown = r.look().await;
    assert_eq!(r.accounts(), [("BDO".to_string(), 2)], "{shown:?}");
    assert_eq!(shown.waiting.iter().map(|w| (w.bank.as_str(), w.files)).collect::<Vec<_>>(), [("GCash", 1)]);
    let query = r.fake.requests_for(GMAIL)[0]["q"].clone();
    assert!(query.contains("has:attachment") && query.contains("from:gcash.com") && query.contains("-in:sent"), "{query}");
    assert_eq!(r.open("GCash", "wrong1234").await.unwrap_err().to_string(), "That password opens none of these files.");
    assert_eq!(r.open("BDO", "delacruz0002").await.unwrap_err().to_string(), "Nothing is waiting for this password.");
    let opened = r.open("GCash", "delacruz0002").await.unwrap();
    assert_eq!((opened.files, opened.payments, opened.wrong, opened.left), (1, 28, 0, 0));
    assert_eq!(r.accounts(), [("BDO".to_string(), 2), ("GCash".to_string(), 28)]);
    // Looked at once. Switched on again, everything is found again, and no payment counts twice.
    let asked = r.fake.requests_for(&format!("{GMAIL}/b")).len();
    assert!(r.look().await.waiting.is_empty());
    assert_eq!(r.fake.requests_for(&format!("{GMAIL}/b")).len(), asked);
    r.switch(true);
    assert_eq!(r.look().await.waiting.len(), 1);
    assert_eq!(r.accounts(), [("BDO".to_string(), 2), ("GCash".to_string(), 28)]);
    r.switch(false);
    assert!(statement::mail::shown(&r.app).waiting.is_empty(), "turned off, nothing waits");
    assert_eq!(r.asked(), 0, "no model takes part");
    let kept = r.app.store.kv_with_prefix("").unwrap();
    assert!(!kept.iter().any(|(_, v)| v.contains("delacruz") || v.contains("Groceries")), "neither the password nor a payment can be read");
}

#[tokio::test]
async fn a_file_from_someone_else_is_never_opened() {
    let r = rig(Provider::Google, &[]).await;
    r.switch(true);
    r.inbox_of(&["forged", "unsure", "alike", "named"]);
    let file: &[(&str, &[u8])] = &[("May.csv", BANK_CSV.as_bytes())];
    r.mailed("forged", "BDO <soa@bdo.com.ph>", "dmarc=fail header.from=bdo.com.ph", file);
    r.mailed("unsure", "BDO <soa@bdo.com.ph>", "spf=none", file);
    r.mailed("alike", "BDO <soa@notbdo.com.ph>", "dmarc=pass header.from=notbdo.com.ph", file);
    r.mailed("named", "\"soa@bdo.com.ph\" <x@evil.test>", "dmarc=pass header.from=evil.test", file);
    let shown = r.look().await;
    assert!(r.accounts().is_empty() && shown.waiting.is_empty());
    assert_eq!(shown.left.len(), 1, "only the one that could not be checked is mentioned: {shown:?}");
    for id in ["forged", "unsure", "alike", "named"] {
        assert!(r.fake.requests_for(&format!("{GMAIL}/{id}/attachments/a0")).is_empty(), "{id} is not even fetched");
    }
    statement::mail::dismiss(&r.app.store, &shown.left[0].id).unwrap();
    assert!(statement::mail::shown(&r.app).left.is_empty());
}

#[tokio::test]
async fn a_file_that_is_no_statement_is_named_and_one_odd_mail_holds_up_no_other() {
    let r = rig(Provider::Google, &[]).await;
    r.switch(true);
    r.inbox_of(&["odd", "promo", "b"]);
    r.fake.api_status("access", &format!("{GMAIL}/odd"), 500, json!({}));
    r.mailed("promo", "BPI <news@bpi.com.ph>", "dmarc=pass header.from=bpi.com.ph", &[("rates.csv", b"Hello,world\n1,2\n")]);
    r.mailed("b", "BDO <soa@bdo.com.ph>", "dmarc=pass header.from=bdo.com.ph", &[("May.csv", BANK_CSV.as_bytes())]);
    let shown = r.look().await;
    assert_eq!(r.accounts(), [("BDO".to_string(), 2)]);
    assert_eq!((shown.left.len(), shown.left[0].bank.as_str()), (1, "BPI"));
    assert!(shown.note.starts_with("Could not read mail"), "{}", shown.note);
    r.look().await;
    assert_eq!(r.fake.requests_for(&format!("{GMAIL}/odd")).len(), 2, "it is tried again");
}

#[tokio::test]
async fn a_microsoft_mailbox_gives_its_files_too() {
    use base64::Engine as _;
    let r = rig(Provider::Microsoft, &[]).await;
    r.switch(true);
    let graph = "https://graph.microsoft.com/v1.0/me";
    let at = chrono::DateTime::from_timestamp(now_ts() - 3600, 0).unwrap().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
    r.fake.api("access", &format!("{graph}/mailFolders/inbox/messages"), json!({"value": [{"id": "A/1=", "receivedDateTime": at}]}));
    let mail = format!("{graph}/messages/A%2F1%3D");
    r.fake.api("access", &mail, json!({"id": "A/1=", "receivedDateTime": at, "from": {"emailAddress": {"name": "BDO", "address": "soa@bdo.com.ph"}}, "internetMessageHeaders": [{"name": "Authentication-Results", "value": "spf=pass; dmarc=pass action=none header.from=bdo.com.ph"}]}));
    r.fake.api("access", &format!("{mail}/attachments"), json!({"value": [{"id": "F/1", "name": "May.csv", "size": 90}]}));
    r.fake.api("access", &format!("{mail}/attachments/F%2F1"), json!({"contentBytes": base64::engine::general_purpose::STANDARD.encode(BANK_CSV)}));
    let shown = r.look().await;
    assert_eq!(r.accounts(), [("BDO".to_string(), 2)], "{shown:?}");
}
