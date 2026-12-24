# Buying Heron

Heron is sold as Heron Pro: one purchase, for the Mac and iPhone apps. The shop is **not switched on yet**, and stays off until Apple has approved an iPhone version with this purchase, and a way to restore it, inside. Until it is, Heron is free and nothing described here holds anything back.

The name and the price are written once, at the top of `src/license.rs`. The license for the code is in [LICENSE](../LICENSE).

## What people get

- **Buying comes before the first job.** There is no trial. Opening Heron, setting it up and looking around is free, and people can ask for their money back for 30 days.
- **Until Heron is bought, new AI work waits.** That is new messages, scheduled jobs, teams and suggestions. The same holds after a refund. A reply that has started is finished, and a request that already waits for approval can still be answered.
- **Everything else stays open:** conversations, memory, files, search, settings, export, backup, undo and deletion. Scheduled jobs are not deleted. They say they are waiting, and run again once Heron is bought. Automations keep running the steps that need no AI.
- **Whoever used Heron before it was sold keeps it free.** Heron looks at the date of the oldest conversation, once, and remembers the answer.
- **Only the Mac app is sold.** Heron on Linux or Windows asks for nothing.

## Without a connection

Heron needs the shop once, to add the key. After that it asks every 14 days whether the purchase still stands. No answer changes nothing, for as long as it lasts, so a bought Heron keeps working if the shop closes.

A purchase ends only when the shop itself says it does not know it, or that it was turned off, and says so again at least 7 days later. If anything Heron saved about the purchase can't be read, it counts as allowed.

## What is sent

To the shop (Polar): the key, Heron's shop number, and a label such as "Mac added Dec 24, 2026". The name of the computer is not sent. Each question is listed in `heron egress`. The key is kept in Heron's database on this computer, and no screen shows more than its last four characters.

## In Terminal

```text
heron license             whether Heron is bought
heron license activate    add a key (it is asked for, so it stays out of the shell's history)
heron license remove      take the key off this computer, to use it on another
```

## For other parts of Heron

`GET /api/license` answers:

```json
{"state": "to_buy", "works": false, "message": "Heron Pro costs $50, once, …",
 "name": "Heron Pro", "price": "$50", "buy_url": "https://…", "test": false, "source": null, "key_hint": null}
```

`state` is `not_sold`, `early`, `to_buy`, `bought` or `ended`. Show `message` as it is. While the state is `not_sold`, show nothing.

A route that starts AI work answers `402` with `{"error": "<a sentence for the person>", "code": "license_needed"}` when it has to wait. In the event stream the `error` event has the same `code`.

Keep the price and the shop's address out of every text a paired phone can read: errors, notifications, inbox notes and schedule results. Apple does not allow them in the iPhone app. Only `message`, `price` and `buy_url` above carry them, and the phone must not show those.

A key is added with `POST /api/license/activate {"key": "…"}` and removed with `POST /api/license/remove`, both only from this computer. The iPhone app never asks for a key, because Apple does not allow it. A purchase made in the iPhone app is reported by the paired phone and saved with `license::apple_purchase`. No route calls that yet.

## Trying a purchase

A build made for development (`cargo run`) can use the shop's test site, where no money moves. A release build ignores these settings.

```bash
export HERON_TEST_SHOP=<organization id in the test site>
export HERON_TEST_SHOP_BENEFIT=<id of the license key benefit>
export HERON_TEST_SHOP_URL=<checkout link>
```

`HERON_TEST_SHOP_API` replaces the address of the test site, for a stand-in server.

## Before the shop is switched on

1. The owner opens the Polar account and accepts its terms.
2. A key for one product, limited to 3 computers, is tried on the test site from start to refund.
3. `LIVE` in `src/license.rs` gets the shop's public ids, the checkout link and `early_before`, the moment the first paid version comes out.
4. A lawyer has read [LICENSE](../LICENSE).
