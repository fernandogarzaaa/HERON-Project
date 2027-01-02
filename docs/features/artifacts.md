# Artifacts

What your bots make for you is kept in Heron: a document, a tracker (a table you can fill in) or a page. Ask for one in
a conversation ("make a tracker for the repairs"), and it appears as a small card under the reply. If it was made for a
task, the card is on the task too.

## In the Mac app

- **Projects › Everything made** on the Mac, and **Artifacts** in the browser, shows everything as cards. Search by words, or show one kind.
- Click a card to read it. A document can be edited, and a tracker's cells, check boxes and rows can be changed in place;
  a tracker saves itself a moment after your last change.
- **Pin** keeps it at the top of that page.
- **Ask for a change** opens the conversation that made it, with the start of a message.
- **Version** lists earlier versions. Read one, or restore it. Restoring makes a new version, so nothing is lost.
- **Export** saves a document for Word, as PDF or as Markdown, a tracker for Excel or Numbers, and a page as a web page.
  Rename and Delete are in the same menu. Delete removes every version.

The browser app does not show artifacts yet.

## On the iPhone

The phone lists them as little pages: ask for one, tick it off, fill it in, keep it on the lake
([phone.md](phone.md)). It can read, change the content of a tracker or document, and pin. Renaming, earlier versions,
export and delete stay at the Mac. When one changes, the core sends `{"type": "artifact_changed", "id"}` to open apps.

## What bots can do

| Tool | What it does | Asks first |
|---|---|---|
| `create_artifact` | Keeps a new document, tracker or page | When the conversation has read outside content |
| `update_artifact` | Saves a new version over the one it read | Also when you made the current version |
| `read_artifact`, `list_artifacts` | Reads them | No |

A bot changes only the version it has read. If you changed it since, the bot has to read it again. Only ticking boxes or
picking from a tracker's choices doesn't count as you having made the version, so a bot can keep a list up to date without asking each time. The last 30 versions
by bots and the last 30 by you are kept apart, so a bot can't push yours out. What one run saves counts as one version,
and so do your own changes within ten minutes. A version you restore always stands alone.

## Pages, links and outside content

- A page is HTML and CSS that runs no code and loads nothing. Pictures have to be inside the page.
- A link in a document or a page is opened only after Heron shows you the site and the whole address.
- An artifact written after a bot read a web page, an email or another outside source carries the "Uses outside content"
  mark for good. A conversation that reads it is treated as having read outside content too.
- An exported file is an ordinary file. If the artifact used outside content, the save window says that the file won't
  show it. Check it before you share it or give it back to Heron.

Artifacts are stored in Heron's own database on this computer, with the same protection as your conversations.
Limits: 1,000 artifacts, 20 new ones in one run, 1,000 rows and 20 columns in a tracker, 256 MB in all.
