# Crash reports

When Heron crashes, it can keep a small report of what went wrong. It is off until you turn it on:
in the Mac app under Settings › General › Crash reports, or in Terminal:

```sh
heron crash-reports on
heron crash-reports                # list them
heron crash-reports show <id>      # print one, exactly as it is
heron crash-reports delete <id>    # or: delete all
heron crash-reports off            # keeps the ones that are there
```

**Nothing is sent by itself.** You can look at a report, copy it, save it, delete it, or send it to the
people who make Heron: "Send report" in the Mac app, or `heron crash-reports send <id>`. Both show the whole
report first and send exactly that text, one report at a time. A Heron with no inbox to send to has no
"Send report".

## What happens to a report you send

It goes over HTTPS to a small inbox of Heron's own ([its source](../../packaging/crash-inbox/worker.js)). The
inbox keeps the text and the day it came, and deletes both after 90 days. It keeps no internet address and no
name. Cloudflare, which runs it, sees your internet address while the report passes, as any website does.

## What is in a report

A report is one JSON file in `~/.heron/crashes`, which only your account can read. It has these
fields and no others:

| Field | What it says |
|---|---|
| `what` | `panic` (an error inside Heron), `signal` (the system stopped it) or `exit_code` |
| `heron_version`, `build` | Which Heron |
| `os`, `os_version`, `cpu` | Which system and kind of processor |
| `when` | The hour, in UTC |
| `running_for` | Less than a minute, an hour or a day, or more than a day |
| `thread` | One of Heron's own thread names, or `other` |
| `place` | File, line and column in the source code, without the folders of the computer that built it |
| `message` | The error's words, only when they are fixed in the program |
| `functions` | Names of the functions that were running, without the runtime's own |
| `functions_note` | Why there are no function names |
| `number` | The signal or the exit code |

An error's words are left out when Heron put them together while it ran, because they could hold a
file name, a key or part of a chat. The report says so.

Heron keeps the newest 20 reports, for 30 days.

## Good to know

- The released program is built without function names, so its reports have none. `place` still says where it went wrong.
- A panic does not always end Heron: a failed job is reported to you and Heron goes on. It leaves a report too.
- A report of a signal or an exit code comes from the Mac app, which sees Heron's core end and tells the next one. In Terminal such a crash leaves no report.
- If the Mac app cannot start the core again, the report of that crash is lost when you quit the app.

## API

`GET /api/crash-reports`, `POST /api/crash-reports` `{enabled}`, `DELETE /api/crash-reports`,
`DELETE /api/crash-reports/{id}`, `POST /api/crash-reports/{id}/send` `{text}`, which sends only while the report still
reads as `text`. `POST /api/crash-reports/exit` `{kind, number}` is for the Mac app:
`kind` is `signal` or `exit_code`, and any other field or word is refused.
