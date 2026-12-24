# Plugins and connected apps

The Plugins page, in the Mac app and in the browser app, does two things. It connects the services you
use, and it adds plugins: written ways of working for a kind of task, with the apps that suit them.
Every agent and team can use both.

## Connecting an app

Pick an app and press Connect. Most open the service's own sign-in in your browser and come back by
themselves. A few ask for a key you make in the service. "Add by address" connects any service that
offers a remote MCP address over HTTPS, and Find an app also searches the public MCP registry.

*   **The sign-in stays in the keychain.** The token is sealed in the operating system's vault. It never
    reaches the model, a log, a settings file or the activity log. Linux has no vault HERON can use, so
    only apps without a sign-in can be connected there.
*   **Nothing loads until it is needed.** An agent sees one short tool, `open_connector`, that names
    your apps. An app's tools join the conversation only when an agent opens it.
    From then on they are described in full, and AXIOM does not leave them out.
*   **Everything asks first.** You can also set any tool to Never.
*   **Look-ups without asking.** Apps in HERON's list where a look-up stays in your own account have a
    switch for this, off at first. It covers only tools the service marks as read-only. Sending or
    changing anything still asks. It applies while you are talking with HERON or a team. Schedules,
    automations and pull request fixes still ask, and so does a conversation from your phone or a room.
*   **Switching off counts at once.** An app you switch off or disconnect gets nothing more, not even a
    call that was already waiting for your approval.
*   **Changed tools.** HERON remembers the tools an app had when you connected it. If they change, the
    page says so, and every use asks until you have looked at them.
*   **Work HERON starts by itself** never uses connected apps.

Disconnect removes the app and its sign-in from HERON. To end HERON's access on the service's side as
well, remove it in the service's own settings.

## Plugins

HERON comes with four: Meetings, Inbox and calendar, Research, and Product planning. You can add others
from a GitHub address, a folder or a zip file, in the format used by plugins for Claude.

*   **You see it all first.** Before anything is added, HERON shows every skill in full, the apps the
    plugin suggests, and what it left out. What is saved is the text you saw. A plugin from GitHub is
    held at one exact commit and never updates by itself. If a collection names one exact commit for a
    plugin, look in the collection again to find a newer one.
*   **A plugin runs nothing.** Its programs, hooks and local servers are left out.
*   **A plugin connects nothing.** You connect each suggested app yourself, or don't.
*   **Its words are outside content.** When an agent loads a skill from a plugin HERON did not write,
    every action after it in that conversation asks.

## Where it lives

| Part | Place |
| --- | --- |
| Connected apps, list of services, sign-in | `src/connect/`, `src/mcp/http.rs`, `src/mcp/oauth.rs` |
| Plugins | `src/plugins/` |
| API, for this computer only | `src/server/apps_api.rs`, `src/server/plugins_api.rs` |
| Mac app | `PluginsView.swift`, `PluginsStore.swift`, `Plugins.swift` |
| Saved state | `connections.json` in HERON's data folder (no secrets) and the installed plugins |

The tests use a stand-in service (`src/connect/mock.rs`) for the whole sign-in and every call. No real
service has been signed in to yet, so try each one before relying on it.
