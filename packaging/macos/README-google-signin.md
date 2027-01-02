# Signing in to Google (and later Microsoft) in Heron

This guide is for the person who owns this copy of Heron. It explains the few steps that happen outside Heron, on Google's and Microsoft's own websites. You don't need to write any code.

Heron can connect up to five Google accounts at once, such as a personal Gmail and a work Gmail. Each account shows as its own row in Heron's **Settings › Connections**, with its own **Disconnect** button.

Nothing in this guide is secret. Never paste a client secret, password or token into this file or anywhere in the repository. Heron does not ship a Google client ID. You create one in your own Google Cloud project.

## 0. Create your own Google client (do this once)

1. In Google Cloud, create a project you own, or open one you already own.
2. Enable the Gmail API and the Google Calendar API.
3. On the Google Auth Platform, create an OAuth client of type **Desktop**. Heron sends the browser back to `http://127.0.0.1` with a port it chooses and the path `/oauth/callback/google`.
4. Copy the client ID and the client secret. In Heron, open **Settings › Connections › Set up Google sign-in…**, paste both and choose **Save**. Heron keeps them in the Keychain. That is all the downloaded app needs; skip step 5.
5. Only if you build Heron yourself and want them built in: put the client ID in `HERON_GOOGLE_OAUTH_CLIENT_ID` before running `packaging/macos/build-local-with-oauth.sh`. The client ID is public. Do not commit it, and do not put it in CI.
   Put the client secret in the macOS Keychain as a generic password, service `heron-google-oauth-client-secret`, account `heron`, or in `HERON_GOOGLE_OAUTH_CLIENT_SECRET` for that one build. The build script reads it and does not print it. Never commit it, never paste it into this file, and never put it in CI.

Until you publish the client, Google keeps it in **Testing** mode. The steps below are for that client.

## 1. Let a new Gmail address sign in (do this once per address)

Your desktop client is in Google's **Testing** mode until you publish it. In Testing mode Google lets an address sign in only if it is on that project's list of test users. So each Gmail address needs to be added to that list once, before its first sign-in.

1. Open the Google Auth Platform's **Audience** page for the Google Cloud project that owns your desktop client:

   `https://console.cloud.google.com/auth/audience?project=<project-id>`

   Replace `<project-id>` with that project's ID. Sign in to the page as the owner of the project, not as the address you are adding. (Google's help pages sometimes link the same page under `console.developers.google.com`. Either works.)
2. Under **Test users**, choose **Add users**.
3. Type the Gmail address, then choose **Save**. The list can hold up to 100 addresses.
4. In Heron, open **Settings › Connections** and choose **Add another Google account** (or **Sign in with Google** if no Google account is connected yet).
5. In the browser window that opens, pick the account you just added and allow access.

When it works, a new row appears with that address and the words "Reading your email and calendar…".

If Google says access is blocked, the address is probably not on the test-user list yet. Go back to step 1 and check the spelling.

If the address is already in Heron, nothing new is added. Heron shows "‹address› is already in Heron. Heron renewed its sign-in." Nothing is lost.

## 2. The weekly sign-in

While your desktop client is in Testing mode, Google ends each account's access **seven days** after you allowed it. This is Google's rule, and it happens to every Google account in Heron, every week.

When it happens:

* The account's row shows **Signed out**, and Heron stops reading that account until you sign in again.
* Everything Heron already read and learned from that account stays.

To fix it:

1. Open **Settings › Connections**.
2. On the row that says **Signed out**, choose **Sign in again**.
3. The browser opens with the address already filled in. Finish signing in.

Heron then shows "Signed in again as ‹address›. Nothing Heron read from it was lost."

If you sign in with a different account by mistake, Heron refuses it and changes nothing. It shows "You signed in as a different account. Choose ‹address› in the account chooser." Choose **Sign in again** and pick the right account.

## 3. Work Gmail accounts (Google Workspace)

A work or school Gmail is run by an organisation's admin. The admin may block apps the organisation hasn't approved, or block apps that read mail. If so, Heron shows:

> Your organisation's Google admin doesn't allow Heron. An admin can mark Heron as trusted in the Google Admin console, under Security › Access and data control › API controls.

Only the organisation's admin can fix this. Send them these steps:

1. Open the **Google Admin console** (`admin.google.com`).
2. Go to **Security › Access and data control › API controls**.
3. Choose **Manage App Access**, then **Configure new app**.
4. Search for your desktop client's client ID, the value of `HERON_GOOGLE_OAUTH_CLIENT_ID` for this build. It ends in `.apps.googleusercontent.com`. A client ID is public. It is not a password. Do not send the client secret.
5. Choose **Trusted** and save.

While Heron's sign-in is in Testing mode, the work address must also be on the test-user list from section 1.

Sometimes Google stops on its own "access blocked" page and never comes back to Heron. Heron can't see that page, so while it waits it shows a reminder: the address may not be on the test-user list yet, or the organisation may not allow Heron. If Heron's wait runs out, check both.

A note on other apps: if you have connected other apps to Heron (through its MCP server), those apps can search every connected account, work mail included. Check that your employer allows this before adding a work account.

## 4. Disconnecting an account, and Heron's backups

**Disconnect** on an account's row signs Heron out of that one account and deletes the email, calendar events and facts Heron learned from it. Your other accounts stay connected.

Disconnect does **not** reach Heron's backup copies. Heron keeps copies of its database in the `~/.heron/backups/` folder, and those copies keep whatever they held when they were made, including mail from an account you have since disconnected. That includes the one-time `before-multi-account` copy described in section 5. Disconnect never removes them; they stay until you remove them yourself.

To also remove Heron's access on Google's side, remove Heron in that Google account's security settings.

## 5. The `before-multi-account` backup

The first time a version of Heron with several-accounts support starts, it makes one backup of the database before it changes anything. The file is in `~/.heron/backups/` and its name starts with `heron-before-multi-account-`.

Keep this copy only for going back to the older version of Heron (below). Don't use it for an ordinary restore: restoring it under the new version brings back old mail that isn't attached to any account. Heron keeps it readable, but it shows up only as leftover data, not under an account.

You can also make your own backup before you install the new version, with `heron backup`.

### Going back to the older version

Do these in order:

1. In the **new** version of Heron, choose **Disconnect** on each Google (and Microsoft) account. This removes each account's saved sign-in from the Keychain.
2. Run `heron restore` with the `heron-before-multi-account-…` file from `~/.heron/backups/`.
3. Install the older version, then sign in again there.

If you skip step 1, each account's saved sign-in stays in the Keychain, unused, until you disconnect it in a later new version. It does no harm.

## 6. Microsoft

Heron ships no Microsoft registration, so the Microsoft button stays off until you register an app of your own and enter its application (client) ID in **Settings › Connections › Set up Microsoft sign-in…**. Personal Outlook and Hotmail mail can come in today through **Use your Mac's Mail** instead.

This section says how to register one. Nobody has tried it with a real Microsoft account yet.

### Where to register

Microsoft calls a sign-in registration an **app registration**, and it lives in a **tenant** (an organisation's Microsoft directory, also called Entra). Since June 2024 every app must be registered in a tenant, so a personal Microsoft account has to create one first, for example by signing up for Azure. Azure's sign-up page says it charges nothing, but it asks for a credit or debit card to check who you are. The likely place is your work tenant, if your organisation lets its users register apps.

### Settings for one registration that serves both personal and work accounts

In the Microsoft Entra admin center, under **App registrations › New registration**:

* **Supported account types:** "Any Entra ID Tenant + Personal Microsoft accounts" (older pages say "Accounts in any organizational directory and personal Microsoft accounts"). Microsoft's code name for this is `AzureADandPersonalMicrosoftAccount`. Heron signs in through Microsoft's shared `/common` address, which needs this choice.
* **Platform:** "Mobile and desktop applications", with the redirect address `http://localhost/oauth/callback/microsoft`. Leave out the port number: Microsoft ignores the port for `localhost`, and Heron picks its own port each time.
* **Authentication:** turn on **Allow public client flows**. Don't create a client secret. Heron doesn't need one for Microsoft.
* **API permissions** (delegated, Microsoft Graph): `openid`, `offline_access`, `User.Read`, `Mail.Read` and `Calendars.Read` for Outlook mail. For Teams and the other apps, add those in the table of [Microsoft apps](../../docs/features/microsoft.md#what-you-can-connect) that you want to connect. Heron asks for the ones it needs at each sign-in, so this list mainly tells an administrator what to approve.

Then copy the **Application (client) ID** and enter it in Heron, as above. Or, to build it in, when you build Heron on your own Mac, put it in the `HERON_MICROSOFT_OAUTH_CLIENT_ID` environment variable before running `packaging/macos/build-local-with-oauth.sh`. Never commit it to the repository.

### Building one registration into a release

Releases carry none for now, so everyone enters their own. The same variable is the one switch to change that: set it when running `packaging/macos/developer-id.sh build`. An ID entered in Settings always comes before the built-in one. Before doing this for other people:

* Get the app [publisher verified](https://learn.microsoft.com/en-us/entra/identity-platform/publisher-verification-overview). Without it, most organizations make an administrator approve Heron first. It is free, but needs a verified Microsoft AI Cloud Partner Program account, a domain of your own set as the app's publisher domain (not `*.onmicrosoft.com`), and a registration made with a work or school account.
* Everyone then signs in through that one registration. Its owner answers for it, and if Microsoft blocks it, nobody can connect.

### If the registration is for one organisation only

A new registration accepts accounts from its own organisation only, unless you change the setting above. Then Microsoft refuses Heron's `/common` sign-in with code `AADSTS50194`, and Heron shows "Microsoft stopped the sign-in (code AADSTS50194)." The change that adds the Microsoft registration would also add a build setting naming that one organisation (for example `HERON_MICROSOFT_OAUTH_TENANT`). With it set, only that organisation's accounts can sign in, and personal Microsoft mail stays on **Use your Mac's Mail**.

### When an organisation blocks Heron

Apps registered with a personal account can't get Microsoft's "verified publisher" badge, and the badge also needs a Microsoft AI Cloud Partner Program ID. Some organisations allow only verified apps, or ask for extra approval. Then Heron shows "Your organisation needs an admin to approve Heron before this account can sign in (Microsoft code AADSTS…)."

In your own work tenant, an admin can approve Heron once for everyone: in the Entra admin center, open **Enterprise applications › Heron › Permissions** and grant admin consent.

### Changing the Microsoft registration later

Each Microsoft sign-in belongs to the registration it was made with. If Heron later switches to a different registration, every Microsoft account in Heron shows **Signed out**. Signing in again under the new registration adds each account as a **new** row. Then choose **Disconnect** on the old rows. This only happens once per change of registration.
