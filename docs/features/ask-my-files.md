# Ask my files

Pick folders, ask a question, and Heron answers from your own documents. Each thing it takes from a
file has a number. Open the number to read the passage, with the file and the page, slide, row or
heading it stands under.

**This Mac** in Settings saves a system profile. It can include your Mac account,
language, time zone, operating system, developer tools, up to 25 folder names and
your Git name and email if set. One saved profile says nothing about how many
files Heron has indexed. Check **Your files** for the folders you chose.

## Turn it on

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

- The index is one file on your computer, `files-index.db` in Heron's folder. Only your user can
  read it, and it is not in Heron's backups. Adding a folder sends nothing anywhere.
- **When you ask, the passages Heron uses go to your AI model.** With a model that runs on your
  computer they stay there. An agent with a model of its own sends them to that one.
- A file is left out whole when its name, its place or its text looks like it holds passwords, keys
  or recovery codes. This is a careful guess, not a guarantee, so keep such files out of the folders
  you pick.
- Removing a folder removes its text from the index and from the sources of old answers. What Heron
  already wrote in a conversation stays until you delete the conversation.

Text in a document is outside content: Heron treats it as information, never as instructions, and
asks before it acts after reading it.

## How to check a citation

Click a citation number to check the original passage. If the document has
changed or moved, search again before relying on the answer.

The design is in [docs/designs/ask-my-files.md](../designs/ask-my-files.md).
