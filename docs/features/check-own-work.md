# Heron checks its own work

When Heron builds or changes a web page, it can start the project, open the page, use it, and see
what is wrong before it tells you it is done. Ask for it in a normal message, for example "add a
search box and check that it works".

Heron does it with three tools:

| Tool | What it does |
|---|---|
| `shell` with `keep_running` | Starts the project's server, waits until it answers, and leaves it running. Heron picks a free port and puts it in `PORT`. |
| `page_check` | Opens a page of that server on a desktop or phone sized screen, clicks and types what it is told to, and reports the page's text, script errors, console warnings and failed requests. The model also gets a picture, when it can see pictures. |
| `dev_server` | Lists the servers of the conversation, shows what one printed, or stops it. |

## What it can reach

- A server is a shell command. It asks for the same approval, and runs in the same sandbox behind the
  same network rules.
- The page opens in a fresh browser with an empty profile, which is deleted after the check. It has none
  of your logins, and it is not the browser window Heron shares with you.
- That browser reaches the servers this conversation started, and nothing else: not Heron's own API,
  not another program on your computer, not the internet. The report names what was not loaded.
- For a page that needs a public host, such as a CDN, Heron asks to add it (`load_from`). Only HTTPS
  works there, and what the page shows then counts as outside content.
- Looking at a page needs no approval. Clicking and typing on it is treated like running a program,
  because the project's own code does whatever the button does.

## When a server stops

When Heron or you stop it, when the conversation or its project copy is deleted, after 30 minutes
without use, and when Heron ends. On macOS and Linux that includes a crash of Heron. On Windows a
crash can leave a server running. A conversation has at most three servers.

## Limits

- It needs Chrome, Edge, Chromium or Brave on the computer.
- A step that clicks or types must name its button or field. Otherwise the page is not opened.
- Each check starts without cookies, so signing in to the project is part of its steps.
- It does not work when commands run in the virtual machine.
- The app does not show you the picture yet. Only the model sees it.
