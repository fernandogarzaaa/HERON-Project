# Heron on your iPhone

The app is a window onto the Heron on your computer. The work, your accounts and your files stay there.
On the phone you can:

- talk to Heron or one of your agents, and go on with a conversation you began on the computer,
- call Heron or an agent and talk,
- see who is working on what, and open it,
- give the computer a new job, which goes on after you close the app,
- answer what is waiting for you.

## The lake

Home is a lake. Heron and your agents stand in it as the 3D characters they have at the Mac, and each does only
what it is really doing: at work, waiting for you, or at rest. Tap one to see its job, talk to it or call it.

- **Catches.** When a job finishes, the one who did it brings it out of the water and it goes into the catch book.
  Only jobs that ran to their end count, and jobs from before are in the book without a show.
- **Outfits.** Hats are earned at counts of finished jobs. You can also describe a new look, see it, and then
  choose it. A look is the same at the Mac.
- Allowing or refusing something earns nothing, and a day without jobs loses nothing.
- Vibration can be switched off in Settings, and with Reduce Motion the lake is calm.

## Calls

Open someone on the lake and choose Call. Speech is turned into words on the iPhone, the words go to your
computer as any message does, and the answer is spoken in the voice that agent has at the Mac. When the computer
has no voice to send, the iPhone's own is used. You can interrupt by talking, and read along. The call ends when
the app goes to the background or after five quiet minutes. A question that needs your yes is shown on the call
and answered with a tap and Face ID, never by voice.

## Send to Heron

In any app, tap Share and choose Heron. Links, pictures, PDFs, text files and selected words can go along, up to six
at a time. Say what to do with it, or leave the box empty and Heron tells you what matters. The answer is in the app.

- All of it is marked as coming from outside, a link's address too, and what it says is never taken as your words.
  Heron asks you before it opens a link.
- Pictures are made smaller and lose the place and camera they were taken with. A PDF goes as its words, and a scan as
  pictures of its first four pages. This happens on the iPhone. Videos, recordings and Word files can't be sent this way.
- It goes to the computer the app shows. When that computer doesn't answer, "Send it later" keeps it on the iPhone,
  and it goes out when you open the app within three hours and the computer answers. What has waited longer is listed on
  the lake with Send and Remove, and is deleted after a week. Forgetting the computer deletes it at once.
- The share sheet reads the paired computers from a Keychain group that only it and the app are in. The key that signs
  a yes is not in that group.

## Point and ask

Tap the camera in the writing box and take a picture of a bill, a letter or an error, or choose a photo. "Explain
it" and "Deal with it" are one tap, or ask in your own words. The iPhone also reads the words in the picture and sends
them along, for agents whose model can't see.

## Which AI gets your words

What you write or say goes to your computer and from there to the AI service you set up. Before the first
message the app names that service and asks. Nothing is sent before you agree, and it asks again when a new
service is added. "Stop sending" in the app's Settings takes your yes back.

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

Apple takes notifications only from the holder of the app's push key, so they go through a relay. Heron seals each one with a key that only your phone has: the relay and Apple see that something was sent, when, and how long it was, and not what it says. Heron's own relay is `heron-relay.heronpro.workers.dev`. Name another with `push_relay` under `[server]`, or set it to `""` to send nothing. Nothing goes there until you allow notifications on a paired phone.

## What a phone may do

A phone's messages run under the phone ceiling in Settings › Permissions (ask unless you change it), never at
the Mac's own mode. In a conversation that began at the Mac they are held at ask whatever the ceiling is.

Every yes on the phone is for one call, once. "Always" and "for this conversation" are answered at the Mac, and
such an answer given there doesn't answer a question from a phone's own conversation.

- **From the start** a phone can allow a local note or a file in the working folder, when Heron read nothing from
  outside first. Everything else it can only refuse.
- **With Face ID** it can also allow commands, email, deletes, installs, publishing and later work, also after
  Heron read something from outside. You switch this on in the app, and then type the six numbers the iPhone shows
  in Settings, Phone, on the Mac. What a rule or a limit refuses stays refused, and anything the phone can't show in
  full (over 8,000 characters, or with hidden characters) is allowed at the Mac.

### Allowing with Face ID

The iPhone makes a key in its Secure Enclave that works only after Face ID and never leaves it. The six numbers
are taken from that key, this computer's certificate and the phone's id, so typing them at the Mac says that this
key is yours. They wait five minutes and take three tries.

For each question Heron draws up a card with the whole call: every argument, the folder, the file it would touch,
who asked, and a plain sentence for what came from outside and for what it deletes, installs or sends. The
iPhone shows that card and signs exactly its bytes. A card is for one call and one phone, is good once, for two
minutes, and not after a restart. Heron checks the call against the card again just before it runs. If anything
changed, nothing runs and the phone says "This changed. Look at it again."

Each signed yes is in the activity log with the phone's name and the card's SHA-256, and the Mac shows "Allowed
on your iPhone". A phone has 20 of them an hour. Five signatures that are not right switch it off. "Switch off
Face ID" in Settings, Phone does the same; to switch it on again, begin again on the iPhone.

Team chats can be read on the phone and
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
| `POST /api/phones/{id}/approving` | `{"digits": "123456"}` confirms the phone's key. `{"on": false}` switches it off. |

| Route, at the phone's door | What it does |
|---|---|
| `POST /api/phone/approve-key` | The phone's public key (`public`) and a signature made with it (`proof`). It then waits for its six numbers. |
| `POST /api/chat` | A message, as at the Mac. With the header `idempotency-key`, a message that is sent again is done once. Heron remembers the last 200 until it restarts. |
| `POST /api/approvals/ask-yes` | `{"kind": "live" or "parked", "id"}` gives the card to sign, as base64 of its JSON bytes. |
| `POST /api/approvals/yes` | `{"nonce", "signature"}`, over `heron-approve-v1`, a zero byte and the card's bytes. |

`tests/fixtures/phone_approval.json` holds one key, its six numbers and one signed card, for checking both sides.

## Build the app

`ios/Heron/Heron.xcodeproj` is the app and `ios/HeronPhone` its code. Open the project in Xcode and run it on a
simulator. For a real phone, put your team in `ios/Heron/Signing.local.xcconfig`, which git ignores:

```
DEVELOPMENT_TEAM = ABCDE12345
```

Before an upload to Apple, go through [app-review.md](../app-review.md).

The name people see is `APP_NAME` in `ios/Heron/Signing.xcconfig`.

Not there yet: choosing a voice and writing in team chats from the phone.
