# Projects

A project keeps what belongs together in one place: its chats, what was made in them, what waits for you, and what every
chat in it should know.

## In the Mac app

- **Projects** in the sidebar shows each one as a card: what it is for, how it stands, and who works in it. A gold edge
  means something in it waits for your yes.
- Open a card for its page. **Needs you** comes first, then its chats. Beside them are the things made there and the notes
  to **keep in mind**.
- Type what should happen next and press **Start**. That begins a new chat in the project.
- **Add a chat you already have** moves a chat into the project. A chat is in one project at a time, and one that is still
  working can't be moved. Chats with a team, from Telegram or Slack, or from a schedule stay where they are.
- **Put it together** writes one page from everything in the project: in short, what is done, what was decided, and what is
  still open. It is an [artifact](artifacts.md), so you can export it. **Update** on the page brings it up to date in the
  same chat.
- **⋯** changes the name or purpose, and archives the project. An archived project keeps everything and can be restored.

## Projects Heron finds

When **AI sessions** may find your sessions in Claude Code, Codex and other AI tools, Heron makes projects from them.

- Sessions in the same repository belong together, also from different tools, folders or copies of it. A folder that is no
  repository becomes a project once two sessions worked in it. Your home folder, hidden and temporary folders do not.
- A folder of a project you already have adds to that project, and never changes its name.
- A found project names the tools it came from. Press **×** on its card to remove it. Your sessions stay as they are, Heron
  does not make it again, and it waits under **Archived projects**.
- **Continue** goes on with a session in Heron, inside that project.
- In **⋯** on a project, **Make a folder its own project** takes apart what does not belong together.
- On macOS, Heron does not open Documents, Desktop, Downloads and other protected folders to look for a repository. It
  groups sessions there by folder only.

Folder names are often poor names, and one project can live in two repositories. Heron's AI can name and match them, **once
you allow it** with **Let it sort them**. It then reads folder names and session titles, never the sessions. Passwords
and keys in a title are taken out first. It runs while you have the page open. Found projects that are clearly the same are
joined. When it is not sure, or when one of them is a project you made, Heron asks you first. Turn either part off under **⋯** on the Projects page.

## What stays safe

- Titles and folder names from other tools are outside content. A chat that reads them is marked like one that read a web
  page, so Heron asks before risky steps there.
- Putting a chat in a project gives no agent a new permission.
- The bots' tool `read_project` reads only the project of the chat it is used in.

The browser app and the iPhone do not have this page yet.
