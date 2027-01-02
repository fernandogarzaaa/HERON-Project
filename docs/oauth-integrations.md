# Google and Microsoft 365 connections (OAuth beta)

**Status: implementation under review, not a qualified provider integration.**

**Credential safety:** Google/Microsoft refresh tokens require the verified macOS Keychain or Windows Credential Manager backend. OAuth sign-in fails closed when that backend is unavailable; the legacy owner-only plaintext-file fallback is not permitted for new provider tokens. Linux sign-in is disabled until a verified Secret Service or encrypted vault is implemented. Existing legacy-file OAuth credentials must be disconnected and reconnected before they can be used. Live provider interoperability is still unqualified.
Native Slint Settings now includes Connect/Sync/Disconnect/Refresh account controls, while
onboarding also supports legacy IMAP and private ICS sources. Real Google/Microsoft app
registrations, browser consent tests, provider-specific errors and cross-platform runtime
smoke tests remain outstanding; do not present the connector as fully shipped.

## Architecture

The local API implements OAuth 2.0 authorization-code flow with PKCE (S256) for a **public desktop
client**. System-browser consent returns to a **loopback callback**. The callback accepts only
a one-time, ten-minute state created by the authenticated local API. The OAuth code, verifier,
access token and refresh token are never included in model tool schemas, UI JSON, or query-string
launch URLs. Google's token endpoint refuses a desktop client without its client secret, even with PKCE,
so the secret comes either from the build or from the owner's own Google app (see "Provider registration"
below). Either way it is sent only to Google's token endpoint, with the client ID it belongs to. A refresh token is kept through HERON's credential vault
(macOS Keychain / Windows Credential Manager; Linux sign-in is disabled). Disconnect first
deletes that provider's locally indexed records and associated source memories, then the token, so
a failed disconnect leaves the account listed and can be retried. Facts the user also stated are
kept, and facts the account had replaced come back.

HERON records which account signed in (the ID token's `sub`). If a connection stops working
(expired or revoked consent), **Reconnect** with the same account swaps the token and keeps the
account's data. Signing in with a different account requires Disconnect first.

Google permissions: Gmail read-only and Calendar read-only (plus email identity).
Teams, OneDrive, SharePoint, To Do and OneNote have a sign-in of their own: [Microsoft apps](features/microsoft.md).
Microsoft delegated permissions for mail: Mail.Read, Calendars.Read, User.Read, offline_access and openid.
These connectors do not send mail, alter events or modify a mailbox.

Google records use the sources `google_email` and `google_calendar`, and Microsoft records
use `microsoft_email` and `microsoft_calendar`. Legacy IMAP and ICS indexes remain separate.

**Calendar text never enters a prompt.** Anyone who can send the user an invitation writes event
titles, so neither the conversation's system prompt nor the proactive-suggestion prompt includes
calendar entries from any source (ICS, Google or Microsoft). The agent reads them on demand:
`upcoming_events` lists every connected calendar for the next 1–14 days, and `search_knowledge`
(source `calendar`) finds specific entries. Both results are outside content: from then on,
changes and anything sent out need the user's approval in every mode.
The source search API combines the provider-specific indexes when the model asks to look at
connected email or calendar data. Each sync imports up to 25 recent inbox messages and up to
50 calendar entries; recurring Google events are expanded by the provider API. Microsoft uses
the next 30 days of calendar entries. Sync repeats with HERON's existing background source
refresh loop, at most every 30 minutes.

**Known limits:** no paging beyond those limits; no calendar-write or email-send capabilities
by design; no offline reconsent handling beyond retry; not tested with live Google or Microsoft
accounts; no multi-account support per provider. The native Settings screen uses the same
authenticated local API as the developer handshake below.
Do not distribute production credentials in this repo.

## Provider registration (required before a live test)

Google: register an **OAuth desktop application** in Google Cloud, configure the consent
screen/scopes, enable the Gmail and Google Calendar APIs, and use its *client ID* and *client secret*. Google may require independent verification for distributing an app that requests
Gmail read-only scopes to general users.

Microsoft: register a **public desktop** application in Microsoft Entra, add the
Mobile and desktop application platform with the `http://localhost/oauth/callback/microsoft` loopback redirect (the OS-assigned port is ignored for matching),
allow public-client flows, and grant delegated `Mail.Read`, `Calendars.Read`, `User.Read`,
`offline_access` and `openid`. Some tenants require an administrator's consent.

Consult:
- https://developers.google.com/identity/protocols/oauth2/native-app
- https://developers.google.com/identity/protocols/oauth2/resources/loopback-migration
- https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow
- https://learn.microsoft.com/en-us/azure/active-directory/develop/scenario-desktop-app-registration


The owner supplies their own **public** Google and Microsoft desktop client IDs at compile time
using `HERON_GOOGLE_OAUTH_CLIENT_ID` and `HERON_MICROSOFT_OAUTH_CLIENT_ID`.
Heron does not ship a client ID. These values are not secrets, and they are not committed.
The public release has neither ID.
The owner enters their own in the Mac app under Settings › Connections › Set up Google sign-in or
Set up Microsoft sign-in (`PUT /api/oauth/{provider}/client`): a client ID and client secret for
Google, only an application (client) ID for Microsoft. They are kept only in the credential vault;
the API shows the ID and never the secret, and only Heron's own window on this
computer may change them. Until one is set up, the sign-in button stays off (`client_ready` is false).
Microsoft public clients use no secret. Google answers a Desktop-app client that leaves out
its `client_secret` with `invalid_request`, "client_secret is missing.", for a sign-in and for a
refresh alike, so a distributor who bundles an ID must also bundle
`HERON_GOOGLE_OAUTH_CLIENT_SECRET`. Google documents that secret as not confidential for installed apps
(its native-app guide: "the client cannot keep the client_secret confidential"), and lists it as optional
in the token and refresh requests, which its token endpoint does not follow. Heron sends the bundled secret only
to Google's token endpoint and only with the bundled client ID.

Google Drive file search uses its own, separate Google client and needs that client's secret too. It is entered with
the client ID, used for that one sign-in and not saved. A build that bundles `HERON_GOOGLE_DRIVE_CLIENT_ID` must also
bundle `HERON_GOOGLE_DRIVE_CLIENT_SECRET`.

A refresh token belongs to the client it was issued to. After the owner switches to another Google app,
accounts from the old one show Signed out, and Sign in again renews them under the new app with their data kept.

## Local API handshake (developer/QA)

Launch HERON bound to 127.0.0.1, take the printed server port and per-launch API
token (never share either externally). The example below uses placeholders.

```bash
HERON_URL='http://127.0.0.1:8080'
HERON_TOKEN='<per-launch-api-token>'
CLIENT_ID='<public-desktop-oauth-client-id>'

curl -fsS -X POST "$HERON_URL/api/oauth/google/start" \
  -H "x-heron-token: $HERON_TOKEN" -H 'content-type: application/json' \
  -d "{\"client_id\":\"$CLIENT_ID\"}"
```

The JSON `authorization_url` is opened in the user's system browser. Google redirects
to HERON's single-use local callback on consent. Microsoft is identical except
`/api/oauth/microsoft/start` and a Microsoft public client ID. Redirect errors are
reported in the browser without rendering the code or token.

```bash
curl -fsS "$HERON_URL/api/oauth" -H "x-heron-token: $HERON_TOKEN"
curl -fsS -X POST "$HERON_URL/api/oauth/google/sync" -H "x-heron-token: $HERON_TOKEN"
curl -fsS -X DELETE "$HERON_URL/api/oauth/google" -H "x-heron-token: $HERON_TOKEN"
```

The synchronous sync endpoint returns counts. The callback initiates a background
sync; a successful OAuth redirect does **not** prove the upstream API read worked.

## Release qualification

1. Run `cargo test --locked`, the full native desktop build, cross-platform CI and
   `oauth::tests` on the exact PR head.
2. Confirm a Google test user can consent, return to the callback, restart HERON,
   refresh the token, list inbox and calendar, search locally and disconnect.
3. Repeat with a personal Microsoft account and an Entra work account (subject to
   tenant policy). Test consent denial, expired/duplicate state, wrong provider,
   revoked refresh token, network timeout, tenant admin-consent rejection and stale
   sync racing with disconnect.
4. Test native Slint connect/disconnect/retry/status controls, credential
   setup, user-visible consent disclosure, empty/loading/error states and platform rendering.
5. Review model prompt-injection safeguards for untrusted mail/calendar entries,
   audit logs for redaction, and the local API trust boundary.
6. Only after passing live acceptance evidence should this be listed as a completed
   OAuth connector in the README or product release notes.
