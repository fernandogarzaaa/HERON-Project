# Undo what Heron changed

Activity › Changes lists everything Heron changed, by day and by job, with **Undo** on what can be taken back. `heron changes` shows the same list in Terminal, and `heron changes --undo <number>` takes one back.

AI use runs on your own provider account. No credits are included.

## What can be taken back

| Change | Undo |
|---|---|
| Files Heron created or edited with its file tools, documents and slides | Puts back the version from just before |
| Tasks and reminders added, edited, finished or deleted | Puts the earlier one back. A reminder whose time has passed does not run late |
| A new memory | Removes it and brings back any entries it replaced |
| Skills, Heron's character, meeting notes | Puts the earlier text back |

## What can't, and says so on its row

- Anything sent or posted: email, messages, calendar invitations, changes in connected apps.
- Commands. Heron can't know everything a command did.
- What Heron did on a website or in another app.
- A memory updated in place. To correct it, open Memories and choose **Edit**.
- A forgotten memory. The Mac offers a separate **Undo** in Memories for five seconds after you choose **Forget**. If the core restarted, it can save the fact again but cannot recover the original dates and history.
- Changes brought in from a project copy. Use git in that project.
- Anything older than 30 days.

## Rules

- Undo never overwrites newer work. A change is only taken back while the thing is exactly as Heron left it. Otherwise the row says what is in the way, and there is no "undo anyway" here.
- If you save a file while Heron is writing to it, your version is not lost: Heron leaves the file alone, or keeps your version so Undo can bring it back.
- Two changes to one file go back newest first. **Undo all** on a job does that by itself, and lists anything it left alone.
- Undo first shows what would happen. Nothing changes until the second press.
- Only the owner can undo, on this computer. The model has no undo tool, and a paired phone can't call these routes.
- Deleting a task, a reminder, a saved call or a conversation yourself also deletes the earlier text kept for undoing it. The change stays in the list, without its text.
- Every undo is itself written to the activity log.

## How it works

Each call that changes something already has a row in the effect journal. While the call runs, the tool adds a small note beside that row saying how to reverse it (`src/changes/`), and the note is deleted with its row. Files reuse the checkpoints behind `/undo`. The note of a memory holds only a fingerprint of the text.

`GET /api/changes` takes `before`, `limit`, `run` and `undoable`. `GET /api/changes/{id}/preview` answers what an undo would do. `POST /api/changes/undo` takes `{"ids": [...]}` and answers each one with a reason when it was left alone. To open the timeline at one job, use `AppModel.showChanges(run:)` in the Mac app and `showChanges(run)` in the browser app.

A new tool that changes something needs a line in `src/changes/words.rs`: its kind and, when it can't be undone, why. Without one, its row says only that Heron can't take it back.
