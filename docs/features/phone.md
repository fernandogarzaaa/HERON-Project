# Heron on your iPhone

The app is a window onto the Heron on your computer. The work, your accounts and your files stay there.
On the phone you can:

- talk to Heron or one of your agents, and go on with a conversation you began on the computer,
- see who is working on what, and open it,
- give the computer a new job, which goes on after you close the app,
- answer what is waiting for you.

## Pair a phone

1. On the Mac, open Settings, then Phone, and choose "Pair a phone".
2. Open Heron on the iPhone and scan the code. "Paste" takes the copied code instead.

The code works once, for five minutes. The phone gets a key of its own, kept in its Keychain. Heron keeps
only that key's SHA-256. Up to ten phones can be paired, and one phone can be paired with several computers.
"Remove" in the same place ends a phone's key at once, also for a reply it is reading.

"Look around first" shows the app with made-up data and no computer.

### A Heron without the Mac app

On a server, `heron phone pair` shows the code in the terminal while `heron serve` runs. `heron phone` lists the phones and `heron phone remove <name>` removes one. Tell the phone where the server is with `phone_host` in `config.toml`, and let port 7879 through:

```toml
[server]
phone_host = "heron.example.com"
```

## Away from home

At home the phone finds the Mac on your own network. To reach it from anywhere, install Tailscale on both and
sign in with the same account, then open Heron on the phone once at home so it learns the new address. The
Mac must be awake with Heron open.

## Notifications

The phone is told when Heron waits for your answer, when a job you gave from the phone is done, and what Heron would also notify you about at the Mac. A question answered at the Mac within 15 seconds is not sent. During quiet hours (`quiet_hours`) ordinary news arrives without a sound; questions and urgent news still sound.

Apple takes notifications only from the holder of the app's push key, so they go through a relay. Heron seals each one with a key that only your phone has: the relay and Apple see that something was sent, when, and how long it was, and not what it says. Name the relay with `push_relay` under `[server]`. Nothing is sent without one, and there is no public one yet.

## What a phone may do

A phone's messages run under the phone ceiling in Settings › Permissions (ask unless you change it), never at
the Mac's own mode. In a conversation that began at the Mac they are held at ask whatever the ceiling is.

Saying yes asks for Face ID, Touch ID or your passcode. From the phone you can allow, once, a local note or a
file in the working folder, and only when Heron read nothing from outside first. Commands, email and everything
else are allowed at the Mac; on the phone you can only refuse them. Team chats can be read on the phone and
written to at the Mac. A phone can't change settings, rules, agents or schedules.

## How it connects

Phones come in by a door of their own: a second listener (port 7879 unless it is taken, then always the same
one) that serves only what is listed in `router` in `src/server/phones.rs`. It is open only while a phone is
paired or a code is waiting. It speaks only HTTPS, with the certificate in `~/.heron/tls/` or your own
(`tls_cert`, `tls_key`), and the phone accepts only the certificate whose fingerprint was in the code. If that
certificate changes, pair again. `[server] bind` is not needed and stays as it is.

| Route, at the Mac | What it does |
|---|---|
| `GET /api/phones` | The paired phones, this computer's addresses, and why the door is closed if it can't open. |
| `POST /api/phones/pair` | A new code: `{"link": "heron://pair?...", "until": <seconds>}`. |
| `DELETE /api/phones/pair` | Ends the code. |
| `DELETE /api/phones/{id}` | Removes a phone. |

## Build the app

`ios/Heron/Heron.xcodeproj` is the app and `ios/HeronPhone` its code. Open the project in Xcode and run it on a
simulator. For a real phone, put your team in `ios/Heron/Signing.local.xcconfig`, which git ignores:

```
DEVELOPMENT_TEAM = ABCDE12345
```

Not there yet: voice calls, the 3D characters, and team chats from the phone.
