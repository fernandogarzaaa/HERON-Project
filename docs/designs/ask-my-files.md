# Ask my files

inan asked for this on 2026-12-24: answers from your own documents, showing where each one came from.

## What was there

Heron already had a "Notes and documents" source. It kept the first 4,000 characters of Markdown and
text files, found by keyword through `search_knowledge`. It could not say where in a file an answer
came from, did not read PDFs or Office files, left out only files with secret-looking names, and kept
the text of files that had been deleted. This feature replaces how that source reads and finds. It
does not add a second place to connect folders.

## How it works

1. **Pick folders.** Only folders the owner picks are read. The whole home folder and the whole disk
   are refused.
2. **Read.** Each file becomes short passages that remember their place: page, slide, sheet and rows,
   line numbers, or the heading they stand under. PDFs and Office files are parsed in a separate
   process with a time limit, which gets the bytes and nothing else. A file nobody can parse costs
   that file, not Heron.
3. **Leave secrets out.** A file is left out whole when its name, its folder or its text looks like
   it holds passwords or keys. The screen lists every file left out and why.
4. **Keep the index here.** `files-index.db` in Heron's own folder, readable by this user only. It is
   not in Heron's backups, because it can be made again from the files. No embedding service is used,
   because that would send every file to a provider.
5. **Answer.** The agent searches with `search_knowledge` and can read on with `read_my_file`. Each
   passage it gets has a mark, such as `[f3]`, which it puts after what it takes from the passage.
6. **Show the source.** Heron keeps which passage each mark stood for in this conversation. When the
   reply is shown, marks become numbers with the file, the place and the passage itself. A mark Heron
   never gave out is removed, so a made-up source cannot appear.

## What leaves the computer

Adding a folder sends nothing. Asking sends the passages the search found, to the AI model that
answers. The screens say so where folders are picked. "Learn from it" is still separate and still
only runs when pressed.

## Safety

- Passages are outside content: wrapped as data, and they taint the conversation, so later actions
  ask first. A mark written inside a document is changed before the model reads it.
- The rules for what Heron may read are applied to every file on every pass, not only to the folder.
- Links are not followed. A file kept in iCloud and not on the Mac is not downloaded.
- Before a passage is used, Heron checks its file: a changed file is read again, and a deleted one is
  dropped.

## Limits

- Search is by words, with word endings and names of files and headings. The agent tries other words
  when it finds nothing. Search by meaning exists for memory (`neural`), but no released build has it.
- Scanned pages have no text to find. They are listed as left out.
- Heron checks that a quoted passage is real, not that it proves the sentence. That is why the
  passage is shown.

## Libraries

All may be used in a paid app: `pdf-extract` (MIT), `calamine` (MIT), `quick-xml` (MIT). Each adds
only MIT, Apache-2.0 or similar licenses.
