# Ask my files

Pick folders, ask a question, and Heron answers from your own documents. Each thing it takes from a
file has a number. Open the number to read the passage, with the file and the page, slide, row or
heading it stands under.

**This Mac** in Settings saves a system profile. It can include your Mac account,
language, time zone, operating system, developer tools, up to 25 folder names and
your Git name and email if set. One saved profile says nothing about how many
files Heron has indexed. Check **Your files** for the folders you chose.

## Choose the scope on Mac

Open **Settings → Connections**. Each control has a different job.

| Control | What you can find |
| --- | --- |
| **This Mac** | One system profile with basic information about this Mac. |
| **Your files** | Documents you choose, with passages you can check in answers. |
| **Search across this Mac and connected accounts** | Accessible files and folders, synced data, saved chat summaries and AI sessions you allow. |

For wider search, turn on **Search across this Mac and connected accounts** and
review the confirmation. The search starts with accessible locations such as your
home folder, shared files, local drives and downloaded cloud files. The index
stays on this Mac. It can include file names, locations and text from supported
documents and source code. System and private app data, protected files, hidden
folders, network shares, unavailable drives and cloud-only items can be missing.
Heron respects macOS permissions. This control grants no permission to edit files.

Use **Coverage and sources** to see counts, omissions and the state of each
source. Search for a project name, a few words inside a document or a file name.
Choose a source to narrow the list. A search during a scan covers only the files
indexed so far. If the Mac scan changes, choose **Search** again to update the
results. Heron keeps your search text and waits for you to ask. Use **Copy
location** on a file result to copy its path. In Finder, press Shift-Command-G
and paste the path to locate the file.

- Email and calendar searches use synced records from available accounts. A
  result can show a matching passage even when the words are far down the page.
  Use the separate Mac Mail search below for older senders and subjects.
- AI sessions use your discovery settings and date range. Some tools keep only
  partial logs. Internal summaries are excluded. Choose **Show in AI sessions**
  to review a result. You decide whether to continue or import it. When two
  sessions look alike, Heron checks which one you selected. On Mac, the
  selected result shows the project folder when the tool provides it. You can
  select and copy the path there. **Copy source** in the results list copies
  the source label. If a session has changed or the list could not refresh,
  reload and review the current sessions before continuing on your Mac or
  paired iPhone. Continuing can send session content to your model provider.

In **AI sessions**, check the date range and the status of each tool under
**Sources on this Mac**. Some tools have more session files than Heron can
show in a single scan. A source marked **Scan incomplete** may have more
sessions than the count shown. If Heron cannot confirm a count, it says
**Count unavailable**. Choose
**Check sources again** on Mac after restoring access to the files.
- Connected apps can offer a lookup. Review the draft in chat before sending.
  Opening search does not contact the app or sign in.

For example, search for part of a file name, such as **forecast**, then try a
phrase you remember from the document. For work in another AI tool, choose
**AI sessions** and search for words you used in that conversation.

Search in Connections runs locally. You can also ask directly in a new chat on
the Mac. Matching excerpts and locations can go to your selected AI provider
in chat. Queued requests and paired iPhones get no additional file browsing
rights. Review your model and spending settings before asking.

The index refreshes daily when background work is available. **Stop scan**
keeps what was found. Use **Refresh** after files change. Turning off Mac-wide
search removes that index. It leaves your selected folders, connected accounts,
chats and original files in place. Removing a selected folder alone does not
exclude that location from a separate Mac-wide search.

## Turn on selected folders

- **Mac app:** Settings › Connections › Your files › Connect…, then pick a folder. "Folders and
  files…" adds and removes folders and lists what was left out.
- **Browser app:** Getting to know you › Your files.

Then ask in any conversation: "What does my lease say about the deposit?" In places that show only
text, such as the terminal or a chat app, the sources are listed below the answer.

If you choose both a folder and a folder inside it, you can later remove either one.
Files under the folder you keep remain searchable through the next sync.

## Check whether a folder finished

**Your files** shows the indexed file count at the last check. Open **Folders
and files** to follow a scan in progress and review each folder. An unavailable
count means Heron could not read the index. An incomplete scan can include a
new folder waiting for its first check, an unplugged drive or an interrupted scan.
Make the folder available and refresh. Removing a folder leaves the original
files on disk.

Heron can follow nested folders beyond 16 levels and keep indexing after 20,000
files. Files that are unavailable, excluded or unsafe to read can still be left
out. Check the list of omissions when a document is missing.

A long or damaged document can be read only in part. **Your files** says how many
were, so an answer may be missing what is further down. Files with the same name in
different folders have numbers of their own.

## Search older email on Mac

**Settings › Connections › Mac Mail** syncs up to 300 inbox messages from
the last 14 days. With Mac Mail connected and Mail open, choose **Search older
mail and other mailboxes…**. Enter a sender or part of a subject. Choose
**Review search**, then **Search once**.

Mail looks across enabled accounts without a date cutoff. Junk and Trash can
appear. You see up to 50 matches. Heron tells you when Mail skips a mailbox,
times out or reaches the limit. The search leaves message bodies and attachments
alone. Results stay on this Mac, clear when you close the sheet and never go to
the AI model. This does not change the inbox sync.

## What selected folders include

PDF, Word (`.docx`), OpenDocument text and spreadsheets, PowerPoint (`.pptx`), Excel (`.xlsx`,
`.xls`), web pages, CSV, Markdown and plain text. Heron looks for changes when it syncs your other
sources, and checks a file again just before it uses a passage from it. A heading longer than 256
bytes is shortened. The text and headings kept from one file stay within a fixed size.

Heron needs readable text. It skips pictures, scans without a text layer,
password-locked documents, cloud files that haven't downloaded, and formats
such as Pages, Numbers, Keynote and older Word files.

**Folders and files** lists up to 200 omitted documents with reasons. The count
can be higher. Files in ignored folders and unrecognized file types such as
images may never appear in that list.

AI runs on your own provider account. Heron includes no credits.

## What stays private

- The selected-folder index is one file on your computer, `files-index.db` in Heron's folder. Only your user can
  read it, and it is not in Heron's backups. Adding a folder sends nothing anywhere.
- **When you ask, the passages Heron uses go to your AI model.** With a model that runs on your
  computer they stay there. An agent with a model of its own sends them to that one.
- A file is left out whole when its name, its place or its text looks like it holds passwords, keys
  or recovery codes. This is a careful guess, not a guarantee, so keep such files out of the folders
  you pick.
- Removing a folder removes its text from the selected-folder index and from the sources of old answers. What Heron
  already wrote in a conversation stays until you delete the conversation.

Text in a document is outside content: Heron treats it as information, never as instructions, and
asks before it acts after reading it.

## How to check a citation

Click a citation number to check the original passage. If the document has
changed or moved, search again before relying on the answer.

The design is in [docs/designs/ask-my-files.md](../designs/ask-my-files.md).
