# Heron's notification relay

Apple accepts notifications for the iPhone app only from the holder of its push key. That key cannot
ship inside a Mac app, so one small relay holds it for everyone.

It stores nothing. A phone's push token comes back to the phone encrypted, as an "address" only the
relay can open. The message is sealed by Heron and opened on the phone.

It is not running anywhere yet, and it has not been tried against Apple.

## Requests

`POST /v1/register`, from the phone:

| Field | |
| --- | --- |
| `token` | The phone's push token, in hex |
| `kind` | `alert` (default), `activity` for a Live Activity, or `call` |
| `sandbox` | `true` for a development build |

Answers `{"address": "..."}`. The phone gives it to its Heron.

`POST /v1/push`, from Heron:

| Field | |
| --- | --- |
| `address` | From `/v1/register` |
| `box` | The sealed message: base64 of nonce (12 bytes), AES-256-GCM ciphertext and tag. 2,800 characters at most |
| `urgent` | `true` to deliver at once. Calls always are |
| `collapse` | A later notification with the same value replaces the earlier one. Use a random value, not a name: Apple can read it |
| `expires` | When to stop trying, in seconds since 1970 |
| `timestamp`, `event`, `stale` | For an activity only: when this was true (required), `update` or `end`, and when it goes stale |

| Answer | Meaning |
| --- | --- |
| 200 | Apple took it |
| 400 | A field is wrong, or the address is not from this relay |
| 410 | The phone is gone. Forget the address |
| 429 | Slow down |
| 502 | Apple could not be reached or refused the relay. Try again later |

The phone finds the box in `heron.box`, or in the activity's `content-state`. If it cannot open a
notification, it shows "Open Heron to see what's new."

The relay and Apple can see that a phone was sent something, when, and how long it was. The relay does
not check that a box is really encrypted; it checks only its form.

## Run it

It needs a Cloudflare account, and from Apple's developer site a push key (`.p8`), its key ID and the team ID.

```bash
cd packaging/push-relay
npx wrangler secret put APNS_KEY        # the whole .p8 file
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_TEAM_ID
openssl rand -base64 32 | npx wrangler secret put ADDRESS_KEY
npx wrangler deploy
```

Changing `ADDRESS_KEY` makes every phone register again. Test with `node --test worker.test.mjs`.
