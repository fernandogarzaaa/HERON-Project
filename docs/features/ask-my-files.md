# Ask my files

Pick folders, ask a question, and Heron answers from your own documents. Each thing it takes from a
file has a number. Open the number to read the passage, with the file and the page, slide, row or
heading it stands under.

## Turn it on

- **Mac app:** Settings › Connections › Your files › Connect…, then pick a folder. "Folders and
  files…" adds and removes folders and lists what was left out.
- **Browser app:** Getting to know you › Your files.

Then ask in any conversation: "What does my lease say about the deposit?" In places that show only
text, such as the terminal or a chat app, the sources are listed below the answer.

If you choose both a folder and a folder inside it, you can later remove either one.
Files under the folder you keep remain searchable through the next sync.

## What it reads

PDF, Word (`.docx`), OpenDocument text and spreadsheets, PowerPoint (`.pptx`), Excel (`.xlsx`,
`.xls`), web pages, CSV, Markdown and plain text. Heron looks for changes when it syncs your other
sources, and checks a file again just before it uses a passage from it. A heading longer than 256
bytes is shortened. The text and headings kept from one file stay within a fixed size.

It does not read scans and pictures (there is no text in them), files locked with a password, files
that are in iCloud and not on the Mac, and Pages, Numbers, Keynote and older Word files. The screen
lists each of them with the reason.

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

## What the numbers mean

A number always leads to a passage Heron really read. It does not prove that Heron understood the
passage, so open it when the answer matters.

The design is in [docs/designs/ask-my-files.md](../designs/ask-my-files.md).
