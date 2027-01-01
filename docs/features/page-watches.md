# Watching web pages

AI use runs on your own provider account. No credits are included.

Heron can keep an eye on a web page and act when something happens on it: tell you, or do a job you
set in advance. Ask in a message, for example "tell me when https://shop.example/lamp drops below $50",
or open **Schedules** in the Mac app and press **Watch a page…** (in the browser app, **Reminders** and
then **Web pages**). There, Heron first looks at the page and shows what it can read.

## What it can wait for

- Anything on the page changes, or only a line about certain words.
- The page says certain words, or stops saying them.
- The price is at or under an amount, drops, or changes at all.

When a page has several prices, you pick which one. Heron takes the page's own price tag when there is
one, and it never guesses between two prices.

You can type the amount with its currency, such as €50. If the page's price is in another currency,
Heron asks for the amount in that one.

## How a check works

- Heron looks every 15 minutes at most, and every hour unless you choose otherwise, while it is running.
  A site that asks for more time gets it.
- A check is plain code. It never uses the AI model, so watching costs nothing.
- One odd look is not news. Heron looks again two minutes later and only acts when both looks agree.
- When a page can't be read, for example because it moved or asks for a robot check, that is shown at the
  watch, and Heron tells you once after three failed checks in a row. It never counts as a change.
- Pause Heron, or turn a watch off, and its checks stop.

## What happens then

Leave the job empty and Heron only tells you. Otherwise it runs the job you wrote, with the AI model.

A web page is outside content. It can make the condition you set come true, and nothing more: what it
says never chooses what Heron does. Because the job has read the page, every step that changes or sends
something waits for your approval, whatever the watch or your other settings allow.

A watch runs its job at most ten times a day by itself. After that Heron only tells you, and **Run it
now** at the watch runs the job anyway. **Run now** on a paired iPhone looks at the page first, as it
does at the computer.

If Heron itself wants to watch an address you did not give it, it asks first.

A one-time watch records the change and switches off together. If a manual
check cannot be saved, the job does not start. Check your Inbox and try again.
A failed write to the run counter no longer looks like a daily limit.

## Limits

- Public pages only. Heron looks without your logins or cookies, and not at addresses inside your network.
- A page that is drawn entirely by scripts can't be watched yet. Heron says so when you set it up.
- At most 50 watches are on at a time. Of a very long page only the first part is watched.
- An address on the Never list, or a Never rule for reading web pages, can't be watched.

## API

| Request | What it does |
|---|---|
| `POST /api/page-watches/look` `{"url"}` | What Heron can read: `title`, `text`, `cut` and `prices`, each with the `pick` that names it. |
| `POST /api/page-watches` | Makes a watch from `url`, `when`, `price` (a `pick`), `every` (minutes), `once`, `prompt` and `name`. |
| `GET /api/schedules` | A page watch has a `page` object with its state. |
| `POST /api/schedules/{id}` `{"enabled"}`, `POST /api/schedules/{id}/run`, `DELETE /api/schedules/{id}` | Pause or resume, check now, remove. |

`when` is one of `{"kind":"changes","about":"…"}` (`about` is optional), `{"kind":"says","text":"…"}`,
`{"kind":"stops_saying","text":"…"}`, `{"kind":"price_at_most","amount":50,"currency":"$"}`,
`{"kind":"price_drops"}` and `{"kind":"price_changes"}`.
