use super::*;

const API: &str = "/files/cloud";
const MICROSOFT: &str = "11111111-2222-4333-8444-000000000000";
const GOOGLE: &str = "123456789-example.apps.googleusercontent.com";
const GRAPH: &str = "https://graph.microsoft.com/v1.0/me/drive/root/search(q='Q4')?%24select=id%2Cname%2ClastModifiedDateTime%2Cfolder%2Cdeleted%2CremoteItem&%24top=20";
const GRAPH_ITEM: &str = "https://graph.microsoft.com/v1.0/me/drive/items/A1?%24select=id%2CwebUrl%2Cdeleted%2CremoteItem";
const DRIVE: &str = "https://www.googleapis.com/drive/v3/files?q=trashed+%3D+false+and+name+contains+%27Q4%27&spaces=drive&corpora=allDrives&includeItemsFromAllDrives=true&supportsAllDrives=true&fields=nextPageToken%2CincompleteSearch%2Cfiles%28id%2Cname%2CmodifiedTime%2CmimeType%2Ctrashed%29&pageSize=20";
const DRIVE_ITEM: &str = "https://www.googleapis.com/drive/v3/files/B2?fields=id%2CwebViewLink%2Ctrashed&supportsAllDrives=true";
const DRIVE_SCOPE: &str = "openid email https://www.googleapis.com/auth/drive.metadata.readonly";

fn registration(provider: Provider) -> Value {
    let id = if provider == Provider::Microsoft { MICROSOFT } else { GOOGLE };
    let mut begin = json!({"action":"begin", "provider":provider.name(), "client_id":id, "consent":true});
    if provider == Provider::Google {
        begin["client_secret"] = json!("made-up-secret");
    }
    begin
}

fn grant(provider: Provider) -> Value {
    let (client, scopes) = match provider {
        Provider::Microsoft => (MICROSOFT, "openid email Files.Read"),
        Provider::Google => (GOOGLE, DRIVE_SCOPE),
    };
    let mut token = provider_token(provider, client, "file-only", "chosen-user", Some("demo@example.test"));
    token["scope"] = json!(scopes);
    token["expires_in"] = json!(3600);
    token["token_type"] = json!("Bearer");
    token
}

async fn begin(h: &Harness, provider: Provider) -> (String, HashMap<String, String>) {
    let response = h.send("POST", API, registration(provider)).await;
    assert_eq!(response.header("cache-control"), Some("no-store"));
    let started = response.json().await;
    assert_eq!(started["status"], "authorize", "{started}");
    let query = query_of(started["url"].as_str().unwrap());
    (started["session"].as_str().unwrap().to_owned(), query)
}

async fn finish(h: &Harness, provider: Provider, state: &str) -> u16 {
    let path = format!("/oauth/callback/files/{}?state={state}&code=fixture-code", provider.name());
    let response = h.send_raw("GET", &path).await;
    assert_eq!(response.header("cache-control"), Some("no-store"));
    assert_eq!(response.header("referrer-policy"), Some("no-referrer"));
    let status = response.status;
    let text = response.text().await;
    for private in [state, "fixture-code", "file-only", "example.test"] {
        assert!(!text.contains(private));
    }
    status
}

async fn ready(h: &Harness, fake: &FakeProvider, provider: Provider) -> String {
    let (session, args) = begin(h, provider).await;
    fake.token("fixture-code", 200, grant(provider));
    assert_eq!(finish(h, provider, &args["state"]).await, 200);
    let status = h.json("POST", API, json!({"action":"status","session":session})).await;
    assert_eq!(status["status"], "ready");
    assert_eq!(status["label"], "demo@example.test");
    assert!(matches!(status["expires_in"].as_u64(), Some(1..=1800)));
    assert_eq!(keys(&status), ["expires_in", "label", "status"]);
    session
}

fn search(session: &str, revision: u64) -> Value {
    json!({"action":"search","session":session,"revision":revision,"query":"Q4"})
}

fn failed(reason: &str) -> Value {
    json!({"status":"failed", "reason":reason})
}

#[tokio::test]
async fn only_the_native_owner_may_start_and_client_ids_must_be_separate() {
    let (h, fake) = oauth_harness().await;
    let begin = registration(Provider::Microsoft);
    assert_eq!(h.send_with_token("POST", API, begin.clone(), None).await.status, 401);
    assert_eq!(h.send("GET", API, Value::Null).await.status, 405);
    for header in ["origin: http://127.0.0.1:8080", "sec-fetch-site: same-origin"] {
        let headers = format!("x-heron-token: test-token\r\n{header}\r\n");
        assert_eq!(h.request("POST", "/api/files/cloud", begin.clone(), &headers).await.status, 403);
    }
    let remote = harness_with_http(scripted(vec![]), true, |cfg| cfg.server.bind = "0.0.0.0".into(), ProviderHttp::Fake(fake.clone())).await;
    assert_eq!(remote.send("POST", API, begin.clone()).await.status, 403);
    let mut attempt = begin.clone();
    attempt["consent"] = json!(false);
    assert_eq!(h.json("POST", API, attempt).await, failed("consent"));
    for invalid in ["not-a-desktop-id", "https://example.test", "00000000-0000-0000-0000-000000000000"] {
        let mut unregistered = begin.clone();
        unregistered["client_id"] = json!(invalid);
        assert_eq!(h.json("POST", API, unregistered).await, failed("registration"));
    }
    for secret in ["", "two words"] {
        let mut without = registration(Provider::Google);
        without["client_secret"] = json!(secret);
        assert_eq!(h.json("POST", API, without).await, failed("registration"), "Google would refuse it after the consent page");
    }
    let mut extra = begin.clone();
    extra["scope"] = json!("private-argument");
    let response = h.send("POST", API, extra).await;
    assert_eq!(response.status, 400);
    assert!(!response.text().await.contains("private-argument"));
    let cfg = h.app.cfg();
    crate::oauth::set_test_bundled_client_id(&cfg, Provider::Microsoft, Some(MICROSOFT));
    assert_eq!(h.json("POST", API, begin).await, failed("registration"));
    let mail = add_account(&h, Provider::Google, GOOGLE, "owner", "mail-only", None);
    let saved = crate::oauth::read_record(&cfg, &mail).unwrap();
    assert_eq!(h.json("POST", API, registration(Provider::Google)).await, failed("registration"));
    assert_eq!(crate::oauth::read_record(&cfg, &mail).unwrap(), saved);
    // An account that was listed and never saved: which registration it uses is not known.
    cfg.delete_vault_only_secret(&mail.record_key()).unwrap();
    assert_eq!(h.json("POST", API, registration(Provider::Google)).await, failed("unfinished_account"));
    assert_eq!(fake.token_request_count(), 0);
}

#[tokio::test]
async fn consent_is_one_time_pkce_only_and_never_installs_or_syncs_a_mail_account() {
    let (h, fake) = oauth_harness().await;
    for provider in Provider::ALL {
        let (session, args) = begin(&h, provider).await;
        assert_eq!(args["scope"], if provider == Provider::Google { DRIVE_SCOPE } else { "openid email Files.Read" });
        assert!(args["prompt"].contains("consent"));
        assert!(!args.contains_key("login_hint"));
        assert_ne!(args.get("access_type").map(String::as_str), Some("offline"));
        assert_eq!(args["code_challenge_method"], "S256");
        assert_eq!(args["code_challenge"].len(), 43);
        let host = if provider == Provider::Google { "127.0.0.1" } else { "localhost" };
        assert_eq!(args["redirect_uri"], format!("http://{host}:8080/oauth/callback/files/{}", provider.name()));
        let other = if provider == Provider::Google { Provider::Microsoft } else { Provider::Google };
        assert_eq!(finish(&h, other, &args["state"]).await, 400);
        assert_eq!(finish(&h, provider, "invalid-state").await, 400);
        let waiting = h.json("POST", API, json!({"action":"status","session":session})).await;
        assert_eq!(waiting, json!({"status":"waiting"}));
        assert_eq!(h.json("POST", API, search(&session, 1)).await, failed("consent"));
        fake.token("fixture-code", 200, grant(provider));
        assert_eq!(finish(&h, provider, &args["state"]).await, 200);
        assert_eq!(finish(&h, provider, &args["state"]).await, 400);
        let sent = fake.token_requests.lock().unwrap().last().unwrap().clone();
        assert_eq!(sent["grant_type"], "authorization_code");
        assert_eq!(sent["redirect_uri"], args["redirect_uri"]);
        assert_eq!(sent.get("client_secret").map(String::as_str), (provider == Provider::Google).then_some("made-up-secret"));
        assert!(!sent.contains_key("refresh_token") && !args.values().any(|v| v.contains("made-up-secret")));
        assert!(!sent["code_verifier"].is_empty());
        assert!(crate::oauth::read_registry(&h.app.cfg(), provider).unwrap().is_empty());
        assert_eq!(h.app.store.knowledge_count(provider.mail_base()), 0);
        assert_eq!(h.app.store.knowledge_count(provider.calendar_base()), 0);
        assert_eq!(h.json("POST", API, json!({"action":"disconnect","session":session})).await["status"], "closed");
        assert_eq!(h.json("POST", API, search(&session, 3)).await, failed("expired"));
    }
    assert_eq!(fake.token_request_count(), 2);
}

#[tokio::test]
async fn missing_or_excessive_permissions_wrong_identity_and_expired_tokens_fail_privately() {
    let (h, fake) = oauth_harness().await;
    for (provider, field, value, reason) in [
        (Provider::Microsoft, "scope", Value::Null, "permission"),
        (Provider::Microsoft, "scope", json!("openid Files.Read.All"), "permission"),
        (Provider::Microsoft, "scope", json!("Files.Read Mail.Read"), "permission"),
        (Provider::Google, "scope", json!(format!("{DRIVE_SCOPE} https://www.googleapis.com/auth/drive")), "permission"),
        (Provider::Google, "id_token", grant(Provider::Microsoft)["id_token"].clone(), "permission"),
        (Provider::Microsoft, "expires_in", json!(0), "expired"),
        (Provider::Google, "token_type", json!("other"), "provider"),
    ] {
        let (session, args) = begin(&h, provider).await;
        let mut token = grant(provider);
        token[field] = value;
        fake.token("fixture-code", 200, token);
        assert_eq!(finish(&h, provider, &args["state"]).await, 400);
        assert_eq!(h.json("POST", API, json!({"action":"status","session":session})).await, failed(reason));
        assert_eq!(h.json("POST", API, search(&session, 1)).await, failed("consent"));
    }
    let (session, args) = begin(&h, Provider::Google).await;
    let path = format!("/oauth/callback/files/google?error=access_denied&error_description=private-details&state={}", args["state"]);
    let denied = h.send_raw("GET", &path).await;
    assert_eq!(denied.status, 400);
    assert!(!denied.text().await.contains("private-details"));
    assert_eq!(h.json("POST", API, json!({"action":"status","session":session})).await, failed("permission"));
}

#[tokio::test]
async fn one_drive_metadata_and_pagination_are_private_and_only_current_results_can_open() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Microsoft).await;
    let next = format!("{GRAPH}&%24skipToken=opaque-page");
    fake.api("access-file-only", GRAPH, json!({
        "value":[{"id":"A1","name":"Q4.pdf","lastModifiedDateTime":"2025-01-01T00:00:00Z",
            "description":"hidden-content","webUrl":"https://untrusted.test","@microsoft.graph.downloadUrl":"hidden-download"}],
        "@odata.nextLink":next
    }));
    let page = h.json("POST", API, search(&session, 1)).await;
    let handle = page["files"][0]["id"].as_str().unwrap();
    assert_ne!(handle, "A1");
    assert_eq!(page["files"], json!([{"id":handle,"name":"Q4.pdf","modified":1735689600,"folder":false}]));
    assert!(!page.to_string().contains("opaque-page"));
    let more = |revision: u64| json!({"action":"more","session":session,"cursor":page["cursor"],"revision":revision});
    fake.api("access-file-only", &next, json!({"value":[{"id":"A1","name":"Q4.pdf"},{"id":"A2","name":"Q4 folder","folder":{}}]}));
    let second = h.json("POST", API, more(2)).await;
    assert_eq!(second["files"].as_array().unwrap().len(), 1);
    assert_eq!(second["files"][0]["folder"], true);
    assert_eq!(h.json("POST", API, more(3)).await, failed("restart_search"));
    let open = |revision: u64, item: &str| json!({"action":"open", "item":item, "session":session,"revision":revision});
    assert_eq!(h.json("POST", API, open(4, "A1")).await, failed("unavailable"));
    let link = "https://example-my.sharepoint.com/personal/account/Documents/Q4.pdf";
    fake.api("access-file-only", GRAPH_ITEM, json!({"id":"A1","webUrl":link}));
    assert_eq!(h.json("POST", API, open(5, handle)).await, json!({"status":"original","url":link}));
    fake.api("access-file-only", GRAPH_ITEM, json!({"id":"different","webUrl":link}));
    assert_eq!(h.json("POST", API, open(6, handle)).await, failed("unavailable"));
    fake.api("access-file-only", GRAPH, json!({"value":[],"@odata.nextLink":"https://attacker.invalid?secret"}));
    let empty = h.json("POST", API, search(&session, 7)).await;
    assert_eq!(empty, json!({"status":"page","files":[],"incomplete":true,"cursor":null}));
    assert_eq!(h.json("POST", API, open(8, handle)).await, failed("unavailable"));
    assert_eq!(h.app.store.knowledge_count("documents"), 0);
    assert!(h.app.store.last_conversation().is_none());
}

#[tokio::test]
async fn google_name_search_supports_docs_discards_expired_cursors_and_clears_revoked_access() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Google).await;
    let listing = json!({"files":[{"id":"B2","name":"Q4 plan","mimeType":"application/vnd.google-apps.document"},
                          {"id":"X","name":"Removed","trashed":true}],"nextPageToken":"cursor/all?","incompleteSearch":true});
    fake.api("access-file-only", DRIVE, listing);
    let page = h.json("POST", API, search(&session, 1)).await;
    assert_eq!(page["files"].as_array().unwrap().len(), 1);
    assert_eq!(page["files"][0]["name"], "Q4 plan");
    assert_eq!(page["incomplete"], true);
    assert!(!page.to_string().contains("cursor/all?"));
    let open = |revision: u64| json!({"action":"open","item":page["files"][0]["id"],"session":session,"revision":revision});
    let url = "https://docs.google.com/document/d/B2/edit?usp=drivesdk";
    fake.api("access-file-only", DRIVE_ITEM, json!({"id":"B2","trashed":false,"webViewLink":url}));
    assert_eq!(h.json("POST", API, open(2)).await, json!({"status":"original","url":url}));
    let next = format!("{DRIVE}&pageToken=cursor%2Fall%3F");
    fake.api_status("access-file-only", &next, 410, json!({"error":"private-token"}));
    let more = |revision: u64| json!({"action":"more","session":session,"cursor":page["cursor"],"revision":revision});
    assert_eq!(h.json("POST", API, more(3)).await, failed("restart_search"));
    fake.api("access-file-only", &next, json!({"files":[]}));
    assert_eq!(h.json("POST", API, more(4)).await, failed("restart_search"));
    let google = |reason: &str| json!({"error":{"code":403,"errors":[{"reason":reason}],"status":"PERMISSION_DENIED"}});
    for (revision, body, reason) in [
        (5, google("userRateLimitExceeded"), "throttled"),
        (6, google("insufficientFilePermissions"), "unavailable"),
        (7, json!({"error":{"code":"accessDenied"}}), "unavailable"),
        (8, Value::Null, "unavailable"),
        (9, google("insufficientPermissions"), "permission"),
        (10, Value::Null, "expired"),
    ] {
        fake.api_status("access-file-only", DRIVE_ITEM, 403, body);
        assert_eq!(h.json("POST", API, open(revision)).await, failed(reason), "{revision}");
    }
}

#[tokio::test]
async fn a_search_that_is_refused_ends_the_session_unless_it_was_only_too_often() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Google).await;
    for (revision, reason, told) in [(1, "userRateLimitExceeded", "throttled"), (2, "accessNotConfigured", "permission"), (3, "forbidden", "expired")] {
        fake.api_status("access-file-only", DRIVE, 403, json!({"error":{"code":403,"errors":[{"reason":reason}]}}));
        assert_eq!(h.json("POST", API, search(&session, revision)).await, failed(told), "{reason}");
    }
}

#[tokio::test]
async fn google_shared_drive_pages_and_originals_keep_resource_keys_out_of_the_client() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Google).await;
    fake.api("access-file-only", DRIVE, json!({"files":[],"incompleteSearch":true,"nextPageToken":"more&shared"}));
    let first = h.json("POST", API, search(&session, 1)).await;
    assert_eq!(first["incomplete"], true);
    assert_eq!(first["files"], json!([]));
    let next = format!("{DRIVE}&pageToken=more%26shared");
    fake.api("access-file-only", &next, json!({"files":[{
        "id":"B2", "name":"Q4", "mimeType":"application/vnd.google-apps.folder",
        "driveId":"unrequested", "resourceKey":"private-fixture", "webViewLink":"https://untrusted.test"
    }]}));
    let page = h.json("POST", API, json!({"action":"more","session":session,"cursor":first["cursor"],"revision":2})).await;
    let handle = page["files"][0]["id"].as_str().unwrap();
    assert_ne!(handle, "B2");
    assert_eq!(page["files"], json!([{"id":handle,"name":"Q4","folder":true,"modified":null}]));
    let open = |revision: usize| json!({"action":"open","item":handle,"session":session,"revision":revision});
    for (i, (link, expected)) in [
        ("https://drive.google.com/drive/folders/B2?resourcekey=private-fixture",
         "https://drive.google.com/drive/folders/B2"),
        ("https://drive.google.com/open?resourceKey=private-fixture&id=B2&usp=drivesdk",
         "https://drive.google.com/open?id=B2&usp=drivesdk"),
        ("https://docs.google.com/spreadsheets/d/B2/edit?usp=drivesdk&resource%4Bey=private-fixture",
         "https://docs.google.com/spreadsheets/d/B2/edit?usp=drivesdk"),
    ].iter().enumerate() {
        fake.api("access-file-only", DRIVE_ITEM, json!({"id":"B2","trashed":false,"webViewLink":link}));
        let result = h.json("POST", API, open(i + 3)).await;
        assert_eq!(result, json!({"status":"original","url":expected,"key_removed":true}));
    }
    assert!(h.app.store.last_conversation().is_none());
    assert_eq!(h.app.store.knowledge_count("documents"), 0);
}

#[tokio::test]
async fn google_resource_keys_cannot_change_the_selected_destination() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Google).await;
    fake.api("access-file-only", DRIVE, json!({"files":[{"id":"B2","name":"Q4"}]}));
    let page = h.json("POST", API, search(&session, 1)).await;
    for (i, link) in [
        "https://drive.google.com/file/d/different/view?resourcekey=fixture",
        "https://drive.google.com/open?resourcekey=fixture",
        "https://drive.google.com/open?id=B2&resourcekey=fixture&id=different",
        "https://drive.google.com/file/d/B2/view?resourcekey=fixture&resourceKey=other",
        "https://drive.google.com/file/d/B2/view?resourcekey=fixture&next=https://example.test",
        "https://drive.google.com/file/d/B2/view?resourcekey=fixture#fragment",
        "https://drive.google.com.example.test/file/d/B2/view?resourcekey=fixture",
    ].iter().enumerate() {
        fake.api("access-file-only", DRIVE_ITEM, json!({"id":"B2","trashed":false,"webViewLink":link}));
        let request = json!({"action":"open","item":page["files"][0]["id"],"session":session,"revision":i + 2});
        assert_eq!(h.json("POST", API, request).await, failed("unavailable"));
    }
}

#[tokio::test]
async fn interrupted_browser_exchange_stops_waiting_and_cannot_replace_a_retry() {
    let (h, fake) = oauth_harness().await;
    let (router, st) = crate::server::build(h.app.clone(), "test-token".into(), true,
        ProviderHttp::Fake(fake.clone()), crate::install::Installs::real());
    let h = serve_router(h.dir, h.app, router);
    let (session, args) = begin(&h, Provider::Google).await;
    let check = json!({"action":"status","session":session});
    let hold = fake.hold("fixture-code");
    let mut headers = HeaderMap::new();
    headers.insert(header::HOST, "127.0.0.1:8080".parse().unwrap());
    let query = format!("state={}&code=fixture-code", args["state"]);
    let mut callback = Box::pin(crate::server::cloud::callback(
        State(st), axum::extract::Path("google".into()), headers, axum::extract::RawQuery(Some(query)),
    ));
    tokio::select! {
        _ = &mut callback => panic!("the token exchange ended before the provider replied"),
        reached = tokio::time::timeout(Duration::from_secs(5), hold.reached.notified()) => reached.unwrap(),
    }
    assert_eq!(h.json("POST", API, check.clone()).await, json!({"status":"waiting"}));
    drop(callback);
    assert_eq!(h.json("POST", API, check).await, failed("cancelled"));
    assert_eq!(h.json("POST", API, search(&session, 1)).await, failed("consent"));
    let retry = ready(&h, &fake, Provider::Microsoft).await;
    assert_eq!(finish(&h, Provider::Google, &args["state"]).await, 400);
    assert_eq!(fake.token_request_count(), 2);
    fake.api("access-file-only", GRAPH, json!({"value":[]}));
    assert_eq!(h.json("POST", API, search(&retry, 1)).await["status"], "page");
}

#[tokio::test]
async fn stale_sign_ins_and_cancelled_reads_cannot_repopulate_a_new_session() {
    let (h, fake) = oauth_harness().await;
    let (old, args) = begin(&h, Provider::Google).await;
    fake.token("fixture-code", 200, grant(Provider::Google));
    let hold = fake.hold("fixture-code");
    let (late, replacement) = tokio::join!(
        finish(&h, Provider::Google, &args["state"]),
        async {
            tokio::time::timeout(Duration::from_secs(5), hold.reached.notified()).await.unwrap();
            ready(&h, &fake, Provider::Microsoft).await
        }
    );
    assert_eq!(late, 400);
    assert_eq!(h.json("POST", API, search(&old, 1)).await, failed("expired"));
    h.json("POST", API, json!({"action":"disconnect","session":old})).await;
    let hold = fake.hold("access-file-only");
    let (cancelled, _) = tokio::join!(
        h.json("POST", API, search(&replacement, 1)),
        async {
            tokio::time::timeout(Duration::from_secs(5), hold.reached.notified()).await.unwrap();
            h.json("POST", API, json!({"action":"cancel","session":replacement,"revision":1})).await
        }
    );
    assert_eq!(cancelled, failed("cancelled"));
    fake.api("access-file-only", GRAPH, json!({"value":[]}));
    assert_eq!(h.json("POST", API, search(&replacement, 2)).await["status"], "page");
    assert_eq!(h.json("POST", API, search(&replacement, 1)).await, failed("cancelled"));
    let hold = fake.hold("access-file-only");
    let (aborted, _) = tokio::join!(
        h.json("POST", API, search(&replacement, 3)),
        async {
            tokio::time::timeout(Duration::from_secs(5), hold.reached.notified()).await.unwrap();
            h.json("POST", API, json!({"action":"disconnect","session":replacement})).await
        }
    );
    assert_eq!(aborted, failed("cancelled"));
    assert_eq!(h.json("POST", API, search(&replacement, 4)).await, failed("expired"));
}

#[tokio::test]
async fn provider_errors_never_escape_or_trigger_an_automatic_retry() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Microsoft).await;
    for (revision, code, reason) in [(1, 429, "throttled"), (2, 503, "provider"), (3, 302, "provider"), (4, 401, "expired")] {
        fake.api_status("access-file-only", GRAPH, code, json!({"message":"private-detail"}));
        assert_eq!(h.json("POST", API, search(&session, revision)).await, failed(reason));
    }
    fake.api("access-file-only", GRAPH, json!({"value":[]}));
    assert_eq!(h.json("POST", API, search(&session, 5)).await, failed("expired"));
    assert_eq!(fake.token_request_count(), 1);
}

#[tokio::test]
async fn disallowed_browser_targets_and_untrusted_file_names_do_not_escape_the_provider() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Microsoft).await;
    fake.api("access-file-only", GRAPH, json!({"value":[
        {"id":"A1", "name":"Q4.docx"}, {"id":"../content", "name":"Unsafe"},
        {"id":"B2","name":"Hidden\u{202e}txt"}, {"id":"A3","name":"Deleted","deleted":{}},
        {"id":"A4","name":"Shared","remoteItem":{}}
    ]}));
    let page = h.json("POST", API, search(&session, 1)).await;
    assert_eq!(page["files"].as_array().unwrap().len(), 1);
    let open = |revision: usize| json!({"action":"open","session":session,"item":page["files"][0]["id"],"revision":revision});
    for (i, bad) in [
        "file:///private/Document",
        "https://onedrive.live.com.attacker.test/?id=A1",
        "https://onedrive.live.com/?id=A1&authkey=private",
        "https://onedrive.live.com/?id=someone-else",
        "https://onedrive.live.com/?id=A1&resid=someone-else",
        "https://onedrive.live.com/redir?resid=someone-else&resId=A1",
        "https://user@onedrive.live.com/?id=A1",
        "https://example-my.sharepoint.com/_layouts/15/redirect.aspx",
        "https://example-my.sharepoint.com/personal/user/Documents/test?url=https://example.test",
        "https://example-my.sharepoint.com:4443/personal/user/Documents/nope",
    ].iter().enumerate() {
        fake.api("access-file-only", GRAPH_ITEM, json!({"id":"A1","webUrl":bad}));
        assert_eq!(h.json("POST", API, open(i+2)).await, failed("unavailable"), "{bad}");
    }
    for (i, personal) in ["https://onedrive.live.com/?cid=abc&id=A1", "https://onedrive.live.com/redir?resid=A1"].iter().enumerate() {
        fake.api("access-file-only", GRAPH_ITEM, json!({"id":"A1","webUrl":personal}));
        assert_eq!(h.json("POST", API, open(i + 12)).await["url"], *personal);
    }
    let switched = ready(&h, &fake, Provider::Google).await;
    assert_eq!(h.json("POST", API, open(14)).await, failed("expired"));
    let mut stale = open(15);
    stale["session"] = json!(switched);
    assert_eq!(h.json("POST", API, stale).await, failed("unavailable"));
}

#[tokio::test]
async fn search_terms_are_escaped_and_no_larger_request_can_be_injected() {
    let (h, fake) = oauth_harness().await;
    let session = ready(&h, &fake, Provider::Google).await;
    let mut request = search(&session, 1);
    request["query"] = json!("O'Neil\\Docs");
    let expected = DRIVE.replace("Q4", "O%5C%27Neil%5C%5CDocs");
    fake.api("access-file-only", &expected, json!({"files":[]}));
    assert_eq!(h.json("POST", API, request).await["status"], "page");
    let session = ready(&h, &fake, Provider::Microsoft).await;
    let mut request = search(&session, 1);
    request["query"] = json!("O'Neil & ?/+");
    let expected = GRAPH.replace("Q4", "O%27%27Neil%20%26%20%3F%2F%2B");
    fake.api("access-file-only", &expected, json!({"value":[]}));
    assert_eq!(h.json("POST", API, request).await["status"], "page");
    for (i, bad) in [" ".to_owned(), "two\nlines".to_owned(), "a".repeat(161)].iter().enumerate() {
        let mut request = search(&session, i as u64 + 2);
        request["query"] = json!(bad);
        assert_eq!(h.json("POST", API, request).await, failed("invalid_query"));
    }
}
