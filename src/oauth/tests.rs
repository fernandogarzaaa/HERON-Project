use super::*;
mod calendar_changes;
mod mail_resume;

use crate::config::VaultOp;
use crate::llm::ScriptedLlm;
use crate::store::Store;
use serde_json::json;

const G: Provider = Provider::Google;
const SUB_A: &str = "user-1";
const SUB_B: &str = "user-2";
const ID_A: &str = "68c0b45ff8d4a21e5bb2430d4507a770";

fn id_token(claims: Value) -> String {
    format!("e30.{}.signature", URL_SAFE_NO_PAD.encode(claims.to_string()))
}

/// An app whose home uses the test vault.
struct TestApp {
    _dir: tempfile::TempDir,
    app: Arc<App>,
}

async fn test_app() -> TestApp {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap();
    TestApp { _dir: dir, app: Arc::new(app) }
}

fn token_for(client: &str, refresh: &str, sub: &str, email: Option<&str>) -> Value {
    let mut claims = test_id_claims(G, client, sub);
    if let Some(email) = email {
        claims["email"] = json!(email);
    }
    json!({"access_token": format!("access-{refresh}"), "scope": G.scopes(), "refresh_token": refresh, "id_token": id_token(claims)})
}

fn sign_in(app: &App, sub: &str, refresh: &str, email: Option<&str>, requested: Option<&str>) -> Result<SignInResult, SignInError> {
    install(&app.cfg(), G, "cid", &token_for("cid", refresh, sub, email), requested)
}

fn acct(sub: &str) -> AccountRef {
    AccountRef::new(G, account_id(G, sub))
}

fn record(app: &App, account: &AccountRef) -> Option<AccountRecord> {
    read_record(&app.cfg(), account).unwrap()
}

fn entries(app: &App) -> Vec<(String, String)> {
    crate::config::test_vault::entries(&app.cfg().home)
}

/// The names whose entries differ between two snapshots of the vault.
fn changed(before: &[(String, String)], after: &[(String, String)]) -> Vec<String> {
    let get = |v: &[(String, String)], n: &str| v.iter().find(|(k, _)| k == n).map(|(_, x)| x.clone());
    let mut names: Vec<String> = before.iter().chain(after).map(|(k, _)| k.clone()).collect();
    names.sort();
    names.dedup();
    names.into_iter().filter(|n| get(before, n) != get(after, n)).collect()
}

/// Two items and two memories in the account's sources.
fn seed(app: &App, account: &AccountRef, tag: &str) {
    app.store.upsert_knowledge(&account.mail_source(), "m1", &format!("{tag} invoice"), "Please pay", 1).unwrap();
    app.store.upsert_knowledge(&account.calendar_source(), "e1", &format!("{tag} review"), "When: soon", 2).unwrap();
    app.store.insert_memory("fact", &format!("{tag} invoices are due Friday"), &account.mail_source(), 0.5, &account.mail_source(), None, false, "hash-v1").unwrap();
    app.store.insert_memory("fact", &format!("{tag} reviews are on Mondays"), &account.calendar_source(), 0.5, &account.calendar_source(), None, false, "hash-v1").unwrap();
}

fn titles(app: &App, source: &str) -> Vec<String> {
    let mut v: Vec<String> = app.store.knowledge_of(source, false, 50).unwrap().into_iter().map(|k| k.title).collect();
    v.sort();
    v
}

/// Script one account's token refresh and its mail and calendar reads.
fn script(fake: &FakeProvider, refresh: &str, access: &str, next_refresh: Option<&str>, subject: &str) {
    fake.token(refresh, 200, json!({"access_token": access, "refresh_token": next_refresh}));
    fake.api(access, mail_sync::GMAIL_PROFILE, json!({"historyId":"100"}));
    fake.api(access, mail_sync::GMAIL_HISTORY, json!({"historyId":"100"}));
    let id = format!("m{subject}");
    fake.api(access, GMAIL_MESSAGES, json!({"messages": [{"id": id}]}));
    fake.api(access, &format!("{GMAIL_MESSAGES}/{id}"), json!({"payload": {"headers": [{"name": "Subject", "value": subject}]}, "snippet": "hello", "internalDate": "1000000"}));
    fake.api(access, GOOGLE_EVENTS, json!({"items": [{"id": "e1", "summary": subject, "start": {"dateTime": "2030-01-01T10:00:00Z"}}]}));
}

// ---------- unchanged from the single-account version ----------

#[test]
fn the_bundled_google_secret_goes_only_to_google_with_the_bundled_client_id() {
    let fields = [("client_id", "bundled.apps.example"), ("code", "c"), ("grant_type", "authorization_code")];
    let with = |p, bundled: Option<&str>, secret| token_fields(p, &fields, bundled, secret);
    fn has_secret<'a>(v: &[(&'a str, &'a str)]) -> Option<&'a str> {
        v.iter().find(|(k, _)| *k == "client_secret").map(|(_, s)| *s)
    }
    assert_eq!(has_secret(&with(Provider::Google, Some("bundled.apps.example"), Some("not-confidential"))), Some("not-confidential"));
    assert_eq!(has_secret(&with(Provider::Google, Some("bundled.apps.example"), None)), None, "no secret in the build, none sent");
    assert_eq!(has_secret(&with(Provider::Google, Some("someone-else.apps.example"), Some("not-confidential"))), None, "a user's own client ID never gets the bundled secret");
    assert_eq!(has_secret(&with(Provider::Google, None, Some("not-confidential"))), None);
    assert_eq!(has_secret(&with(Provider::Microsoft, Some("bundled.apps.example"), Some("not-confidential"))), None, "Microsoft public clients send no secret");
    assert_eq!(with(Provider::Google, Some("bundled.apps.example"), Some("s")).len(), fields.len() + 1, "the other fields are kept");
}

/// Entra "Mobile and desktop" registration: authorization code + PKCE (S256), a localhost redirect whose port
/// Entra ignores, no client secret anywhere (consent URL and token request).
#[test]
fn microsoft_signs_in_as_a_public_client_with_pkce_and_no_secret() {
    let (_, pending, url) = begin(Provider::Microsoft, "entra-app-id", "http://localhost:51234/oauth/callback/microsoft", None).unwrap();
    assert_eq!(url.host_str(), Some("login.microsoftonline.com"));
    assert!(url.path().starts_with("/common/"), "multi-tenant plus personal accounts");
    let q: HashMap<_, _> = url.query_pairs().into_owned().collect();
    assert_eq!(q["code_challenge_method"], "S256");
    assert_eq!(q["code_challenge"], challenge(&pending.verifier));
    assert_eq!(q["redirect_uri"], "http://localhost:51234/oauth/callback/microsoft");
    assert!(!q.contains_key("client_secret"));
    for scope in ["offline_access", "Mail.Read", "Calendars.Read"] { assert!(q["scope"].contains(scope), "{scope}"); }
    // The token request proves the same verifier and carries no secret, even if a Google secret is bundled.
    let fields = [("client_id", "entra-app-id"), ("code", "c"), ("code_verifier", pending.verifier.as_str()),
                  ("redirect_uri", pending.redirect_uri.as_str()), ("grant_type", "authorization_code")];
    let sent = token_fields(Provider::Microsoft, &fields, Some("entra-app-id"), Some("google-secret"));
    assert_eq!(sent.len(), fields.len());
    assert!(sent.iter().all(|(k, _)| *k != "client_secret"));
}

#[test]
fn the_account_label_is_the_email_claim_or_the_microsoft_username() {
    let token = |claims: Value| json!({"id_token": id_token(claims)});
    assert_eq!(account_label(&token(json!({"sub": "1", "email": "sam@example.com"}))), Some("sam@example.com".into()));
    assert_eq!(account_label(&token(json!({"sub": "1", "preferred_username": "sam@contoso.example"}))), Some("sam@contoso.example".into()));
    assert_eq!(account_label(&token(json!({"sub": "1"}))), None);
    assert_eq!(account_label(&token(json!({"email": "a\nb@example.com", "preferred_username": "ok@example.com"}))), Some("ok@example.com".into()), "a label with control characters is skipped");
    assert_eq!(account_label(&json!({})), None);
}

#[test]
fn a_refresh_request_carries_the_secret_the_same_way() {
    let fields = [("client_id", "bundled.apps.example"), ("refresh_token", "r"), ("grant_type", "refresh_token")];
    let out = token_fields(Provider::Google, &fields, Some("bundled.apps.example"), Some("s"));
    assert!(out.contains(&("client_secret", "s")));
}

const M: Provider = Provider::Microsoft;

/// The subject Heron keeps for `sub` of the test tenant.
fn ms_subject(sub: &str) -> String {
    format!("heron-oidc-v1:https://login.microsoftonline.com/{TEST_TENANT}/v2.0:{sub}")
}

#[test]
fn the_signed_in_account_comes_from_a_valid_provider_id_token() {
    use SignInError::{DifferentApp, InvalidIdToken, NoAccount, WrongIssuer};
    let subject = |p: Provider, claims: Value| account_subject(p, "app", &json!({"id_token": id_token(claims)}));
    let with = |p: Provider, key: &str, value: Value| {
        let mut claims = test_id_claims(p, "app", "user-1");
        claims[key] = value;
        claims
    };
    let without = |p: Provider, key: &str| {
        let mut claims = test_id_claims(p, "app", "user-1");
        claims.as_object_mut().unwrap().remove(key);
        claims
    };
    let now = Utc::now().timestamp();
    let other_tenant = "https://login.microsoftonline.com/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/v2.0";

    assert_eq!(subject(G, test_id_claims(G, "app", "user-1")), Ok("user-1".into()));
    assert_eq!(subject(G, with(G, "iss", json!("accounts.google.com"))), Ok("user-1".into()), "Google's other issuer spelling");
    assert_eq!(subject(M, test_id_claims(M, "app", "user-1")), Ok(ms_subject("user-1")));
    assert_eq!(subject(G, with(G, "aud", json!(["app"]))), Ok("user-1".into()), "a list holding only this app");
    assert_eq!(subject(G, with(G, "azp", json!("app"))), Ok("user-1".into()));
    assert_eq!(subject(M, with(M, "nbf", json!(now - 1))), Ok(ms_subject("user-1")));
    assert_eq!(subject(G, with(G, "iat", json!(now + 299))), Ok("user-1".into()), "five minutes of clock skew");

    let long = "x".repeat(256);
    for (provider, claims, want) in [
        (G, with(G, "iss", json!("https://attacker.example")), WrongIssuer),
        (G, without(G, "iss"), WrongIssuer),
        (G, with(G, "iss", json!(format!("https://login.microsoftonline.com/{TEST_TENANT}/v2.0"))), WrongIssuer),
        (M, with(M, "iss", json!("https://accounts.google.com")), WrongIssuer),
        (M, with(M, "iss", json!(other_tenant)), WrongIssuer),
        (M, with(M, "iss", json!(format!("http://login.microsoftonline.com/{TEST_TENANT}/v2.0"))), WrongIssuer),
        (M, with(M, "iss", json!(format!("https://login.microsoftonline.com.attacker.example/{TEST_TENANT}/v2.0"))), WrongIssuer),
        (M, with(M, "iss", json!(format!("https://login.microsoftonline.com/{TEST_TENANT}/v1.0"))), WrongIssuer),
        (M, with(M, "iss", json!(format!("https://login.microsoftonline.com/{TEST_TENANT}/v2.0?x=1"))), WrongIssuer),
        (M, without(M, "tid"), WrongIssuer),
        (M, with(M, "tid", json!("not-a-tenant")), WrongIssuer),
        (G, with(G, "aud", json!("other")), DifferentApp),
        (G, with(G, "aud", json!(["other", "app"])), DifferentApp),
        (G, with(G, "aud", json!(["other"])), DifferentApp),
        (G, without(G, "aud"), DifferentApp),
        (G, with(G, "azp", json!("other-app")), DifferentApp),
        (G, with(G, "exp", json!(now - 1)), InvalidIdToken),
        (G, with(G, "exp", json!(now)), InvalidIdToken),
        // `now` here is read before the check reads its own clock, so the margins leave ten
        // seconds: one past the limit would pass the check if a second ticked in between.
        (G, with(G, "iat", json!(now + 310)), InvalidIdToken),
        (G, with(G, "iat", json!(now + 7200)), InvalidIdToken),
        (M, with(M, "nbf", json!(now + 70)), InvalidIdToken),
        (M, with(M, "nbf", json!(now + 3600)), InvalidIdToken),
        (M, with(M, "nbf", json!("tomorrow")), NoAccount),
        (G, without(G, "exp"), NoAccount),
        (G, without(G, "iat"), NoAccount),
        (G, with(G, "sub", json!("")), NoAccount),
        (G, with(G, "sub", json!(long)), NoAccount),
        (G, without(G, "sub"), NoAccount),
    ] {
        assert_eq!(subject(provider, claims.clone()), Err(want), "{claims}");
    }
    for bad in [json!({}), json!({"id_token": "no-dots"}), json!({"id_token": "a.!!!.c"}), json!({"id_token": "a.bm90LWpzb24.c"})] {
        assert_eq!(account_subject(G, "app", &bad), Err(NoAccount), "{bad}");
    }
    assert!(WrongIssuer.message().contains("unexpected issuer"));
    assert!(InvalidIdToken.message().contains("expired, not-yet-valid"));
    assert!(DifferentApp.message().contains("different app"));
}

#[test]
fn a_microsoft_account_is_keyed_by_its_tenant_and_its_subject() {
    let subject = |claims: Value| account_subject(M, "app", &json!({"id_token": id_token(claims)})).unwrap();
    let first = subject(test_id_claims(M, "app", "same-subject"));
    let mut other_tenant = test_id_claims(M, "app", "same-subject");
    other_tenant["tid"] = json!("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee");
    other_tenant["iss"] = json!("https://login.microsoftonline.com/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/v2.0");
    let second = subject(other_tenant);
    assert_ne!(first, second, "the same sub from another tenant is another account");
    assert_ne!(account_id(M, &first), account_id(M, &second));
    assert_ne!(account_id(M, &first), account_id(M, "same-subject"), "and neither is the account filed under the bare sub");

    assert_eq!(bare_microsoft_subject(&first), Some("same-subject"));
    assert_eq!(bare_microsoft_subject(&ms_subject("odd/v2.0:sub")), Some("odd/v2.0:sub"), "only the first separator ends the tenant");
    assert_eq!(bare_microsoft_subject("same-subject"), None);
    assert_eq!(bare_microsoft_subject("user-1"), None);
}

#[test]
fn only_google_sign_ins_must_show_both_gmail_and_calendar_consent() {
    // Each token fails before anything is stored, so no vault is touched.
    // The home is still a temporary directory: this is the test that used client id "cid".
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config { home: dir.path().join("home"), ..Config::default() };
    let reason = |provider, token: Value| install(&cfg, provider, "cid", &token, None).unwrap_err().to_string();
    let gmail_only = json!({"scope": "openid https://www.googleapis.com/auth/gmail.readonly", "refresh_token": "r"});
    assert!(reason(Provider::Google, gmail_only).contains("consent was incomplete"));
    assert!(reason(Provider::Google, json!({"refresh_token": "r"})).contains("did not report granted OAuth scopes"));
    // Microsoft reports no Google scopes; it gets as far as asking who signed in.
    assert!(reason(Provider::Microsoft, json!({"refresh_token": "r"})).contains("which account signed in"));
}

#[test]
fn incomplete_granular_google_consent_is_not_accepted_as_full_sync() {
    let required = Provider::Google.scopes();
    assert!(required.contains("gmail.readonly"));
    assert!(required.contains("calendar.readonly"));
}
#[test]
fn pkce_is_sha256_base64url_without_padding() {
    assert_eq!(challenge("hello"), "LPJNul-wow4m6DsqxbninhsWHlwfp0JecwQzYpOLmCQ");
}
#[test]
fn callbacks_are_only_local_and_bound_to_the_provider() {
    assert!(begin(Provider::Google, "client", "https://my.site/oauth/callback/google", None).is_err());
    assert!(begin(Provider::Google, "client", "http://127.0.0.1:8080/oauth/callback/microsoft", None).is_err());
    assert!(begin(Provider::Google, "client", "http://127.0.0.1:8080/oauth/callback/google", None).is_ok());
}
#[test]
fn read_only_authorization_scopes_and_unique_state() {
    let (a, pending, url) = begin(Provider::Microsoft, "desktop-client", "http://localhost:8999/oauth/callback/microsoft", None).unwrap();
    let (b, _, _) = begin(Provider::Microsoft, "desktop-client", "http://localhost:8999/oauth/callback/microsoft", None).unwrap();
    assert_ne!(a, b);
    assert_eq!(pending.verifier.len(), 128);
    let pairs: HashMap<_, _> = url.query_pairs().into_owned().collect();
    assert_eq!(pairs.get("code_challenge_method").map(String::as_str), Some("S256"));
    assert!(pairs.get("scope").unwrap().contains("Calendars.Read"));
    assert!(!pairs.get("scope").unwrap().contains("Mail.Send"));
}

// ---------- identity, admission and sign-in ----------

#[test]
fn account_ids_are_stable_hashes_of_the_subject() {
    assert_eq!(account_id(G, "user-1"), "68c0b45ff8d4a21e5bb2430d4507a770");
    assert_eq!(account_id(G, ""), "543e8f35a92d701c7f07c1fa4c05f4bf");
    assert_eq!(account_id(G, "user-1"), account_id(G, "user-1"), "the same every time");
    assert_ne!(account_id(G, "user-2"), account_id(G, "user-1"));
    assert_ne!(account_id(Provider::Microsoft, "user-1"), account_id(G, "user-1"), "the provider is part of it");
    let id = account_id(G, "user-1");
    assert!(is_account_id(&id) && !id.contains("user"), "32 lowercase hex characters, never the raw sub");
    for bad in ["68C0B45FF8D4A21E5BB2430D4507A770", "68c0b45ff8d4a21e5bb2430d4507a77", "68c0b45ff8d4a21e5bb2430d4507a770a", "g8c0b45ff8d4a21e5bb2430d4507a770", ""] {
        assert!(!is_account_id(bad), "{bad}");
        assert!(AccountRef::parse(G, bad).is_none(), "{bad}");
    }
    let a = AccountRef::parse(G, &id).unwrap();
    assert_eq!(a.record_key(), "oauth_google_68c0b45ff8d4a21e5bb2430d4507a770");
    assert_eq!(a.mail_source(), "google_email:68c0b45ff8d4a21e5bb2430d4507a770");
    assert_eq!(a.calendar_source(), "google_calendar:68c0b45ff8d4a21e5bb2430d4507a770");
    assert_eq!(AccountRef::new(Provider::Microsoft, &id).mail_source(), "microsoft_email:68c0b45ff8d4a21e5bb2430d4507a770");
    assert_eq!(G.registry_key(), "oauth_google_accounts");
}

#[test]
fn admission_table_rows() {
    let different = SignInError::DifferentAccount(Some("you@gmail.com".into()));
    // Sign in again for a different ID: refused whatever else holds.
    for (listed, count) in [(true, 1), (false, 0), (false, 5)] {
        assert_eq!(admit(G, Some("you@gmail.com"), true, listed, count), Err(different.clone()), "{listed} {count}");
    }
    assert!(different.message().contains("Choose you@gmail.com in the account chooser"), "{}", different.message());
    // A listed account renews, even at the cap.
    assert_eq!(admit(G, None, false, true, 1), Ok(Admission::Renewed));
    assert_eq!(admit(G, None, false, true, MAX_ACCOUNTS_PER_PROVIDER), Ok(Admission::Renewed));
    // A new account: refused at the cap, added below it.
    assert_eq!(admit(G, None, false, false, MAX_ACCOUNTS_PER_PROVIDER), Err(SignInError::Cap(G)));
    assert_eq!(admit(Provider::Microsoft, None, false, false, MAX_ACCOUNTS_PER_PROVIDER + 1), Err(SignInError::Cap(Provider::Microsoft)));
    assert_eq!(admit(G, None, false, false, MAX_ACCOUNTS_PER_PROVIDER - 1), Ok(Admission::Added));
    assert_eq!(admit(G, None, false, false, 0), Ok(Admission::Added));
    assert_eq!(MAX_ACCOUNTS_PER_PROVIDER, 5);
    assert_eq!(SignInError::Cap(G).message(), "Heron can connect up to five Google accounts. Disconnect one to add another.");
}

#[test]
fn begin_sends_the_prompt_and_hint_for_each_request() {
    let query = |p: Provider, hint: Option<&str>| -> HashMap<String, String> {
        let redirect = match p {
            Provider::Google => "http://127.0.0.1:8080/oauth/callback/google",
            Provider::Microsoft => "http://localhost:8080/oauth/callback/microsoft",
        };
        let (_, pending, url) = begin(p, "cid", redirect, hint).unwrap();
        assert_eq!(pending.requested, None, "begin never picks the account; the server sets it");
        url.query_pairs().into_owned().collect()
    };
    // Add an account: the account chooser, no hint.
    let q = query(G, None);
    assert_eq!(q.get("prompt").map(String::as_str), Some("select_account consent"));
    assert_eq!(q.get("access_type").map(String::as_str), Some("offline"));
    assert!(!q.contains_key("login_hint"));
    let q = query(Provider::Microsoft, None);
    assert_eq!(q.get("prompt").map(String::as_str), Some("select_account"));
    assert!(!q.contains_key("login_hint"));
    // Sign in again with the address known: that account, pre-selected.
    let q = query(G, Some("you@gmail.com"));
    assert_eq!(q.get("prompt").map(String::as_str), Some("consent"));
    assert_eq!(q.get("login_hint").map(String::as_str), Some("you@gmail.com"));
    let q = query(Provider::Microsoft, Some("you@contoso.example"));
    assert!(!q.contains_key("prompt"));
    assert_eq!(q.get("login_hint").map(String::as_str), Some("you@contoso.example"));
    // A hint that can't be an address counts as none: the chooser again.
    for bad in ["a\nb@example.com", "  ", &"x".repeat(255)] {
        let q = query(G, Some(bad));
        assert_eq!(q.get("prompt").map(String::as_str), Some("select_account consent"), "{bad:?}");
        assert!(!q.contains_key("login_hint"));
    }
}

#[tokio::test]
async fn i1_a_sign_in_writes_only_its_own_account() {
    let t = test_app().await;
    let app = &t.app;
    sign_in(app, SUB_B, "refresh-b", Some("b@example.com"), None).unwrap();
    seed(app, &acct(SUB_B), "B");
    let b_items = titles(app, &acct(SUB_B).mail_source());
    // A new account writes its own record and the registry, nothing else.
    let before = entries(app);
    let added = sign_in(app, SUB_A, "refresh-a", Some("a@example.com"), None).unwrap();
    assert_eq!((added.account.id.as_str(), added.outcome, added.label.as_deref()), (ID_A, Admission::Added, Some("a@example.com")));
    let mut want = vec![G.registry_key(), acct(SUB_A).record_key()];
    want.sort();
    assert_eq!(changed(&before, &entries(app)), want);
    // A renewal writes only its own record.
    let before = entries(app);
    assert_eq!(sign_in(app, SUB_A, "refresh-a2", None, None).unwrap().outcome, Admission::Renewed);
    assert_eq!(changed(&before, &entries(app)), vec![acct(SUB_A).record_key()]);
    // B's record and sources are as they were; A's sources were never written.
    assert_eq!(record(app, &acct(SUB_B)).unwrap().refresh_token.as_deref(), Some("refresh-b"));
    assert_eq!(titles(app, &acct(SUB_B).mail_source()), b_items);
    assert_eq!(app.store.knowledge_count(&acct(SUB_A).mail_source()), 0);
    assert_eq!(read_registry(&app.cfg(), G).unwrap(), vec![account_id(G, SUB_B), ID_A.to_string()], "in the order added");
}

#[tokio::test]
async fn adding_a_listed_account_renews_it_and_keeps_its_data() {
    let t = test_app().await;
    let app = &t.app;
    assert_eq!(sign_in(app, SUB_A, "refresh-a", Some("a@example.com"), None).unwrap().outcome, Admission::Added);
    let first = record(app, &acct(SUB_A)).unwrap();
    seed(app, &acct(SUB_A), "A");
    // Add another account, and the same one is picked: renewed, not a second row.
    let again = sign_in(app, SUB_A, "refresh-a2", None, None).unwrap();
    assert_eq!(again.outcome, Admission::Renewed);
    assert_eq!(again.label.as_deref(), Some("a@example.com"), "with no label in the new token the old one is kept");
    let second = record(app, &acct(SUB_A)).unwrap();
    assert_ne!(second.epoch, first.epoch, "a renewal writes a new epoch");
    assert_eq!((second.refresh_token.as_deref(), second.label.as_deref(), second.needs_sign_in), (Some("refresh-a2"), Some("a@example.com"), false));
    assert_eq!(read_registry(&app.cfg(), G).unwrap(), vec![ID_A.to_string()]);
    assert_eq!(app.store.knowledge_count(&acct(SUB_A).mail_source()), 1);
    assert_eq!(app.store.knowledge_count(&acct(SUB_A).calendar_source()), 1);
    assert_eq!(app.store.memories_by_source(&acct(SUB_A).mail_source(), 10).unwrap().len(), 1);
    // A new label replaces the old one.
    assert_eq!(sign_in(app, SUB_A, "refresh-a3", Some("new@example.com"), None).unwrap().label.as_deref(), Some("new@example.com"));
}

#[tokio::test]
async fn sign_in_again_as_a_different_account_is_refused() {
    let t = test_app().await;
    let app = &t.app;
    sign_in(app, SUB_A, "refresh-a", Some("a@example.com"), None).unwrap();
    sign_in(app, SUB_B, "refresh-b", Some("b@example.com"), None).unwrap();
    let before = entries(app);
    // Sign in again on A, finished as B.
    let err = sign_in(app, SUB_B, "refresh-b2", Some("b@example.com"), Some(ID_A)).unwrap_err();
    assert_eq!(err, SignInError::DifferentAccount(Some("a@example.com".into())));
    assert_eq!(err.message(), "You signed in as a different account. Choose a@example.com in the account chooser.");
    // Finished as an account that isn't listed: refused too, not added.
    assert!(matches!(sign_in(app, "user-3", "refresh-c", None, Some(ID_A)), Err(SignInError::DifferentAccount(_))));
    assert_eq!(entries(app), before, "a refused sign-in writes nothing");
    // The right account renews.
    assert_eq!(sign_in(app, SUB_A, "refresh-a2", None, Some(ID_A)).unwrap().outcome, Admission::Renewed);
}

#[tokio::test]
async fn the_cap_refuses_a_new_account_but_not_a_renewal() {
    let t = test_app().await;
    let app = &t.app;
    for i in 0..MAX_ACCOUNTS_PER_PROVIDER {
        assert_eq!(sign_in(app, &format!("user-{i}"), &format!("refresh-{i}"), None, None).unwrap().outcome, Admission::Added, "account {i}");
    }
    let before = entries(app);
    let err = sign_in(app, "user-5", "refresh-5", None, None).unwrap_err();
    assert_eq!(err, SignInError::Cap(G));
    assert_eq!(entries(app), before, "the sixth account writes nothing");
    assert!(record(app, &acct("user-5")).is_none());
    assert_eq!(read_registry(&app.cfg(), G).unwrap().len(), MAX_ACCOUNTS_PER_PROVIDER);
    assert_eq!(sign_in(app, "user-2", "refresh-2b", None, None).unwrap().outcome, Admission::Renewed, "a listed account still renews at the cap");
    // The cap is per provider.
    let ms = install(&app.cfg(), Provider::Microsoft, "cid", &json!({"refresh_token": "ms", "id_token": id_token(test_id_claims(Provider::Microsoft, "cid", "user-5"))}), None).unwrap();
    assert_eq!(ms.outcome, Admission::Added);
}

#[tokio::test]
async fn a_failed_record_write_keeps_the_old_entries() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    sign_in(app, SUB_A, "refresh-a", Some("a@example.com"), None).unwrap();
    let before = entries(app);
    cfg.fail_next_on(VaultOp::Write, &acct(SUB_A).record_key());
    let err = install(&cfg, G, "new-cid", &token_for("new-cid", "refresh-a2", SUB_A, None), None).unwrap_err();
    assert_eq!(err, SignInError::Other);
    assert_eq!(err.message(), GENERIC_FAILURE, "the vault's own text is never shown");
    assert_eq!(entries(app), before, "the old token, client ID and epoch are all kept");
    assert_eq!(record(app, &acct(SUB_A)).unwrap().client_id.as_deref(), Some("cid"));
    // A new account whose record write fails is listed and signed out, never a token nothing lists.
    cfg.fail_next_on(VaultOp::Write, &acct(SUB_B).record_key());
    assert_eq!(sign_in(app, SUB_B, "refresh-b", None, None).unwrap_err(), SignInError::Other);
    assert_eq!(read_registry(&cfg, G).unwrap(), vec![ID_A.to_string(), account_id(G, SUB_B)]);
    assert!(record(app, &acct(SUB_B)).is_none());
    let listed = accounts(&cfg, G).unwrap();
    assert_eq!(listed.iter().map(|a| (a.connected, a.needs_sign_in)).collect::<Vec<_>>(), vec![(true, false), (false, true)]);
    // Signing in again fixes it.
    assert_eq!(sign_in(app, SUB_B, "refresh-b", None, None).unwrap().outcome, Admission::Renewed);
    assert!(record(app, &acct(SUB_B)).unwrap().connected());
}

/// Installing a credential in the OS vault: run on an authorized desktop, and in CI's vault step.
#[tokio::test]
#[cfg(any(target_os = "macos", windows))]
#[ignore = "requires an authorized, unlocked native credential vault"]
async fn reconnecting_the_same_account_keeps_its_data_vault_live() {
    let dir = tempfile::tempdir().unwrap();
    // Not enrolled in the test vault: this goes through `vault_backend`, which in a test build is
    // a stand-in made of files, not the real Keychain or Credential Manager.
    let cfg = Config { home: dir.path().join("oauth-vault-qualification"), ..Default::default() };
    let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap();
    let a = acct(SUB_A);
    assert_eq!(sign_in(&app, SUB_A, "first-refresh", Some("a@example.com"), None).unwrap().outcome, Admission::Added);
    let epoch = record(&app, &a).unwrap().epoch;
    app.store.replace_knowledge_snapshot(&a.mail_source(), &[("m1".into(), "Invoice".into(), "Due Friday".into(), 1)]).unwrap();
    app.memory.save("The invoice from Acme is due Friday", "fact", "", 0.5, &a.mail_source()).await.unwrap();

    // The consent expired or was revoked; the same person signs in again.
    assert_eq!(sign_in(&app, SUB_A, "second-refresh", None, None).unwrap().outcome, Admission::Renewed);
    let renewed = record(&app, &a).unwrap();
    assert_eq!(renewed.refresh_token.as_deref(), Some("second-refresh"));
    assert_ne!(renewed.epoch, epoch, "a renewal writes a new epoch");
    assert_eq!(app.store.knowledge_count(&a.mail_source()), 1);
    assert_eq!(app.store.memories_by_source(&a.mail_source(), 10).unwrap().len(), 1);

    // Another account is a second account, not a takeover of the first.
    assert_eq!(sign_in(&app, SUB_B, "other-refresh", None, None).unwrap().outcome, Admission::Added);
    assert_eq!(record(&app, &a).unwrap().refresh_token.as_deref(), Some("second-refresh"));
    assert_eq!(disconnect(&app, &a).unwrap(), (1, 1));
    disconnect(&app, &acct(SUB_B)).unwrap();
    assert!(record(&app, &a).is_none() && record(&app, &acct(SUB_B)).is_none());
    assert!(read_registry(&app.cfg(), G).unwrap().is_empty(), "nothing is left in the vault");
}

// ---------- sync, epochs and the signed-out flag ----------

#[tokio::test]
async fn an_expired_grant_signs_the_account_out() {
    let t = test_app().await;
    let app = &t.app;
    let a = acct(SUB_A);
    sign_in(app, SUB_A, "refresh-a", Some("a@example.com"), None).unwrap();
    seed(app, &a, "A");
    let fake = FakeProvider::new();
    let http = ProviderHttp::Fake(fake.clone());
    // Other refusals are errors, but only HTTP 400 with invalid_grant signs the account out.
    for (status, reply) in [(401, json!({"error": "invalid_grant"})), (400, json!({"error": "invalid_client"})), (500, Value::Null)] {
        fake.token("refresh-a", status, reply);
        assert!(sync_with(app, &http, &a).await.is_err());
        assert!(record(app, &a).unwrap().connected(), "HTTP {status}");
    }
    fake.token("refresh-a", 400, json!({"error": "invalid_grant", "error_description": "Token has been expired or revoked."}));
    let err = sync_with(app, &http, &a).await.unwrap_err();
    assert_eq!(err.to_string(), signed_out_message_for(G, Some("invalid_grant")));
    assert!(err.to_string().contains("7 days"));
    assert!(!format!("{err:#}").contains("expired or revoked"), "provider text is never shown");
    let rec = record(app, &a).unwrap();
    assert!(rec.needs_sign_in && !rec.connected());
    assert_eq!(rec.sign_in_reason.as_deref(), Some("invalid_grant"));
    assert_eq!(rec.refresh_token.as_deref(), Some("refresh-a"));
    let listed = accounts(&app.cfg(), G).unwrap();
    assert_eq!((listed.len(), listed[0].connected, listed[0].needs_sign_in, listed[0].label.as_deref()), (1, false, true, Some("a@example.com")));
    assert!(connected_accounts(&app.cfg(), G).unwrap().is_empty(), "background sync skips it");
    assert_eq!(app.store.knowledge_count(&a.mail_source()), 1, "its items stay");
    // A signed-out account doesn't call the provider at all.
    let calls = fake.token_request_count();
    assert!(sync_with(app, &http, &a).await.is_err());
    assert_eq!(fake.token_request_count(), calls);
    // A renewal clears the flag.
    assert_eq!(sign_in(app, SUB_A, "refresh-a2", None, Some(ID_A)).unwrap().outcome, Admission::Renewed);
    assert!(record(app, &a).unwrap().connected());
    assert_eq!(record(app, &a).unwrap().sign_in_reason, None);
    assert_eq!(app.store.memories_by_source(&a.mail_source(), 10).unwrap().len(), 1);
}

#[tokio::test]
async fn saving_the_secret_of_the_same_google_app_revives_its_accounts() {
    const ID: &str = "123-heron.apps.googleusercontent.com";
    let t = test_app().await;
    let (app, a) = (&t.app, acct(SUB_A));
    sign_in(app, SUB_A, "refresh-a", Some("a@example.com"), None).unwrap();
    let mut rec = record(app, &a).unwrap();
    rec.client_id = Some(ID.into());
    write_record(&app.cfg(), &a, &rec).unwrap();
    let fake = FakeProvider::new();
    let http = ProviderHttp::Fake(fake.clone());
    fake.token("refresh-a", 400, json!({"error": "invalid_request", "error_description": "client_secret is missing."}));
    let err = sync_with(app, &http, &a).await.unwrap_err().to_string();
    assert!(err.contains("client secret"), "{err}");
    assert!(record(app, &a).unwrap().connected(), "with no app set up, the account stays as it is");
    own_client::save(&app.cfg(), G, ID, "made-up-secret").unwrap();
    script(&fake, "refresh-a", "access-a", None, "A");
    sync_with(app, &http, &a).await.unwrap();
    assert_eq!(fake.token_requests.lock().unwrap().last().unwrap()["client_secret"], "made-up-secret");
}

#[tokio::test]
async fn a_stale_invalid_grant_never_signs_out_a_renewed_account() {
    // While a refresh with the old token is on its way, the account changes: renewed with a new
    // token, renewed with the same token (a new epoch), or its token rotated under the same epoch.
    for change in ["new token", "same token", "rotated"] {
        let t = test_app().await;
        let a = acct(SUB_A);
        sign_in(&t.app, SUB_A, "refresh-a", None, None).unwrap();
        let fake = FakeProvider::new();
        fake.token("refresh-a", 400, json!({"error": "invalid_grant"}));
        let hold = fake.hold("refresh-a");
        let (app, http, account) = (t.app.clone(), ProviderHttp::Fake(fake.clone()), a.clone());
        let task = tokio::spawn(async move { sync_with(&app, &http, &account).await });
        hold.reached.notified().await;
        match change {
            "new token" => { sign_in(&t.app, SUB_A, "refresh-a2", None, None).unwrap(); }
            "same token" => { sign_in(&t.app, SUB_A, "refresh-a", None, None).unwrap(); }
            _ => {
                let mut rec = record(&t.app, &a).unwrap();
                rec.refresh_token = Some("refresh-a3".into());
                write_record(&t.app.cfg(), &a, &rec).unwrap();
            }
        }
        let current = record(&t.app, &a).unwrap();
        hold.release.notify_one();
        assert!(task.await.unwrap().is_err());
        assert_eq!(record(&t.app, &a).unwrap(), current, "{change}: the late rejection changed the renewed account");
        assert!(current.connected(), "{change}");
    }
}

#[tokio::test]
async fn i2_a_sync_that_outlives_its_account_writes_nothing() {
    for renew in [false, true] {
        let t = test_app().await;
        let (a, b) = (acct(SUB_A), acct(SUB_B));
        sign_in(&t.app, SUB_A, "refresh-a", None, None).unwrap();
        sign_in(&t.app, SUB_B, "refresh-b", None, None).unwrap();
        seed(&t.app, &a, "A old");
        seed(&t.app, &b, "B");
        let fake = FakeProvider::new();
        script(&fake, "refresh-a", "access-a", None, "Anew");
        // Paused after the token refresh, in the middle of the fetch.
        let hold = fake.hold("access-a");
        let (app, http, account) = (t.app.clone(), ProviderHttp::Fake(fake.clone()), a.clone());
        let task = tokio::spawn(async move { sync_with(&app, &http, &account).await });
        hold.reached.notified().await;
        if renew {
            sign_in(&t.app, SUB_A, "refresh-a2", None, None).unwrap();
        } else {
            disconnect(&t.app, &a).unwrap();
        }
        hold.release.notify_one();
        assert!(task.await.unwrap().is_err(), "renew={renew}: the sync committed");
        if renew {
            assert_eq!(titles(&t.app, &a.mail_source()), vec!["A old invoice".to_string()], "nothing from before the renewal was written");
        } else {
            assert_eq!(t.app.store.knowledge_count_family("google_email"), 1, "only B's item is left");
            assert!(record(&t.app, &a).is_none());
        }
        assert_eq!(titles(&t.app, &b.mail_source()), vec!["B invoice".to_string()], "B is never written");
        assert_eq!(titles(&t.app, &b.calendar_source()), vec!["B review".to_string()]);
    }
}

#[tokio::test]
async fn i8_two_accounts_sync_at_once_with_their_own_tokens() {
    let t = test_app().await;
    let (a, b) = (acct(SUB_A), acct(SUB_B));
    sign_in(&t.app, SUB_A, "refresh-a", None, None).unwrap();
    sign_in(&t.app, SUB_B, "refresh-b", None, None).unwrap();
    let fake = FakeProvider::new();
    // Microsoft-style: every refresh returns a new refresh token.
    script(&fake, "refresh-a", "access-a", Some("refresh-a2"), "Alpha");
    script(&fake, "refresh-b", "access-b", Some("refresh-b2"), "Beta");
    let http = ProviderHttp::Fake(fake.clone());
    let hold = fake.hold("access-a");
    let (app, http_a, account) = (t.app.clone(), http.clone(), a.clone());
    let task = tokio::spawn(async move { sync_with(&app, &http_a, &account).await });
    hold.reached.notified().await;
    // While A is mid-fetch, B syncs to the end: there is no provider-wide lock.
    let done = tokio::time::timeout(Duration::from_secs(10), sync_with(&t.app, &http, &b)).await.expect("B waited for A");
    assert_eq!(done.unwrap(), (1, 1));
    hold.release.notify_one();
    assert_eq!(task.await.unwrap().unwrap(), (1, 1));
    assert_eq!(record(&t.app, &a).unwrap().refresh_token.as_deref(), Some("refresh-a2"));
    assert_eq!(record(&t.app, &b).unwrap().refresh_token.as_deref(), Some("refresh-b2"));
    assert_eq!(titles(&t.app, &a.mail_source()), vec!["Alpha".to_string()]);
    assert_eq!(titles(&t.app, &b.mail_source()), vec!["Beta".to_string()]);
    assert_eq!(titles(&t.app, &b.calendar_source()), vec!["Beta".to_string()]);
    let sent: Vec<(String, String)> = fake.token_requests.lock().unwrap().iter().map(|r| (r["refresh_token"].clone(), r["client_id"].clone())).collect();
    assert_eq!(sent.len(), 2);
    assert!(sent.contains(&("refresh-a".into(), "cid".into())) && sent.contains(&("refresh-b".into(), "cid".into())), "{sent:?}");
}

// ---------- disconnect ----------

#[tokio::test]
async fn i3_disconnect_removes_one_account_and_keeps_the_other() {
    let t = test_app().await;
    let app = &t.app;
    let (a, b) = (acct(SUB_A), acct(SUB_B));
    sign_in(app, SUB_A, "refresh-a", None, None).unwrap();
    sign_in(app, SUB_B, "refresh-b", None, None).unwrap();
    seed(app, &a, "A");
    seed(app, &b, "B");
    let b_record = record(app, &b).unwrap();
    assert_eq!(disconnect(app, &a).unwrap(), (2, 2));
    assert!(record(app, &a).is_none());
    assert_eq!(read_registry(&app.cfg(), G).unwrap(), vec![b.id.clone()]);
    assert_eq!(app.store.knowledge_count(&a.mail_source()) + app.store.knowledge_count(&a.calendar_source()), 0);
    assert!(app.store.memories_by_source(&a.mail_source(), 10).unwrap().is_empty());
    assert_eq!(record(app, &b).unwrap(), b_record, "B's record is unchanged");
    assert_eq!((app.store.knowledge_count(&b.mail_source()), app.store.knowledge_count(&b.calendar_source())), (1, 1));
    assert_eq!(app.store.memories_by_source(&b.calendar_source(), 10).unwrap().len(), 1);
    assert_eq!(disconnect(app, &a).unwrap(), (0, 0), "disconnecting again is harmless");
    // Stopped part-way: listed and signed out, and a retry finishes.
    app.store.execute_batch_for_test("CREATE TEMP TRIGGER stuck BEFORE DELETE ON knowledge BEGIN SELECT RAISE(ABORT, 'disk busy'); END;");
    assert!(disconnect(app, &b).is_err());
    assert!(is_listed(&app.cfg(), &b).unwrap());
    assert!(!accounts(&app.cfg(), G).unwrap()[0].connected, "it can no longer sync");
    app.store.execute_batch_for_test("DROP TRIGGER stuck;");
    assert_eq!(disconnect(app, &b).unwrap(), (2, 2));
    assert!(read_registry(&app.cfg(), G).unwrap().is_empty());
}

#[tokio::test]
async fn i3_a_vault_read_error_never_empties_the_registry() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    let (a, b) = (acct(SUB_A), acct(SUB_B));
    sign_in(app, SUB_A, "refresh-a", None, None).unwrap();
    sign_in(app, SUB_B, "refresh-b", None, None).unwrap();
    seed(app, &b, "B");
    let b_record = record(app, &b).unwrap();
    cfg.fail_next_on(VaultOp::Read, &G.registry_key());
    assert!(disconnect(app, &a).is_err());
    assert_eq!(read_registry(&cfg, G).unwrap(), vec![a.id.clone(), b.id.clone()], "the list was not written back empty");
    assert_eq!(record(app, &b).unwrap(), b_record);
    assert_eq!(app.store.knowledge_count(&b.mail_source()), 1);
    // Listing with a read error is an error, never an empty list.
    cfg.fail_next_on(VaultOp::Read, &G.registry_key());
    assert!(accounts(&cfg, G).is_err());
    cfg.fail_next_on(VaultOp::Read, &b.record_key());
    assert!(accounts(&cfg, G).is_err(), "nor does an unreadable record read as signed out");
    // A sign-in that cannot read the registry writes nothing.
    let before = entries(app);
    cfg.fail_next_on(VaultOp::Read, &G.registry_key());
    assert_eq!(sign_in(app, "user-3", "refresh-c", None, None).unwrap_err(), SignInError::Other);
    assert_eq!(entries(app), before);
    // The retry finishes.
    disconnect(app, &a).unwrap();
    assert_eq!(read_registry(&cfg, G).unwrap(), vec![b.id.clone()]);
}

// ---------- migration ----------

/// The single-account layout: the old entries and bare-named rows (two items, two memories).
fn plant_legacy(app: &App, token_in_vault: bool, subject: Option<&str>) {
    let cfg = app.cfg();
    if token_in_vault {
        cfg.store_vault_only_secret("oauth_google_refresh_token", "refresh-old").unwrap();
    }
    for (field, value) in [("account_subject", subject), ("client_id", Some("cid")), ("account_label", Some("you@gmail.com")), ("account_epoch", Some("e1"))] {
        if let Some(value) = value {
            cfg.store_secret(&format!("oauth_google_{field}"), value).unwrap();
        }
    }
    app.store.upsert_knowledge("google_email", "m1", "Invoice", "Please pay", 1).unwrap();
    app.store.upsert_knowledge("google_calendar", "e1", "Review", "When: soon", 2).unwrap();
    app.store.insert_memory("fact", "Acme invoices are due Friday", "google_email", 0.5, "google_email", None, false, "hash-v1").unwrap();
    app.store.insert_memory("fact", "Reviews are on Mondays", "google_calendar", 0.5, "google_calendar", None, false, "hash-v1").unwrap();
}

fn assert_migrated(app: &App, id: &str, refresh: Option<&str>) {
    let cfg = app.cfg();
    let a = AccountRef::new(G, id);
    assert_eq!(read_registry(&cfg, G).unwrap(), vec![id.to_string()]);
    let rec = record(app, &a).expect("a record");
    assert_eq!((rec.refresh_token.as_deref(), rec.client_id.as_deref(), rec.label.as_deref(), rec.needs_sign_in), (refresh, Some("cid"), Some("you@gmail.com"), false));
    assert_eq!((app.store.knowledge_count("google_email"), app.store.knowledge_count("google_calendar")), (0, 0));
    assert_eq!((app.store.knowledge_count(&a.mail_source()), app.store.knowledge_count(&a.calendar_source())), (1, 1));
    let memories = app.store.memories_by_source(&a.mail_source(), 10).unwrap();
    assert_eq!((memories.len(), memories[0].tags.as_str()), (1, a.mail_source().as_str()), "tags follow the rename");
    assert!(!upgrade_pending(&cfg, G).unwrap());
    assert_eq!(legacy_entry(&cfg, G).unwrap(), None);
    for field in ["account_subject", "client_id", "account_label", "account_epoch"] {
        assert_eq!(cfg.secret(&format!("oauth_google_{field}")), None, "{field}");
    }
}

#[tokio::test]
async fn i5_migration_can_stop_after_any_step_and_run_again() {
    for stop in ["read", "rename", "registry", "record", "commit"] {
        let t = test_app().await;
        let app = &t.app;
        let cfg = app.cfg();
        plant_legacy(app, true, Some(SUB_A));
        let a = acct(SUB_A);
        match stop {
            "read" => cfg.fail_next_on(VaultOp::Read, "oauth_google_account_subject"),
            "rename" => app.store.execute_batch_for_test("CREATE TEMP TRIGGER stuck BEFORE UPDATE ON knowledge BEGIN SELECT RAISE(ABORT, 'disk busy'); END;"),
            "registry" => cfg.fail_next_on(VaultOp::Write, &G.registry_key()),
            "record" => cfg.fail_next_on(VaultOp::Write, &a.record_key()),
            _ => cfg.fail_next_on(VaultOp::Delete, "oauth_google_refresh_token"),
        }
        migrate_legacy_accounts(app);
        // Whichever step stopped it, the old token is still there: it is deleted only at the end.
        assert!(upgrade_pending(&cfg, G).unwrap(), "{stop}");
        assert_eq!(cfg.vault_only_secret_checked("oauth_google_refresh_token").unwrap().as_deref(), Some("refresh-old"), "{stop}");
        let renamed = app.store.knowledge_count(&a.mail_source()) == 1;
        let listed = is_listed(&cfg, &a).unwrap();
        let has_record = record(app, &a).is_some();
        let want = match stop {
            "read" | "rename" => (false, false, false),
            "registry" => (true, false, false),
            "record" => (true, true, false),
            _ => (true, true, true),
        };
        assert_eq!((renamed, listed, has_record), want, "{stop}");
        assert_eq!(app.store.knowledge_count("google_email"), if renamed { 0 } else { 1 }, "{stop}: all or nothing");
        if stop == "rename" {
            app.store.execute_batch_for_test("DROP TRIGGER stuck;");
        }
        migrate_legacy_accounts(app);
        assert_migrated(app, ID_A, Some("refresh-old"));
        assert!(record(app, &a).unwrap().connected(), "{stop}: it keeps working with no new sign-in");
        // Once more: nothing changes.
        let before = entries(app);
        migrate_legacy_accounts(app);
        assert_eq!(entries(app), before, "{stop}");
    }
}

#[tokio::test]
async fn i5_migration_never_overwrites_an_existing_record() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    let a = acct(SUB_A);
    plant_legacy(app, true, Some(SUB_A));
    // An earlier run, or a sign-in, already wrote this account's record.
    let existing = AccountRecord { refresh_token: Some("refresh-new".into()), client_id: Some("cid-new".into()), epoch: "kept".into(), label: Some("new@example.com".into()), needs_sign_in: false, sign_in_reason: None };
    write_record(&cfg, &a, &existing).unwrap();
    migrate_legacy_accounts(app);
    assert_eq!(record(app, &a).unwrap(), existing);
    assert_eq!(read_registry(&cfg, G).unwrap(), vec![ID_A.to_string()]);
    assert!(!upgrade_pending(&cfg, G).unwrap());
    assert_eq!(app.store.knowledge_count(&a.mail_source()), 1);

    // A damaged record is left alone too, and shows signed out.
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    plant_legacy(app, true, Some(SUB_A));
    cfg.store_vault_only_secret(&a.record_key(), "{not json").unwrap();
    migrate_legacy_accounts(app);
    assert_eq!(cfg.vault_only_secret_checked(&a.record_key()).unwrap().as_deref(), Some("{not json"));
    assert!(!upgrade_pending(&cfg, G).unwrap());
    let listed = accounts(&cfg, G).unwrap();
    assert_eq!((listed.len(), listed[0].connected), (1, false));
}

#[tokio::test]
async fn i5_disconnect_during_an_incomplete_upgrade_stays_disconnected() {
    // Stopped after step 4: listed, with no record.
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    let a = acct(SUB_A);
    plant_legacy(app, true, Some(SUB_A));
    cfg.fail_next_on(VaultOp::Write, &a.record_key());
    migrate_legacy_accounts(app);
    assert!(is_listed(&cfg, &a).unwrap() && upgrade_pending(&cfg, G).unwrap());
    assert_eq!(disconnect(app, &a).unwrap(), (2, 2));
    assert!(!upgrade_pending(&cfg, G).unwrap(), "the old token went with it");
    migrate_legacy_accounts(app);
    assert!(read_registry(&cfg, G).unwrap().is_empty(), "the account did not come back");
    assert!(record(app, &a).is_none());
    assert_eq!(app.store.knowledge_count_family("google_email") + app.store.knowledge_count_family("google_calendar"), 0);

    // Stopped after step 3: renamed but not listed. The provider-level Disconnect removes it all.
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    plant_legacy(app, true, Some(SUB_A));
    cfg.fail_next_on(VaultOp::Write, &G.registry_key());
    migrate_legacy_accounts(app);
    assert!(!is_listed(&cfg, &a).unwrap() && upgrade_pending(&cfg, G).unwrap());
    assert_eq!(disconnect_old_data(app, G).unwrap(), (2, 2));
    assert!(!upgrade_pending(&cfg, G).unwrap());
    migrate_legacy_accounts(app);
    assert!(read_registry(&cfg, G).unwrap().is_empty());
    assert!(record(app, &a).is_none());
    assert_eq!(disconnect_old_data(app, G).unwrap(), (0, 0), "nothing left");
}

#[tokio::test]
async fn a_disconnect_that_stops_partway_through_an_upgrade_keeps_the_account_signed_out() {
    for (op, key) in [(VaultOp::Read, "refresh_token"), (VaultOp::Read, "account_subject"), (VaultOp::Delete, "refresh_token")] {
        let t = test_app().await;
        let app = &t.app;
        let cfg = app.cfg();
        let a = acct(SUB_A);
        plant_legacy(app, true, Some(SUB_A));
        cfg.fail_next_on(VaultOp::Write, &a.record_key());
        migrate_legacy_accounts(app);
        assert!(is_listed(&cfg, &a).unwrap() && upgrade_pending(&cfg, G).unwrap());

        cfg.fail_next_on(op, &G.legacy_key(key));
        assert!(disconnect(app, &a).is_err(), "{op:?} {key}");
        let signed_out = || {
            let listed = accounts(&cfg, G).unwrap();
            assert_eq!((listed.len(), listed[0].connected), (1, false), "{op:?} {key}: it can be removed again");
        };
        signed_out();
        // Heron starts again before the retry.
        migrate_legacy_accounts(app);
        signed_out();
        disconnect(app, &a).unwrap();
        migrate_legacy_accounts(app);
        assert!(read_registry(&cfg, G).unwrap().is_empty(), "{op:?} {key}");
        assert!(record(app, &a).is_none() && !upgrade_pending(&cfg, G).unwrap());
        assert_eq!(app.store.knowledge_count_family("google_email") + app.store.knowledge_count_family("google_calendar"), 0);
    }
}

#[tokio::test]
async fn migration_files_a_fallback_file_token_as_signed_out() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    // A token from before the verified vault: the fallback file is the only copy.
    std::fs::write(cfg.home.join("secrets.json"), json!({
        "oauth_google_refresh_token": "legacy-refresh", "oauth_google_account_epoch": "e1", "oauth_google_client_id": "cid",
        "oauth_google_account_subject": SUB_A, "oauth_google_account_label": "you@gmail.com",
    }).to_string()).unwrap();
    app.store.upsert_knowledge("google_email", "m1", "Invoice", "Due Friday", 1).unwrap();
    app.store.insert_memory("fact", "The invoice from Acme is due Friday", "google_email", 0.5, "google_email", None, false, "hash-v1").unwrap();
    assert!(upgrade_pending(&cfg, G).unwrap());
    migrate_legacy_accounts(app);
    let a = acct(SUB_A);
    let rec = record(app, &a).unwrap();
    assert_eq!((rec.refresh_token, rec.client_id.as_deref(), rec.label.as_deref()), (None, Some("cid"), Some("you@gmail.com")), "the file token is never used");
    let listed = accounts(&cfg, G).unwrap();
    assert_eq!((listed[0].connected, listed[0].needs_sign_in), (false, true));
    assert_eq!(app.store.knowledge_count(&a.mail_source()), 1, "its items stay");
    assert!(!std::fs::read_to_string(cfg.home.join("secrets.json")).unwrap_or_default().contains("legacy-refresh"));
    assert!(!upgrade_pending(&cfg, G).unwrap());
    // Signing in again renews it.
    assert_eq!(sign_in(app, SUB_A, "refresh-a", None, Some(ID_A)).unwrap().outcome, Admission::Renewed);
    // Disconnect removes its items and memories.
    assert_eq!(disconnect(app, &a).unwrap(), (1, 1));
    assert_eq!(app.store.knowledge_count_family("google_email"), 0);
    assert!(read_registry(&cfg, G).unwrap().is_empty());
}

#[tokio::test]
async fn migration_files_a_connection_without_a_subject_under_a_fixed_id() {
    let t = test_app().await;
    let app = &t.app;
    plant_legacy(app, true, None);
    migrate_legacy_accounts(app);
    let fixed = account_id(G, "");
    assert_eq!(fixed, "543e8f35a92d701c7f07c1fa4c05f4bf");
    assert_migrated(app, &fixed, Some("refresh-old"));
    assert!(record(app, &AccountRef::new(G, &fixed)).unwrap().connected(), "it keeps syncing while its token works");
    // A later sign-in gives the real sub, so it arrives as a second row.
    assert_eq!(sign_in(app, SUB_A, "refresh-a", None, None).unwrap().outcome, Admission::Added);
    assert_eq!(read_registry(&app.cfg(), G).unwrap().len(), 2);
}

#[tokio::test]
async fn migration_stops_on_an_unreadable_old_subject() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    plant_legacy(app, true, Some(SUB_A));
    cfg.fail_next_on(VaultOp::Read, "oauth_google_account_subject");
    migrate_legacy_accounts(app);
    assert!(read_registry(&cfg, G).unwrap().is_empty());
    assert!(record(app, &acct("")).is_none(), "never filed under the wrong ID");
    assert_eq!(app.store.knowledge_count("google_email"), 1, "nothing renamed");
    assert!(upgrade_pending(&cfg, G).unwrap());
    migrate_legacy_accounts(app);
    assert_migrated(app, ID_A, Some("refresh-old"));
    assert!(record(app, &acct("")).is_none());
}

// ---------- messages ----------

#[test]
fn failure_codes_map_to_fixed_messages() {
    let ms = Provider::Microsoft;
    let noise = " The user or administrator has not consented to use the application <script>x</script>. Trace ID: 1234";
    let with_code = |n: &str| format!("AADSTS{n}:{noise}");
    let cases: Vec<(Provider, Option<&str>, Option<String>, String)> = vec![
        (G, Some("access_denied"), None, "Google stopped the sign-in. You may have declined access, or this address isn't on Heron's test-user list yet.".into()),
        (G, Some("admin_policy_enforced"), Some(noise.into()), "Your organisation's Google admin doesn't allow Heron. An admin can mark Heron as trusted in the Google Admin console, under Security › Access and data control › API controls.".into()),
        (G, Some("org_internal"), None, "Heron's Google sign-in is set up to accept accounts from one organisation only.".into()),
        (G, Some("server_error"), Some(with_code("65001")), GENERIC_FAILURE.into()),
        (G, None, None, GENERIC_FAILURE.into()),
        (ms, Some("access_denied"), Some(with_code("65001")), "Your organisation needs an admin to approve Heron before this account can sign in (Microsoft code AADSTS65001).".into()),
        (ms, Some("invalid_request"), Some(with_code("90093")), "Your organisation needs an admin to approve Heron before this account can sign in (Microsoft code AADSTS90093).".into()),
        (ms, Some("invalid_request"), Some(with_code("90094")), "Your organisation needs an admin to approve Heron before this account can sign in (Microsoft code AADSTS90094).".into()),
        (ms, Some("invalid_request"), Some(with_code("900941")), "Your organisation needs an admin to approve Heron before this account can sign in (Microsoft code AADSTS900941).".into()),
        (ms, Some("access_denied"), Some(with_code("65004")), "You didn't allow access.".into()),
        (ms, Some("access_denied"), None, "You didn't allow access.".into()),
        (ms, Some("access_denied"), Some(noise.into()), "You didn't allow access.".into()),
        (ms, Some("access_denied"), Some(with_code("50194")), "Microsoft stopped the sign-in (code AADSTS50194).".into()),
        (ms, Some("invalid_request"), Some(with_code("7000215")), "Microsoft stopped the sign-in (code AADSTS7000215).".into()),
        (ms, Some("invalid_request"), Some("AADSTS1234: short".into()), GENERIC_FAILURE.into()),
        (ms, None, None, GENERIC_FAILURE.into()),
    ];
    for (provider, error, description, want) in cases {
        let got = describe_failure(provider, error, description.as_deref());
        assert_eq!(got, want, "{provider:?} {error:?} {description:?}");
        for text in ["consented", "script", "Trace"] {
            assert!(!got.contains(text), "provider text was shown: {got}");
        }
    }
    assert!(SignInError::TokenRejected(TokenError { status: 400, error: None }).message().contains("(HTTP 400)"));
    assert_eq!(SignInError::Other.message(), GENERIC_FAILURE);
    assert_eq!(SignInError::Cap(ms).message(), "Heron can connect up to five Microsoft accounts. Disconnect one to add another.");
    assert!(SignInError::NoAccount.message().contains("which account signed in"));
    assert!(SignInError::ExpiredCode.message().contains("expired"));
    assert!(SignInError::DifferentAccount(None).message().starts_with("You signed in as a different account."));
    assert_eq!(signed_out_message(G), "Google signed Heron out of this account. Sign in again so Heron can keep reading it. Nothing Heron learned from it is lost.");
    assert_eq!(cancelled_message(ms), "This sign-in was cancelled because a Microsoft account was disconnected. Start the sign-in again.");
}


// ---------- a single-account connection, then a sign-in under the tenant-keyed identity ----------

/// The old entries of a single-account connection of `provider`, filed under `subject`.
fn plant_old_connection(app: &App, provider: Provider, subject: &str) {
    let cfg = app.cfg();
    cfg.store_vault_only_secret(&format!("oauth_{}_refresh_token", provider.name()), "refresh-old").unwrap();
    for (field, value) in [("account_subject", subject), ("client_id", "cid"), ("account_label", "you@example.com"), ("account_epoch", "e1")] {
        cfg.store_secret(&format!("oauth_{}_{field}", provider.name()), value).unwrap();
    }
}

fn ms_token(refresh: &str, sub: &str) -> Value {
    json!({"access_token": format!("access-{refresh}"), "refresh_token": refresh, "id_token": id_token(test_id_claims(M, "cid", sub))})
}

#[tokio::test]
async fn a_migrated_google_account_signs_in_again_as_itself() {
    let t = test_app().await;
    let app = &t.app;
    plant_old_connection(app, G, SUB_A);
    migrate_legacy_accounts(app);
    assert_eq!(read_registry(&app.cfg(), G).unwrap(), vec![ID_A.to_string()]);
    let again = sign_in(app, SUB_A, "refresh-new", None, Some(ID_A)).unwrap();
    assert_eq!((again.outcome, again.account), (Admission::Renewed, acct(SUB_A)));
    assert_eq!(record(app, &acct(SUB_A)).unwrap().refresh_token.as_deref(), Some("refresh-new"));
    assert_eq!(read_registry(&app.cfg(), G).unwrap(), vec![ID_A.to_string()], "still one account");
}

#[tokio::test]
async fn a_migrated_microsoft_account_with_a_tenant_keyed_subject_signs_in_again_as_itself() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    let stored = ms_subject("user-7");
    plant_old_connection(app, M, &stored);
    assert_eq!(legacy_entry(&cfg, M).unwrap().unwrap().subject.as_deref(), Some(stored.as_str()), "the long subject is read back whole");
    migrate_legacy_accounts(app);
    let account = AccountRef::new(M, account_id(M, &stored));
    assert_eq!(read_registry(&cfg, M).unwrap(), vec![account.id.clone()]);
    assert_eq!(record(app, &account).unwrap().refresh_token.as_deref(), Some("refresh-old"));

    let again = install(&cfg, M, "cid", &ms_token("refresh-new", "user-7"), Some(&account.id)).unwrap();
    assert_eq!((again.outcome, &again.account), (Admission::Renewed, &account));
    assert_eq!(record(app, &account).unwrap().refresh_token.as_deref(), Some("refresh-new"));
    assert_eq!(read_registry(&cfg, M).unwrap(), vec![account.id.clone()], "still one account");
}

#[tokio::test]
async fn a_microsoft_account_filed_under_its_bare_subject_must_be_disconnected_first() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    plant_old_connection(app, M, "user-7");
    migrate_legacy_accounts(app);
    let old = AccountRef::new(M, account_id(M, "user-7"));
    assert_eq!(read_registry(&cfg, M).unwrap(), vec![old.id.clone()]);

    // Neither Sign in again on that row nor Add account may bind it to a tenant or list it twice.
    let before = entries(app);
    for requested in [Some(old.id.as_str()), None] {
        let err = install(&cfg, M, "cid", &ms_token("refresh-new", "user-7"), requested).unwrap_err();
        assert_eq!(err, SignInError::LegacyIdentity, "{requested:?}");
        assert!(err.message().contains("Disconnect it first"));
    }
    assert_eq!(entries(app), before, "a refused sign-in writes nothing");
    assert_eq!(record(app, &old).unwrap().refresh_token.as_deref(), Some("refresh-old"));

    // Someone else of the same provider is unaffected by that old account.
    let other = install(&cfg, M, "cid", &ms_token("refresh-other", "user-8"), None).unwrap();
    assert_eq!(other.outcome, Admission::Added);

    // After the disconnect the message asks for, the account connects under its tenant.
    disconnect(app, &old).unwrap();
    let fresh = install(&cfg, M, "cid", &ms_token("refresh-new", "user-7"), None).unwrap();
    assert_eq!((fresh.outcome, fresh.account.id.clone()), (Admission::Added, account_id(M, &ms_subject("user-7"))));
    assert_eq!(read_registry(&cfg, M).unwrap(), vec![other.account.id, fresh.account.id]);
}

#[test]
fn google_sign_in_uses_the_owners_client_and_commits_no_secret() {
    let root = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    // A real desktop secret, not the letters used in a check that looks for one.
    let prefix = format!("{}{}", "GOCSPX", "-");
    let secret_mark = regex::Regex::new(&format!(r"{prefix}[A-Za-z0-9_-]{{10,}}")).unwrap();
    let old_client = concat!("781568", "400878");
    let mut secrets = Vec::new();
    let mut old_ids = Vec::new();
    fn walk(dir: &std::path::Path, secret_mark: &regex::Regex, old_client: &str, secrets: &mut Vec<String>, old_ids: &mut Vec<String>) {
        let entries = match std::fs::read_dir(dir) {
            Ok(entries) => entries,
            Err(_) => return,
        };
        for entry in entries.flatten() {
            let path = entry.path();
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if name == "target" || name == ".git" {
                continue;
            }
            if path.is_dir() {
                walk(&path, secret_mark, old_client, secrets, old_ids);
                continue;
            }
            if path.ends_with("src/oauth/tests.rs") {
                continue;
            }
            let Ok(text) = std::fs::read_to_string(&path) else { continue };
            if secret_mark.is_match(&text) {
                secrets.push(path.display().to_string());
            }
            if text.contains(old_client) {
                old_ids.push(path.display().to_string());
            }
        }
    }
    walk(&root, &secret_mark, old_client, &mut secrets, &mut old_ids);
    assert!(secrets.is_empty(), "a Google client secret is committed: {secrets:?}");
    assert!(old_ids.is_empty(), "a Heron-owned Google client ID is still committed: {old_ids:?}");
    let script = std::fs::read_to_string(root.join("packaging/macos/build-local-with-oauth.sh")).unwrap();
    assert!(script.contains("HERON_GOOGLE_OAUTH_CLIENT_ID"));
    assert!(!script.contains("apps.googleusercontent.com"));
    assert!(!secret_mark.is_match(&script));
}

#[tokio::test]
async fn the_bare_subject_rule_holds_while_the_upgrade_is_still_pending() {
    let t = test_app().await;
    let app = &t.app;
    let cfg = app.cfg();
    // The old entries are there and nothing has migrated them yet: the registry is empty.
    plant_old_connection(app, M, "user-7");
    assert!(upgrade_pending(&cfg, M).unwrap());
    assert!(read_registry(&cfg, M).unwrap().is_empty());
    let before = entries(app);
    assert_eq!(install(&cfg, M, "cid", &ms_token("refresh-new", "user-7"), None).unwrap_err(), SignInError::LegacyIdentity);
    assert_eq!(entries(app), before, "a refused sign-in writes nothing");
    // The pending entry of another user doesn't stop this one.
    assert_eq!(install(&cfg, M, "cid", &ms_token("refresh-other", "user-8"), None).unwrap().outcome, Admission::Added);
}

#[tokio::test]
async fn what_the_owner_answered_to_an_invite_comes_with_it() {
    use crate::sources::{attendance, Attendance};
    let fake = Arc::new(FakeProvider::default());
    let google = |id: &str, organizer: Value, me: Value| json!({"id": id, "summary": id, "description": "x\nReply: going", "start": {"dateTime": "2030-01-01T10:00:00Z"}, "organizer": organizer, "attendees": [{"email": "sam@example.com", "responseStatus": "accepted"}, me]});
    let sam = json!({"email": "sam@example.com"});
    fake.api("g", GOOGLE_EVENTS, json!({"items": [
        google("own", json!({"self": true}), json!({"self": true, "responseStatus": "needsAction"})),
        google("open", sam.clone(), json!({"self": true, "responseStatus": "needsAction"})),
        google("maybe", sam.clone(), json!({"self": true, "responseStatus": "tentative"})),
        google("no", sam.clone(), json!({"self": true, "responseStatus": "declined"})),
        google("unsaid", sam, json!({"email": "kim@example.com"})),
    ]}));
    let microsoft = |id: &str, answer: &str| json!({"id": id, "subject": id, "start": {"dateTime": "2030-01-01T10:00:00.0000000", "timeZone": "UTC"}, "isOrganizer": answer == "organizer", "organizer": {"emailAddress": {"address": "sam@example.com"}}, "responseStatus": {"response": answer}});
    fake.api("m", "https://graph.microsoft.com/v1.0/me/calendarView", json!({"value": [
        microsoft("own", "organizer"), microsoft("open", "notResponded"), microsoft("maybe", "tentativelyAccepted"), microsoft("no", "declined"), microsoft("unsaid", "none"),
    ]}));
    let http = ProviderHttp::Fake(fake);
    let is = [Attendance::Going, Attendance::Invited, Attendance::Going, Attendance::Declined, Attendance::Unknown];
    let google = get_json(&http, "g", GOOGLE_EVENTS, &[]).await.unwrap();
    let graph = get_json(&http, "m", "https://graph.microsoft.com/v1.0/me/calendarView", &[]).await.unwrap();
    for events in [
        google["items"].as_array().unwrap().iter().map(calendar::google_record).collect::<Result<Vec<_>>>().unwrap(),
        graph["value"].as_array().unwrap().iter().map(calendar::microsoft_record).collect::<Result<Vec<_>>>().unwrap(),
    ] {
        assert_eq!(events.iter().map(|e| attendance(&e.body)).collect::<Vec<_>>(), is);
    }
}

#[test]
fn signed_out_messages_distinguish_invalid_grant_and_missing_secret() {
    let grant = super::signed_out_message_for(Provider::Google, Some("invalid_grant"));
    assert!(grant.contains("7 days"), "expected Testing-mode hint, got: {grant}");
    assert!(!grant.contains("client secret"), "got: {grant}");

    let secret = super::signed_out_message_for(Provider::Google, Some("client_secret_missing"));
    assert!(secret.contains("client secret"), "expected secret hint, got: {secret}");
    assert_ne!(grant, secret);
}
