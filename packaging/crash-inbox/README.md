# Heron's crash inbox

One small Cloudflare Worker with one table. A crash report gets here only when someone looks at it in Heron
and presses "Send report" ([how that works](../../docs/features/crash-reports.md)).

- `POST /v1/report` takes the report as Heron wrote it: the fields of `Report` in `src/crash_reports.rs`, 16 KB
  at most. A new field there has to be added to `worker.js` too, or the inbox refuses the report.
- It keeps the text and the day, and deletes them after 90 days. It keeps no internet address and no log.
- The same report sent twice is kept once. At most 500 new ones are kept in a day.
- No address gives a report back.

| Answer | Meaning |
| --- | --- |
| 200 | It is kept |
| 400, 413 | Not a crash report, or too long |
| 429 | More than 10 a minute from one connection |
| 503 | The day is full |

## Run it

It needs a Cloudflare account. The free plan is enough, and it stops instead of costing money.

```bash
cd packaging/crash-inbox
npx wrangler@4 deploy
npx wrangler@4 d1 migrations apply DB --remote
```

Then put its address in `INBOX` in `src/crash_reports.rs`. Without it, Heron shows no "Send report".

## Read the reports

In Cloudflare's dashboard under D1, or here:

```bash
npx wrangler@4 d1 execute DB --remote --command "SELECT COUNT(*) AS times, heron_version, what, place, MAX(day) AS last FROM reports GROUP BY 2, 3, 4 ORDER BY 1 DESC"
```

## Try it on your own computer

```bash
npm ci --ignore-scripts
npm test
node local.mjs 8789
HERON_CRASH_INBOX=http://127.0.0.1:8789 heron crash-reports send <id>
```
