# Heron's relay

One small Cloudflare Worker with two jobs that need a fixed place on the internet:

- **Connect** (`connect.js`): carries a phone's connection to its owner's computer when the phone is away
  from home. No port is opened and no other app is needed.
- **Notify** (`push.js`): hands notifications to Apple, which takes them only from the holder of the app's
  push key. That key cannot ship inside a Mac app.

It runs at `https://heron-relay.heronpro.workers.dev`.

## What it can see

It keeps nothing: no database, no request log (`observability` is off in `wrangler.jsonc`), no accounts.
It writes an error line without addresses when something fails.

- What it carries between phone and computer is the phone app's HTTPS. It ends at the computer, and the
  phone accepts only that computer's certificate, so the relay can cut the connection but not read or change it.
- Notifications are sealed by Heron and opened on the phone. A phone's push token comes back to the phone
  encrypted, as an "address" only the relay can open.
- While they pass, the relay and Cloudflare do see internet addresses, times and sizes. For each connected
  computer the relay holds, in memory, the hashes of its phones' keys and how much it used today. Cloudflare counts requests per internet
  connection or phone for a minute, to slow down abuse.

## Connect

| | |
| --- | --- |
| `GET /v1/host/{room}` | The computer's own WebSocket, open all day. `authorization: Bearer <secret>` |
| `GET /v1/host/{room}/{id}` | A second one for each phone connection, after `{"type":"open","id":...}` |
| `GET /v1/phone/{room}` | From the phone. `authorization: Bearer <key>` |

The secret and the keys are 32 bytes in base64url without padding. A room's name is
`base64url(SHA-256("heron-relay-room-v1" + secret))`, so only that computer can open it.

The computer says which phones may knock: `{"type":"phones","keys":[<SHA-256 of a key, in hex>, ...]}`,
11 at most. A phone left out of a later list is cut off at once. The phone waits for `{"type":"ready"}`,
then both sides send binary messages of 32 KB at most. After every 128 KB a side has taken, it says
`{"type":"got","bytes":N}`, and neither side has more than 1 MB on the way.

| Answer to a phone | Meaning |
| --- | --- |
| 101 | Wait for `ready` |
| 401 | This phone is not on the computer's list. Just after pairing the list can be a moment behind |
| 404 | The computer is not connected |
| 429 | Too many connections: 12 at once for a phone, or 300 new ones a minute from one address. `retry-after` says when to try again |
| 503 with `x-heron-relay: full` | Nothing more is carried before midnight UTC |

| Close code | Meaning |
| --- | --- |
| 4000 | The same computer connected again |
| 4001 | The phone was removed |
| 4002 | The other side is gone |
| 4003 | A message that is not allowed |
| 4004 | The connection carried 1 GB. Open a new one |
| 4005 | This computer used its share of the day |

One computer may use about a tenth of what the free plan gives everyone in a day (UTC): 10,000 seconds of
an awake room, or 200,000 messages, where a new connection counts as 20. At the end of it the relay tells the
computer `{"type":"full"}` and closes its phones' connections. A phone whose connection would reach the end
of it is refused. The count is kept with the computer's own
connection, so it starts again when the computer was gone for a moment with no phone connected. It keeps an
ordinary heavy user from using up everyone's day. It does not stop someone who opens many rooms on purpose.

The free plan itself stops for the day when all of it is used up, and never costs anything. Cloudflare then
answers in the relay's place, with a 429 that has no `retry-after`. The paid plan has no such stop: before
moving to it, set a billing alert.

A room sleeps while nothing is said, and a sleeping room costs nothing. Keep a connection alive with
WebSocket pings, never with messages, which wake it.

## Notify

`POST /v1/register`, from the phone:

| Field | |
| --- | --- |
| `token` | The phone's push token, in hex |
| `kind` | `alert` (default), `activity` for a Live Activity, or `call` |
| `sandbox` | `true` for a development build |
| `phone` | For `activity` and `call` only: this phone's own address for alerts |

Answers `{"address": "..."}`. The phone gives it to its Heron. An address works for 60 days, so the phone
registers again each time it is opened.

Before it gives an address, the relay sends the phone an empty notification that shows nothing. Apple takes
that only for a real phone with this app, so a made-up one gets 410 and no address.

`POST /v1/push`, from Heron:

| Field | |
| --- | --- |
| `address` | From `/v1/register` |
| `box` | The sealed message: base64 of nonce (12 bytes), AES-256-GCM ciphertext and tag. 2,800 characters at most |
| `urgent` | `true` to deliver at once. Calls always are |
| `collapse` | A later notification with the same value replaces the earlier one. Use a random value, not a name: Apple can read it |
| `expires` | When to stop trying, in seconds since 1970 |
| `timestamp`, `event`, `stale`, `dismiss` | For an activity only: when this was true (required), `update` or `end`, when it goes stale, and with `end`, when it leaves the Lock Screen |

| Answer | Meaning |
| --- | --- |
| 200 | Apple took it |
| 400 | A field is wrong, or the address is not from this relay |
| 410 | The phone is gone or the address is too old. Forget it |
| 429 | Slow down: 10 registrations or 60 notifications a minute from one connection, 30 notifications a minute to one phone |
| 502 | Apple could not be reached or refused the relay. Try again later |

The phone finds the box in `heron.box`, or in the activity's `content-state`. If it cannot open a
notification, it shows "Open Heron to see what's new."

The relay and Apple can see that a phone was sent something, when, and how long it was. The relay does
not check that a box is really encrypted; it checks only its form.

## Run it

It needs a Cloudflare account, and from Apple's developer site a push key (`.p8`), its key ID and the team ID.

```bash
cd packaging/relay
npx wrangler@4 deploy
npx wrangler@4 secret put APNS_KEY < AuthKey.p8
npx wrangler@4 secret put APNS_KEY_ID
npx wrangler@4 secret put APNS_TEAM_ID
openssl rand -base64 32 | npx wrangler@4 secret put ADDRESS_KEY
```

Changing `ADDRESS_KEY` makes every phone register again. `connect.js` needs none of these secrets.

To try it on your own computer, in Cloudflare's runtime:

```bash
npm ci --ignore-scripts
node --test push.test.mjs connect.test.mjs
node local.mjs 8788
```

With that running, `HERON_TEST_RELAY=http://127.0.0.1:8788 cargo test --lib through_the_relay` connects Heron to it.
