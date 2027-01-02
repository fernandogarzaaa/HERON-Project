# Plugins and connected apps

The Plugins page, in the Mac app and in the browser app, does two things. It connects the services you
use, and it adds plugins: written ways of working for a kind of task, with the apps that suit them.
Every agent and team can use both.

On Mac, go to **Settings › Connections › Apps and services › Browse apps…**.
Browsing the catalog leaves accounts disconnected. Pick a service to review its
address and the steps to connect it. Check the region on the card before signing in.

| What you want to do | New choices |
|---|---|
| Plan work and review documents | Basecamp, Coda, Craft, Smartsheet (US), Lucid (read-only) |
| Find files | Egnyte, pCloud |
| Explore feedback, contacts and product data | Jotform, Dovetail, Brevo Contacts, Amplitude (US), Mixpanel (US) |
| Review development work | GitLab |
| Look up documentation | Amplitude Docs, Astro Docs, DigitalOcean Docs, Svelte Docs, Twilio Docs |

The five documentation services use public endpoints. They can receive the
question you send, even without a sign-in. Keep personal details out of
documentation searches. Smartsheet and Dovetail use keys. The other new account
connections start in your browser. Your provider can limit which tools you can use.

## Connecting an app

Pick an app and press Connect. Most open the service's own sign-in in your browser and come back by
themselves. A few ask for a key you make in the service. "Add by address" connects any service that
offers a remote MCP address over HTTPS, and Find an app also searches the public MCP registry.

An app that signs in through the browser counts as connected only after you signed in. Gmail and Google
Calendar can't be connected from this list: use **Settings › Connections › Google** instead.

*   **The sign-in stays in the keychain.** The token is sealed in the operating system's vault. It never
    reaches the model, a log, a settings file or the activity log. Linux has no vault HERON can use, so
    only apps without a sign-in can be connected there.
*   **You sign in at the app's own site.** If an app sends you to another site to sign in, HERON names
    that site and asks before anything opens. It refuses when the site belongs to a different app in its
    list, or when the parts of one sign-in are spread over different services. A saved sign-in or key is
    only ever sent to the address it was made for.
*   **A name is not proof.** An app you add by address cannot take the name of one in HERON's list, and
    its address is shown beside its name wherever you or an agent choose or approve it.
*   **Nothing loads until it is needed.** An agent sees one short tool, `open_connector`, that names
    your apps. An app's tools join the conversation only when an agent opens it.
    From then on they are described in full, and AXIOM does not leave them out.
*   **Names that look the same.** When two of an app's tools would get the same name, the second gets a
    few extra characters. A rule you set for one never covers the other.
*   **Everything asks first.** The question names the app, its address and the tool, and shows all that
    would be sent, short values first. You can also set any tool to Never.
*   **Look-ups without asking.** Apps in HERON's list where a look-up stays in your own account have a
    switch for this, off at first. It covers only the tools listed in
    `src/connect/lookups.rs`, each checked by hand, and only while the service also marks them as
    read-only. Any other tool still asks, and so does a look-up that contains a web address you did not
    give. The switch applies while you are talking with HERON or a team. Schedules, automations,
    shortcuts and pull request fixes still ask, and so does a conversation from your phone or a room.
    Linear and Netlify publish no list of tools, so they have no switch yet.
*   **Switching off counts at once.** An app you switch off or disconnect gets nothing more, not even a
    call that was already waiting for your approval.
*   **Changed tools.** HERON remembers the tools an app had when you connected it. If they change, the
    page says so, and every use asks until you have looked at them.
*   **Work HERON starts by itself** never uses connected apps.

Disconnect removes the app and its sign-in from HERON. To end HERON's access on the service's side as
well, remove it in the service's own settings.

## Checking a report in the browser

If a report needs a month, choose it in Plugins on your Mac. While the lookup resumes,
use **Refresh status** in the browser. This checks the existing report. Use **Check progress**
when it appears.

## Plugins

HERON comes with four: Meetings, Inbox and calendar, Research, and Product planning. You can add others
from a GitHub address, a folder or a zip file, in the format used by plugins for Claude.

*   **You see it all first.** Before anything is added, HERON shows every skill in full, the apps the
    plugin suggests, and what it left out. What is saved is the text you saw. A plugin from GitHub is
    held at one exact commit and never updates by itself. If a collection names one exact commit for a
    plugin, look in the collection again to find a newer one. Characters nobody can see are taken out, and
    the review says so.
*   **A plugin runs nothing.** Its programs, hooks and local servers are left out.
*   **A plugin connects nothing.** You connect each suggested app yourself, or don't.
*   **Its words are outside content.** When an agent loads a skill from a plugin HERON did not write,
    every action after it in that conversation asks.

## Where it lives

| Part | Place |
| --- | --- |
| Connected apps, list of services and look-ups, sign-in | `src/connect/`, `src/mcp/http.rs`, `src/mcp/oauth.rs` |
| Plugins | `src/plugins/` |
| API, for this computer only | `src/server/apps_api.rs`, `src/server/plugins_api.rs` |
| Mac app | `PluginsView.swift`, `PluginsStore.swift`, `Plugins.swift` |
| Saved state | `connections.json` in HERON's data folder (no secrets) and the installed plugins |

The tests use a stand-in service (`src/connect/mock.rs`) for the whole sign-in and every call. No real
service has been signed in to yet, so try each one before relying on it.
