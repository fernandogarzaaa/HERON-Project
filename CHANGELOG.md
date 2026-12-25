# Changelog

## Unreleased

- Heron keeps out of the way of your other apps. Hands-free listening no longer lowers the sound of a video or music, and no longer switches a Bluetooth headset to call quality. The camera closes while another app uses it or you are on a call, and comes back by itself. While something plays, what Heron would say unasked is shown as a notification. Talk can still lower other sound slightly while it is open.
- See and undo what Heron changed. The Activity page's Changes list shows everything Heron changed in the last 30 days, by day and by job. Files, tasks, reminders, memories it added or reworded, skills, its character and meeting notes have an Undo button, which first shows what would happen. A change you have edited since is left alone. What can't be undone, such as a sent email or a command, says why. Also `heron changes` in Terminal (docs/features/undo.md).
- Fixed: ⌘V in the Mac app's message box did nothing for a screenshot, a copied photo or files copied in Finder. They are now added to the message.
- Develop a project, Heron included, inside Heron. A copy of a project can start from any branch ("Start from", or `heron run --copy --from <branch>`), its conversation follows the project's `AGENTS.md` or `CLAUDE.md`, and the Mac app has the switches for looking after its pull request.
- Split a job up from one conversation. Heron proposes the pieces, you approve them, and each works in its own conversation and copy of the project. The first conversation hears how they ended and tells you where the whole job stands ([docs/features/project-copies.md](docs/features/project-copies.md)).
- AI sessions can also continue a session that finished, and can do so in its own copy of the project, from the session's branch. A long session keeps the summary its tool wrote. The page shows how to bring a Claude Code session over from the cloud.
- Fixed: a team chat that is used for a long time can go on planning. Only open tasks count toward the limit of 40, and the oldest finished ones leave the list. Accepting a skill imported from Hermes no longer replaces a skill of yours with the same name; Heron says so and keeps yours. On a Mac, the helper that keeps the computer awake during a scheduled job now ends when Heron does.
- Heron knows itself and can change its own settings. Ask which model answers, what is connected, what is switched off or what its settings are, in the Mac app, on your iPhone or in a call. Ask for something to be different ("be quiet from ten to seven", "use the bigger model") and it is saved. Heron asks you first, in every mode, when a change gives it more room, costs more or listens more; on the iPhone that takes Face ID. Keys, sign-ins and who may reach Heron stay in Settings, and nothing Heron reads from outside can change a setting ([docs/features/self-knowledge.md](docs/features/self-knowledge.md)).
- **Keep working while I'm away**, a switch in Settings › General of the Mac app. While it is on, the Mac stays awake when plugged in, Heron stays in the menu bar and opens again after a restart, and a bot team that a restart or sleep cut off goes on by itself (never one you stopped). Teams on a subscription login wait for you after a restart unless you allow that in Settings. See [docs/features/keep-working.md](docs/features/keep-working.md).
- Heron can run on a Linux server of your own and keep working while your computer is off. `packaging/server/setup.sh` installs it as a service that starts again by itself. It opens no port to the internet (you reach it through ssh), keeps saved keys in an encrypted vault, and does not start without a sandbox for its commands. New: `heron serve --server` and `heron link`. See [docs/features/cloud-bots.md](docs/features/cloud-bots.md).
- Your iPhone reaches your computer from anywhere, with nothing to set up. When it can't find the computer directly, it comes in through Heron's relay (`packaging/relay`, a small Cloudflare Worker), which also hands notifications to Apple. The connection it carries is encrypted from the phone to your computer, and the relay keeps nothing. `phone_relay = ""` under `[server]` turns it off. The relay is free and carries only so much a day, for each computer and in total; when that is used up, the phone and the Mac say so and when it works again.
- Messages you sent on Telegram while Heron was away stay held for `/catchup` when Heron restarts, and Heron says so when it could not keep them all.
- `heron channel` no longer offers iMessage and WhatsApp, which it could pair but never read or answer, and it lists Teams.
- On Linux with bubblewrap, a command sees and can stop only the programs it started itself.
- When an AI account can't answer, the next one you connected does, and you get the answer in place of an error. It covers a key that expired or was refused, credit that ran out, a usage limit, a provider that is down or slow, and a model that no longer exists, for Heron and for every bot, in chats, calls, scheduled jobs and Telegram. It goes back to your own choice once that works again. Heron uses only accounts you connected, never a key it found by itself, keeps to your spending limits, and does not send what a model on your computer or home network was answering to a company. Which account answered, and why, is in the activity log, and Settings shows what is wrong. If none works, one sentence says what to fix. Another account may cost money by use; `switch_accounts = false` under `[llm]`, or the switch in Settings under Model, turns this off ([docs/features/agent-teams.md](docs/features/agent-teams.md)).
- Fixed: a reply queued for Telegram or another chat app is kept for a day while its server cannot be reached at all. Before, it was given up after about 13 minutes. Other failures are still tried ten times. A mail server that refuses the app password is asked once, and Heron tells you in the inbox.
- Fixed: after a long time away the email bot reads its mailbox in parts and goes on where it stopped; with a very long backlog it reads the newest 300 messages and says so in the inbox. The Discord bot waits longer each time its connection closes early. A connected tool that used up the built-in number of calls can be called again an hour later, without restarting Heron; a limit you set yourself with `max_calls` stays a stop until Heron restarts.
- Corrected two sentences in the browser page about connected email, calendar and documents: Heron looks things up there when a request needs it, and what it finds goes to your AI model. “Learn from it” is the extra step that sends excerpts to remember lasting facts.
- Heron on your iPhone's Lock Screen and in the Dynamic Island while agents work: how many, for how long, and in gold when something needs you. It names nobody unless you allow it. A call goes on when the phone locks, with a card that hangs up ([docs/features/phone.md](docs/features/phone.md)).
- Fixed: when undoing a run stops at a file you changed since, the message now says how many other files were already put back, instead of "Nothing was restored". Undoing a change made by an older Heron, which kept no note of what it wrote, now asks first and keeps a copy of the file as it is. A git fetch or push that never finishes is stopped after ten minutes instead of holding up every pull request Heron looks after.
- Heron on Apple Watch: the lake, your team and what needs you, on the watch face too. Tap the microphone to talk to Heron or any agent and hear the answer in its voice. The iPhone turns the sound into words, and only the words go to your computer ([docs/features/phone.md](docs/features/phone.md)).
- The Mac app's first run is a guide to a first finished job, with Heron on its lake beside each step. Say your name, read the risks, connect an AI (the app you are signed in to, or an API key typed right there), and pick a job: plan your week, make sense of a folder, write a first draft, or your own words. Heron asks before it saves the result, and the file it saved is your first catch. Email and calendar, the iPhone, Heron's look and a second bot come after that; what you leave waits on Today. Today now has a box to ask Heron anything, with Talk beside it, and "Find Your Way Around" shows once, and from the Help menu, where to type, how to talk and what each page is for. Fixed: "How to install" in the old setup did nothing ([docs/getting-started-mac.md](docs/getting-started-mac.md)).
- Heron can sign in to websites with your passwords. On the new Passwords page in the Mac app, drop an export from your browser or password manager, or add a login by hand. Heron shows what it found before saving, and offers to delete the export, which holds your passwords as plain text. Logins are encrypted with a key in the macOS Keychain. Heron asks before each sign-in, uses a login only on its own site, and never gives a password to the AI model. See [docs/features/passwords.md](docs/features/passwords.md).
- With no working folder chosen, the Mac app and the background service now work in `~/Heron`. Before, they used the folder they were started in, which for an app opened from Finder is the whole disk. A folder chosen in Settings or with `-C` is used as before, and `heron serve` started inside a project folder still works there.
- Fixed: a conversation whose saved text could not be opened (for example when the Keychain did not answer) appeared empty and could then be overwritten. Heron now says it could not read the conversation and leaves it as it is, and it stores nothing unencrypted in the meantime.
- Fixed: saving the "about you" card in Settings could drop confirmed facts the card had no room to show.
- Fixed: reading a file refuses devices and pipes, and keeps to its size limit.
- Fixed: when Heron cannot open its message queue (for example when the Keychain does not answer), Telegram now waits and starts again by itself, and says so once in the inbox. Before, it stayed off until Heron was restarted. Unpairing still clears the queued messages.
- An API key stays with the service it was for. When you point Heron at another endpoint, it asks for a key for that one, also when the key comes from the environment. No key is sent over plain `http://` on the internet; your own network and this computer are fine. If you changed only the address of the same service, enter the key once more in Settings.
- A change Heron proposes to its own code is shown whole on the card, asks in every mode, and is applied without closing the app: the new version waits in your inbox until you quit and reopen. A change that fails cleans up after itself and says why.
- Triggers and mail jobs work with Awareness off, see every connected account and don't miss items when many arrive at once. When a trigger can't work, Heron says what to connect.
- An urgent mail is not passed over when the model fails to answer: Heron asks again later.
- Hands-free, a short answer that repeats Heron's words ("now", "send it") is heard. Only what is said while Heron speaks counts as its echo.
- Heron now sees the screenshots it takes in a virtual machine, and a second command waits its turn while the first one runs.
- Signing in to a website with a saved login is steadier: it waits for the page to settle, stops when the page moves on, and leaves a page that is still asking you for ten minutes before it takes the tab back.
- PDFs Heron writes show the full Western European character set. For letters a PDF can't show, Heron says which ones instead of leaving them out.
- Deleting a conversation also deletes what long runs kept of it, and runs that ended a month ago are cleaned up.
- `heron backup` and `heron restore` say that conversations in such a copy can only be read on this computer, and point to `heron backup --move`.
- The package check also reads installs inside `bash -c` and `eval`, behind `sudo -u` and the like, and more ways of writing `npm`, `yarn` and `pip` installs.
- Using apps on the Mac: buttons in dialogs, buttons with labels Heron can't read, and more words such as "OK" and "Continue" now ask first, in seven languages. Stop also holds in the moment before a click or a key. Heron doesn't listen to typing in terminals, code editors and remote desktops.
- Virtual machines on the Mac: a failed start or install can be tried again, a machine that was running when Heron closed shows as stopped, and text is typed exactly or not at all.
- You can pause and resume a single schedule in the Mac app.
- When you confirm something Heron learned that corrects an older memory, the older one is replaced. The Mac app and the browser page show what will be replaced before you confirm.
- Numbered lists in Word files Heron writes count for themselves instead of going on from the list before.
- The package check no longer takes the text of a file written with `<<EOF` for commands, and no longer warns about long-known Python packages with short names.
- A task's due date can be taken away, and a job that could not be saved whole is not left behind half made.
- A conversation can't be deleted, or get a second reply, while a scheduled job is still working in it. A Heron that starts leaves alone the jobs another one is still running.
- `heron bot connect` doesn't show tokens and passwords as you type them. The Settings page says so when a key is kept in Heron's own file because the Keychain refused it.
- The Mac app no longer restarts Heron's core for ever when it can't start: after the second try it shows why, with a button to start again.
- Finished tasks leave "Done this week" after a week.
- The Mac app does less in the background: it waits for work for a virtual machine instead of asking five times a second.
- Screen control checks once more after you allow a key press, in case the clipboard or the active field changed meanwhile, and stays out of more mail, chat, browser and code apps.
- Saving a virtual machine as the image for new ones keeps the old image until the new one is complete.
- After signing in with a saved login, pages show your username again; only the password stays hidden.
- Heron Pro on your iPhone (first version). Pair it by scanning a code in Settings › Phone on the Mac, then talk to Heron and your agents, see who is working on what, give the computer a new job, and answer what is waiting. Each phone has a key of its own that you can remove at any time, and it reaches Heron only over HTTPS with the certificate from the code. Home is a lake: Heron and your agents stand in it as their 3D characters and do what they are really doing, finished jobs are fished out into a catch book, and hats are earned with jobs that really finished. Call Heron or an agent and talk, with captions and the voice it has on the Mac. You can allow what is waiting with Face ID, one call at a time, after seeing the whole of it; you switch this on with six numbers typed at the Mac. Before the first message the app says which AI company your words go to and asks. The app is not in the App Store yet; building it needs Xcode. It can notify you when Heron needs an answer or finishes a job, sealed so only your phone can read it. `heron phone pair` pairs a phone with a Heron on a server ([docs/features/phone.md](docs/features/phone.md)).
- Call Heron from outside the iPhone app: with the Action button, or by saying "Hey Siri, talk to Heron" or "talk to Willow in Heron". A locked iPhone asks for you first. During a call an agent can show a card with a place, a page or a file; it stays in the conversation after you hang up, and approves nothing ([docs/features/phone.md](docs/features/phone.md)).
- Several bots in one chat on your iPhone. Bring two to four of Heron and your agents together, say what they should do, and watch them talk on lily pads on the lake. Tap one to call it by name and it answers first. A team you start or write to from the phone always asks before it changes anything ([docs/features/phone.md](docs/features/phone.md)).
- In a team chat you can also call a bot with its name and a comma ("Gemini, look at this"), not only with "@".
- A Heron that answers beyond this computer is encrypted. When `[server] bind` names another address, Heron serves HTTPS with a certificate it makes itself and prints its fingerprint. **Before upgrading a Heron that something of yours reaches this way:** it no longer answers plain HTTP there, so accept that certificate, or set `allow_plain_http = true` on a network that encrypts by itself, such as Tailscale. The iPhone app does not need `bind` any more; pair it instead. The Mac app and `127.0.0.1` are unchanged.
- Move Heron to another Mac with one encrypted file: Settings › General › Move to another Mac, or `heron backup --move` and `heron restore`. It holds your conversations, memory, agents, tasks, schedules, skills, plugins and settings, and you choose its password. Sign-ins and permissions are not in it, so Heron asks again on the other Mac ([how it works](docs/features/backup.md)).
- Heron can keep a report when it crashes, for you to look at, copy, save, send or delete (Settings › General › Crash reports in the Mac app, or `heron crash-reports`). It is off until you turn it on. A report says which version crashed and where in Heron's code, and holds no chats, files or keys. Nothing is sent by itself; when you press Send, exactly the report you were shown goes to a small inbox of Heron's own. See [docs/features/crash-reports.md](docs/features/crash-reports.md).
- Every conversation now has a browser tab of its own, so several can browse at the same time without getting in each other's way.
- Backups made by Heron 0.3.1 and older restore with their conversations readable.
- On Linux with bubblewrap, commands are held in more tightly. They no longer see saved logins of the AI tools and of `gh`, npm and PyPI, shell history, secret files in the working folder (such as `.env`, unless git already has them), or the sockets of your login session and of Docker. They cannot change a repository's git hooks or configuration. A server's folder declared for both reading and writing is now writable there.
- The Mac app's approval card names the file and says where it is, promises undo only where there is one, and says so when an action was too long to show whole.
- Links in the Mac app ask first and name the site they really lead to. Only web pages open.
- Copies of a project are made and merged git's own way, with the files as they are.
- Reading a web page or an HTML mail stays quick and safe however deeply its tags are nested. Very deep parts keep their words and lose their layout. Heron says so when it could not read a page to the end.
- New license: Heron stays free to use, and its source code stays public to read. From this version on, selling it or publishing your own version of it needs permission. Versions up to 0.4.1 stay under Apache 2.0. Parts made by others are listed in THIRD_PARTY_NOTICES.md, which now ships with the app.
- Artifacts. Ask a bot for a document, a tracker or a page and Heron keeps it. In the Mac app it shows as a small card under the reply and on the task it was made for, opens inside Heron, can be pinned in the sidebar, edited, restored to an earlier version, and exported for Word, PDF, Excel or the web. Pages run no code and load nothing, and links ask before they open. See `docs/features/artifacts.md`.
- Plugins and connected apps. A new Plugins page in the Mac app and the browser app connects services such as Notion, Linear and GitHub with a sign-in in the browser or a pasted key, and adds plugins: written ways of working with the apps they suit. Every agent and team can use them. Sending or changing anything still asks. An app's look-ups can run without asking once the owner switches that on for the app. Heron reads plugins made for Claude, shows all of their text before adding them, and never runs their programs (docs/features/plugins.md).
- Call your agents. Press Call (Shift-Command-C) in the Mac app and talk: the agent answers out loud when you pause, stops when you talk over it, and your agent is on the call as its 3D character with its mouth moving to its words, and the call shrinks to a bar while you do other things. A spoken "yes" still approves nothing ([docs/features/voice-calls.md](docs/features/voice-calls.md)).
- All 54 Kokoro voices now work in the Apple silicon app, for Heron and for each agent, and you can hear one before you save it. Before, every voice but Heart fell back to the Mac's own. A voice you chose earlier starts speaking by itself after the update, and Settings lists only voices that are on your Mac. The app comes with 13 voices; get the others in Settings › Voice with **Download** for one language or **Download all**. A voice you chose that is not on your Mac has its own Download button. Words are pronounced from a built-in dictionary instead of letter by letter.
- Talk and calls keep working when you connect or remove headphones.
- Talk and calls open the microphone once, however often you press while they start.
- A long call keeps what was said up to the limit and says that the end is missing, instead of losing the notes. Finished calls can be deleted, in the Mac app and the browser, with everything said in them.
- An approval stays in sight. Leaving a conversation that waits for your answer moves the question to the Inbox, coming back shows it again, and an answer that does not arrive says so and can be given again.
- A reply you open while Heron is still writing it is complete when it ends.
- The Mac app says when something you pressed did not happen (a task, a memory, a schedule, a setting, Pause), keeps what you typed, and shows nothing as done before it is.
- Undo after forgetting a memory brings back the same memory, with its dates, uses and earlier wordings.
- Agents can have names in any script, and an agent whose voice is not on this Mac can still be edited.
- All-day events are no longer announced as the next meeting.
- Talk says so when the Mac has no microphone connected.
- Heron has a detailed 3D avatar, with feathers, shining eyes and a knitted scarf, that moves with what it is doing, and your agents' faces show on the Agents page and in team chats. Change how Heron or an agent looks by describing it ("a red fox with round glasses and a green cape"): you see it on the character first, and keep it or undo it. There are seven new characters (dog, fox, bear, rabbit, owl, dragon and frog), any colour, and hair, clothes, more hats and body shapes. The other avatar styles stay in the Mac app's Settings › Appearance. See [docs/features/avatars.md](docs/features/avatars.md).
- Set how much Heron may spend. On the Usage page, and in Settings › Usage in the Mac app, limit the cost of the models you pay for by use: per day and per month in total, and per month for each bot. Heron tells you when 80% is spent, and stops with a clear message when all of it is. The amounts are estimates from the providers' published prices. Subscriptions and models on your own computer are not counted ([docs/features/spending-limits.md](docs/features/spending-limits.md)).
- Connect a model with just an API key. Paste it on the Agents screen (web and Mac): Heron checks it, picks a good model and says when it works.
- Approvals show the whole action: every argument of a connected tool, all of an edit, and the files a command uses. If a file changes or the action becomes riskier while a request waits, Heron does nothing and asks again with what it would do now. Each conversation has its own requests, and the runs of one job share theirs.
- Return no longer allows an approval, on the Mac or in the browser: you choose the button yourself. On the Mac, Escape means "Don't allow", and the card ignores keys for its first second, so a message you are typing never answers it. It also says when a long action continues below.
- Reminders, jobs and automations asked for from a phone or a chat account are allowed at your computer, or in the iPhone app with Face ID. A phone can still allow notes, tasks and files in the working folder.
- Tasks worded by outside content are marked "from outside content". Heron counts them but does not follow them as its own notes. Editing the title or notes yourself removes the mark.
- What a command brings from the internet, or another computer prints, counts as outside content, as a web page does. So changes and sends after it ask first.
- Commands that only read are recognised option by option, and one that reads outside the working folder or reaches a file that looks like a secret asks, as reading that file does. Some harmless commands with unusual options now ask too.
- Fixed: a command that starts something in the background inside a virtual machine, or runs out of time there, no longer holds up the commands after it. Very long output keeps its beginning and end.
- The one-line installer for the Mac checks that the new Heron is signed by its developer and notarized by Apple, and replaces the old app only after that. If Heron is open it asks you to quit it first.
- Fixed: saving Settings in the browser could change how scheduled reminders run. It now shows the saved choice, "Ask for approval" included, and changes it only when you do.
- A second copy of the Mac app with its own data folder (`HERON_HOME`) no longer stops the Heron you use every day, and it keeps its own preferences. It can't change the login item, which always runs on `~/.heron`.
- The Mac app is signed with an Apple Developer ID and notarized, so it opens with a normal double-click. The owner's Mac signs it, so Apple's certificate and keys are never on GitHub, and a release stops instead of publishing an unsigned Mac app. If you used an older version, macOS asks once for each key Heron saved in your Keychain: enter your Mac password and choose Always Allow ([docs/apple-signing.md](docs/apple-signing.md)).
- Signing certificates and their keys (`.p8`, `.p12`, `.pfx` and Heron's signing folders) count as secrets, like SSH keys: Heron asks before it reads one, and commands in the sandbox can't.
- The iPhone app can let Heron look at your calendar and reminders, add to them, look up a person you pick, know roughly where you are, and start a job when you arrive at a place or leave it. Each is off until you switch it on, and all are in the app's Settings under What Heron can reach ([docs/features/phone.md](docs/features/phone.md)).
- Heron looks up every package before it installs one. If `npm install`, `pip install`, `cargo add` or a similar command names a package that does not exist, the command does not run, because models invent names and attackers register them. An install now asks every time, in every mode, and names the packages; a new, little-used or lookalike package is pointed out. Private registries, lockfiles and local paths are left alone. `heron slopguard <name>` checks one by hand (docs/slopguard.md).
- Heron can work on your other computers over your own `ssh`. Add one with `heron computer add`, and Heron can run commands and change files there; nothing is installed on it. Each command asks and shows where it runs, and it ends when you stop the reply or Heron ends.
- Heron can look after a pull request it opened (`heron copy look-after`). It works on failing checks, review comments and conflicts in the copy's own conversation, and with your leave sends the fixes (`--push`) and merges when everything passed (`--merge`). It is off until you turn it on. Changes made after reading GitHub still ask, fixes to CI files are always shown to you first, and comments from people who may not change the repository are not read. Publishing a copy again now updates its pull request.
- Heron can check its own work on a web page. It starts the project's server, opens the page in a fresh browser, clicks and types, and sees script errors, failed requests and a picture of the page before it says it is done. The page can reach only the servers that conversation started. See [docs/features/check-own-work.md](docs/features/check-own-work.md).
- Add something while Heron is still replying, in the Mac app, the browser and through the API: Heron reads it at its next step, or answers it right after the reply. Waiting messages show above the message box, where you can change them or take them back. Stopping a reply holds them, so nothing starts on its own afterwards. See [docs/features/waiting-messages.md](docs/features/waiting-messages.md).
- Heron offers to finish your Codex and Claude Code sessions. With **AI sessions** turned on and "Unfinished AI sessions" ticked under "Bring me tasks", a session that hit a usage limit, failed or was interrupted becomes a card. Do it continues it with another of your model accounts, or your model in Settings when no limit was hit. The card itself uses no model, and it goes away if you pick the session up yourself.
- Give an agent an identity: who it is, its personality and what it is good at, on the Agents screen (web and Mac). Start from a planner, builder, reviewer, researcher or writer, or use your own words. It goes with the agent into every conversation, and the other bots of a team know who is good at what. It never changes what an agent may do ([docs/features/agent-teams.md](docs/features/agent-teams.md)).
- A bot team can work in its own copy of a project, so your files stay as they are until you bring its changes in. Tick it and pick the folder when you start a team, on the web or in the Mac app.
- The Agents, Calls and Usage pages match the rest of the app: one heading style, the same cards, and gold only where a team waits for you. Usage hides its chart until there is something to show, and a reminder's last result no longer shows code marks.
- The Mac app moves. Today opens on a lake whose sky follows the hour: moving the pointer over the water makes ripples, and the heron catches a fish when you finish a due task. Pages settle in as they open, buttons give when pressed, and the waiting count rolls. Reduce Motion keeps the lake still.
- Fixed: "Done" on a due task in Today did nothing the first time if Tasks had not been opened.
- The browser app moves in the same way. Its home page opens on the same lake: touching the water makes ripples, and the heron catches a fish when you finish a task. The sidebar's marker glides to the page you open, main buttons ring where you press them, and an approval rings twice in gold when it arrives. With the system's reduced-motion setting on, nothing moves.
- Agents can join video calls. On the new Calls screen (web and Mac), or by asking in chat, send an agent to a Google Meet, Microsoft Teams or Zoom call. Everyone there sees that it is an AI and that it is listening. It answers when someone says its name, and leaves notes and suggested tasks. Calls go through Attendee, a meeting server on your own computer, set up with one command ([docs/features/calls.md](docs/features/calls.md)).
- Talk to any agent by name. "Mango, are the beds watered?" goes to Mango, in Talk and hands-free, and the conversation stays with Mango until you call someone else. Each new agent gets its own voice, and replies are said sentence by sentence while they are written. In a team chat, what you say goes in the message box to check and send, and "Read replies aloud" reads each bot in its own voice.
- Share pictures, recordings and documents with an agent or a team: the paperclip, drop or paste in the Mac app, and Attach, drop or paste in the browser. Agents on a Claude or ChatGPT subscription can now see pictures too, including "look at this". The Agents screen says what each agent can see and hear, and one that can't take something says so. What you share counts as outside content (docs/features/talk-and-share.md).
- The office: a 3D room, on its own page in the browser and in the Mac app (drawn natively there), where your agents are characters that show what they are really doing. They work at desks, meet at the team table, and wave from a gold mat when they need your answer, which you can give there. While you talk with an agent, its character shows whether it is speaking or listening. Every agent has a look you can change (docs/features/office.md). Adds three.js 0.188.0 (MIT) to the program.
- Several conversations can work on one git project at once, each in its own copy (a worktree on its own branch, in `~/HeronCopies`). Nothing reaches the project until you look at the changes and bring them in; if the project changed the same lines, nothing is written until you update the copy and settle them. You can also save the changes as a commit, publish the branch and open a pull request with `gh`, or throw the copy away (git keeps its work under `refs/heron/thrown-away/`). In the Mac app and the browser, tick "Work in its own copy of a project" on a new conversation; in Terminal, use `heron run --copy` and `heron copy`.
- Heron can pick up work you started in Codex or Claude Code. Once you turn it on (`heron inherit on`), Heron reads the sessions those tools keep on this computer, shows which ones hit a usage limit, failed or were interrupted (`heron inherit`), and can continue one in a new conversation (`POST /api/inherit/continue`). It looks only in the folders named in its directive, which you can change in `~/.heron/session_sources.toml`. Text from an old session is treated as outside content, so changes and sends ask first. See docs/designs/session-inheritance.md.
- With session inheritance on, work no longer stops at a usage limit. When a conversation's model account runs out, Heron goes on in the same conversation with another of your model accounts, says so, and goes back once the first has room. It also picks up a Codex or Claude Code session that reaches its limit. To be asked first, run `heron inherit on-limit ask`. Work Heron picks up by itself uses a subscription login only if `llm.allow_unattended_subscription` is on.
- The Mac app has a page for this, **AI sessions**, in the sidebar. Turn it on there, see each unfinished session from Codex and Claude Code with why it stopped, and press Continue to go on with it in Heron, on an account Heron picks or one you choose.
- AXIOM, a token saver, is built in and on by default for every model provider. Rarely used tools get one line and are described in full only when needed, repeated tool results are sent once, and long results of older requests move to the store. In scripted runs of the real agent loop it sent 14% to 34% fewer tokens. The Usage page, and Settings › Usage in the Mac app, show the estimate and have the switch (docs/axiom.md).
- Heron can watch what you do on this Mac and offer help with it. Three switches in Settings › Connections, all off: which app and window is in front, the words in that window (read on the Mac every 30 seconds, with the picture dropped at once), and what you type, never in password fields. Heron matches the work in front of you with your recent email and open tasks, and spots the same apps used in the same order on three or more days as a routine it could automate. Notes are encrypted, kept for 14 days, left out of backups, and gone with "Forget everything watched". The words on the screen and what you type are never sent to the model provider; app names, window titles and times are. The menu bar shows a dot while Heron watches, and can pause it.
- Heron brings you tasks to approve. Turn on "Bring me tasks" on Today (or in Settings › Connections) and Heron looks for work it can do in your email, calendar, open tasks and unfinished branches in the working folder, then offers it on Today, in the Inbox and in a notification with Do it and Not now. A bot can offer work of its own with the new `offer_work` tool. It is off until you turn it on, what it reads goes to your model provider, nothing starts until you approve it, and each change or send in an approved task still asks. "Don't suggest this again" stops one source or one kind of work. An answer that fails now keeps the offer and says why.
- The browser app now shares the Mac app's design: the Dusk colours in light and dark, the ripple avatar whose colour and words say what Heron is doing, icons in the sidebar, and gold used only for "waiting for you". Home opens on your day (a greeting, what is waiting, your calendar, due tasks you can tick off, and Prep my day). An approval offers "Allow once" and "Don't allow" first, and the standing permissions apart from them. Reminders show what is scheduled before the form; Settings is split into sections, shows only the fields your provider uses, and keeps Save in reach; the activity log shows one line per action with the full record behind it.
- Chat history now holds only your own chats. Scheduled runs, automations and work Heron started itself are in the activity log, in the browser and Mac apps, and each opens its whole conversation. The browser app could not open scheduled runs before. The Mac sidebar's "Show scheduled runs" is gone, and a scheduled run opened on the Mac shows its own name instead of "New conversation".
- Fixed: the browser app said "Heron needs an AI model" in demo mode and when a signed-in CLI was the model.
- The Mac sidebar separates everyday pages from "Heron's work" (Activity, Agents, Runs, Evolution). Shortcuts are unchanged. Buttons respond to the pointer, and "Prep my day" has the tinted card of the approved design.
- Hidden characters can no longer slip past you. Text from web pages, email, chats and connected apps can carry characters nobody can see (zero-width spaces, invisible tag letters, reversed-text marks) that a model still reads. Heron now removes them before the model reads the text and notes how many it removed. On an approval card they are spelled out, as `⟨U+202E⟩`, so a command cannot look different from what will run, and Heron offers no "always allow" for such a command. Emoji and scripts that need joining characters, such as Persian and Hindi, are unchanged. Files in your working folder are not changed or cleaned. Adapted from the SYNK project.
- A slow scheduled job no longer holds up everything else. Up to three due jobs run at once, so a reminder arrives on time while a long report is still being written, and the morning brief, the watchers and the health notes keep going. A job never overlaps its own last run, and a job that reads another's result waits for it. The "Stuck job" note now arrives while the job is stuck; before, the stuck job held up the check that sends it. A job that hits an error inside Heron is closed as failed and reported instead of stopping the scheduler.
- After Heron's core restarts, the app reloads what it shows. Before, if the new core had already sent more events than the app had seen, the app carried on from its old place and silently missed the first ones.
- Schedules has a **Dry run** button for saved automations, and there is a `heron dry-run <id>` command. It shows what each step would do, which steps would wait for your approval or be refused under that job's permissions, and where the run would end, without doing any of it. Before, the only way to find out that a nightly job would stop at step two was to let it.
- Test runs no longer leave entries in the Mac's Keychain (or Windows Credential Manager). Every HERON home gets its own database key, and each temporary home a test or script made left one behind for good. A test run now adds nothing there, and a home in the system's temporary folder keeps its key in a file that goes when the folder does. A normal home is unchanged.
- The Mac app shows a "Heron needs you in the browser" card with the site and what it needs (a CAPTCHA, a two-factor code, a passkey or a sign-in), next to the notification, and a "Hand back to Heron" button. Settings › Permissions gains Saved logins (add one bound to an https site and a Keychain or 1Password item, or remove one) and "Forget a site in Heron's browser".
- A run that meets a CAPTCHA, a two-factor code, a passkey or a sign-in now waits for the owner on its own, instead of pausing all of Heron. Heron recognises these pages from their address and markup only (it never solves them and never reads images), says so in the page it returns, and `browser_handoff` takes a `reason`. While a run waits, the app gets a `browser_waiting` event and the owner a "Heron needs you in the browser" notification (`GET /api/browser/waiting`). The wait ends when the owner hands the window back or the page moves on past the challenge. Resuming approves nothing and clears no taint.
- Handing the browser to the owner no longer drops a sign-in. A browser that already has a window is shown as it is (same process, same tab). A headless one is started visible with its cookies, session-only ones included, carried over. A new `browser_minimized` setting keeps a minimized window instead of headless, so every handoff reuses the same browser. The browser is not closed for being idle while the owner has it. The owner can clear one site's cookies and data in Heron's browser with `POST /api/browser/forget`.
- Browser logins are site-bound. The owner keeps a list of saved logins (`<HERON_HOME>/logins.json`, managed at this computer through `/api/logins`), each tied to one `https://` site and one Keychain or 1Password item. `browser_fill_login` now takes a saved login id and the site instead of a vault label, takes its capability first, checks that the live page, its frame and its form are still on that site, and only then reads the vault. The approval shows the site and the login's label, never the secret, and a secret that a page shows again is redacted from later reads, page and link addresses included.
- The Mac app can learn your face and voice, and Heron can take one look when you ask. Settings gains enrollment, which averages your samples into templates that stay on this Mac and can be deleted there. When you say "look at this", Heron asks before it sends one camera frame to the model, every time and in every permission mode. "Trust my verified voice" stays off and can't be turned on until the error rates on your Mac have been measured, so a recognised voice approves nothing by itself.
- The legacy Slint desktop window (`heron-desktop`) is removed. The command-line tool, the daemon, the Mac app, and the phone package are unchanged. Windows and Linux packages ship that command-line tool.

## 0.4.1 — 2026-12-18

- The Mac app's Sparkle auto-updater is now on. This release is the first signed with the project's EdDSA update key (#246), and `appcast.xml` on the `appcast` branch lists it, so installed copies find later releases by themselves (daily check, or Heron › Check for Updates…).
- The Mac app is still unsigned and not notarized. Install this release by hand once: drag Heron from the DMG to /Applications (updates can't replace a copy run from Downloads or the DMG), then open it past Gatekeeper with right-click › Open on macOS 14, or System Settings › Privacy & Security › Open Anyway on macOS 15 and later. Updates after it arrive through Sparkle.

## 0.4.0 — 2026-12-17

- Tasks can run as plan–act–verify executions: a plan is checked against its acceptance criteria, each step's progress survives a restart, and an action interrupted by a crash waits for the owner instead of repeating. Projects keep their own context, triggers start work from events, and memory comes with explanations. The data format moves to 11, with a snapshot taken before the upgrade (#244).
- Heron can answer as a bot on Slack (Socket Mode), Discord (Gateway), Microsoft Teams (preview, behind a flag) and its own email mailbox (IMAP IDLE and SMTP), all on one shared, allow-listed bot core (#239, #240, #241, #242; design in docs/designs/bot-everywhere.md, #238).
- Personas gain a self-model and versioned adaptive traits (Phase 3, slice 1). The data format moves to 10 (#237).
- Settings › Model in the Mac app accepts API key models from OpenAI and Anthropic (#236).
- Core fix: memory trust is preserved, and cached vectors are shared (#243).
- Safety (M-1): once a conversation has read outside content or a credential, every web fetch, search, connected-app call, external write and shell command asks first, once, in Ask and read-only mode, and in Auto mode for conversations from an outside channel (#215).

- The Mac app can update itself with Sparkle 2: a daily check and Heron › Check for Updates…, with updates signed by an EdDSA key so it works without an Apple Developer ID. It stays off until the owner adds the keys (docs/designs/sparkle-updater.md), and the first build with it is installed by hand once. Releases add `Heron-macos-universal.zip`, the update archive, and `appcast.xml`.

- The Mac app speaks. Replies can be read aloud (Settings › Voice › Read replies aloud, off by default) in Heron's own voice, which is now kept in the core with the other settings. The voice picker plays a sample before you choose and lists only voices this Mac can use. Speech goes through one audio engine with Apple's echo cancelling, the system voice included, and stops when you say stop or press Talk. Settings › Voice can find espeak-ng for better pronunciation.

- Heron can speak. The core streams Kokoro speech sentence by sentence (`GET /api/voice/speak`), lists the voices this build can use with the reason any is missing (`GET /api/voices`), and remembers the last three sentences it said, in memory only, so it can tell its own voice from yours later. espeak-ng, if you install it, is used only at a path you confirm and reads its text on stdin. The bundled Kokoro model is never deleted, a fallback to the system voice says why, and the cloned "owner" voice cannot be picked while Agent Link is on. The Apple Silicon app bundles Kokoro; Intel Macs use the system voice. The app asks for the camera with its own description, and the microphone description now covers Agent Link.

- Talk in the Mac app sends what you say to the new spoken-turn route instead of the chat. Until face and voice checks exist, Talk answers and reads as before, but anything it would change or send asks at the desk first, and the Talk sheet says so. Talk and desk conversations are listed under "Heard at the desk" in the sidebar, apart from your own.

- Spoken words are no longer trusted like typed words. The core has a new route, `POST /api/voice/utterance`, that decides for each spoken turn whether it is the owner's. Until face and voice checks exist (and the owner turns on "Trust my verified voice"), every spoken turn is outside content: it goes to its own Talk or desk session, which is tainted from the start, never into the owner's conversation. Every change or send from a spoken turn asks at the desk, once, whatever the mode, allow rules or conversation grants say. The `room` channel can never be set looser than Ask. The unused `POST /voice/wake` route is removed. Siri and Shortcuts (`/api/ask`) are unchanged.

## 0.3.4 — 2026-12-14

Safety:

- Accepting a suggestion ("Do it") runs it in its own conversation, marked as having read outside content, because the model wrote the suggestion from what Heron noticed. Before, its prompt was sent as the owner's own words into a new, clean conversation, so changes it led to were not asked about. Now each change or send asks.
- The OpenRouter credit check sends the API key only to `https://openrouter.ai` itself, not to any endpoint whose address merely contains that name.
- An MCP server starts with the same environment a shell command gets (locations, language, toolchains, certificates), plus the variables set for that server in its own settings. Before, it inherited Heron's whole environment, including `HERON_API_KEY` and any other key Heron was started with. A server that needs a key, such as a GitHub token, gets it from its `env` setting.
- When Heron listens beyond this computer (`bind` under `[server]`), another device, such as the phone package, can only ask Heron and answer waiting approvals. Settings, the permission mode, rules, agents, trust and every other change are refused unless they come from this computer. A phone ask runs under the phone ceiling (ask unless the owner sets it), not the desktop mode. From another device an approval can allow once only a local note, or a file inside the working folder, from a run that read no outside content; dismissing still works. Before, any device with the token could change the mode or approve anything.
- A named agent's settings now apply to its own conversations. Before this, an agent's permission ceiling, its never and ask rules, and its instructions were saved and shown but not used. Its runs and its delegated sub-tasks are held to the stricter of the desktop mode and the agent's ceiling, as a channel ceiling already works. Its never rules refuse, and its ask rules ask every time, even when the conversation was allowed. It also asks each time before it schedules a job or saves an automation, because those run later as Heron. Approving a parked action checks the agent's rules as they are at that moment. The owner's allow rules still apply, and "Always allow" adds an owner rule, as under a channel ceiling. A thread whose agent was removed runs as Heron. An agent list that cannot be read holds the run to read-only.

## 0.3.3 — 2026-12-10

Automation:

- The scheduler can run from a macOS login item. `heron service install` (or "Launch Heron at login" in Settings › General) writes a LaunchAgent that runs only `heron daemon`. The plist holds no token or key. `heron service uninstall` removes it. On Linux and Windows nothing is written.
- A routine can start when a calendar event is added or a message arrives, and "when a folder changes" watches the whole working folder. The event text is outside content, so a write it asks for is parked for the owner even when the routine was granted that write.
- A scheduled job can be script-only (no model step, and a shell step runs only inside the operating-system sandbox), can take another job's last result as outside content, can pin a model, and can skip a run it missed while the computer was away.
- A loopback hook starts a job when the caller presents that hook's token and an HMAC of the raw body. The body is outside content. A wrong token or signature is refused and is not echoed.
- A morning brief (off by default, 08:00 local) and watchers for the next meeting, overlapping events, and mail whose subject says urgent. They write an inbox note on this computer and never call a model. Calendar and mail text is quoted as data, and a paused Heron or an unaccepted risk notice leaves the note for later.

Phone and channels:

- A phone package asks the Mac (`POST /api/ask`) and lists parked actions. It allows or dismisses one only after the phone confirms the owner is present. The token is sent as a header, never in the address. Installing it on a phone needs the owner's Apple team in Xcode.
- Slack, Discord and WhatsApp stay silent until the chat sends a five-minute code shown on this Mac. Five wrong guesses lock pairing. A request is accepted only with a valid platform signature from the paired owner. iMessage pairs by the handle the owner names. `heron channel status` shows what is paired. A live connection still needs the owner's own app credentials.
- Siri and Shortcuts can ask Heron with "Ask Heron …". A step that needs approval is parked at the Mac, and the shortcut cannot approve it.
- Phone alerts have a priority, quiet hours (`22:00-07:00` style, off until set), and a half-hour dedupe. A high alert is still sent during quiet hours. After a long quiet gap the scheduler starts jobs that came due, and keeps the computer awake only while a job runs. A job still running after 30 minutes is reported once.

Safety:

- After outside content, every browser click and every computer action asks, in every mode. An irreversible computer action (delete, send, Return, a link, an unlabelled button) asks even before outside content. Browsers, mail, messages, Finder, Terminal, password managers and Heron itself are refused as computer-action targets, and a password or card field is never typed into.
- A click on Buy, Pay, Place order, Checkout, or Subscribe always asks, in every mode. Heron does not pay. Card fields stay unfilled.
- A saved login can be typed into a username or password field from the macOS Keychain or the 1Password CLI. The model names the account and does not receive the secret. A password is not typed from the conversation, and a card field is never filled.
- A local reviewer, off until the owner turns it on, can turn an Allow into an Ask when a call would change something or send something out. It cannot turn an Ask into an Allow, and it does not call a model.
- An opt-in wake word, off until the owner turns it on. The phrase is matched on this computer. Hearing it opens listening. It cannot approve an action, including a spoken yes.
- A local Mac build needs the owner's own Google OAuth client ID in `HERON_GOOGLE_OAUTH_CLIENT_ID`. No shared client ID is built in. A test fails if a Google client secret or the old shared ID is committed.

Desktop and data:

- Each run lists the file edits, memories, schedules and shell commands that succeeded. `heron runs`, `GET /api/runs`, and a Runs screen in the Mac app show them, and the Runs screen can undo a run's file edits.
- On a Mac, the owner can turn on a whole-run APFS snapshot. It runs `tmutil localsnapshot` and nothing else, and the run id is not an argument. Off a Mac, no snapshot is started. The activity log's head can be exported with a signature. The signing key stays on this computer.
- The owner can take the browser window. Heron pauses and stops clicking, typing, and navigating until the owner hands it back. Giving it back lifts only the pause that the handoff set.
- `heron meeting save` stores a transcript the owner already has. The model reads it as outside content, and saving notes beside it creates no tasks. Heron does not join calls or capture audio.
- `session_search` looks through summaries kept on this computer and does not call a model. A summary from a conversation that read outside content taints the turn. The summary text is quoted.
- A profile card, "what Heron knows about me", is built only from confirmed memories. The owner can edit it. An unconfirmed fact is left out, and removing a line retires that confirmed fact.
- A Hermes folder (SOUL.md, USER.md, MEMORY.md, and skills) can be imported as proposals. Nothing is applied until the owner accepts that one item. A symlink is skipped, and the files are not executed.

## 0.3.2 — 2026-12-05

Phone:

- `/status`, `/pending` and `/mute` answer only the paired chat and do not repeat message content. After a reconnect, messages older than 15 minutes are held until `/catchup`. A pairing code lasts 5 minutes, and pairing a chat again waits for confirmation on this computer.
- Telegram approval buttons are bound to one action. Allow once and Deny carry an approval id and an HMAC of that id, the chat, and a 10-minute expiry. A replay, a different chat, or an expired button is rejected. Only a local state write or a write inside the working folder can be allowed from the phone. High-risk actions and anything after outside content say to approve them at the Mac. An allow writes an `approved-via-phone` audit row.
- A Telegram turn uses the stricter of the desktop permission mode and that channel's ceiling. The ceiling defaults to ask and cannot be yolo, so a yolo desktop still asks before a phone shell. Ceilings are saved from the desktop settings endpoint. Accepted risk C35-8 is retired. The risk notice is version 2, so it shows again.
- The Telegram gateway keeps a durable outbox, fails closed when pairing cannot be revoked, and does not replay a detached turn after the pairing changes.
- A high-risk or post-taint phone ask is parked in the desktop approval queue. The phone is told it is waiting for approval at the Mac and is not given a button that can approve it. Approving it on the Mac lets that phone turn do the action once.

Safety:

- A pure security-invariants test checks every surface, mode, taint flag, and effect. A tainted state change or egress is never allowed through, and a decider that skips that rule fails the same check.
- Bundled SQLite is the one shipped with rusqlite 0.43, which closes RUSTSEC-2026-0459 (a crafted `-wal` file could disclose uninitialised memory on restore).
- Test builds refuse to open the real `~/.heron` directory. A fixture that created a SQLite trigger named `no_nevers` had been able to land in the account's own database when a test resolved `HERON_HOME` or the account home.
- Only the owner's own events, MCP servers pinned in `mcp.trusted`, and confirmed memories are trusted. Ask rules force a prompt in every mode. Credential reads are named in the activity log. Web fetch fails closed on DNS, proxy and redirect tricks. Command sandboxing no longer follows a wrapper that is earlier on `PATH`.
- Facts Heron learns on its own are saved unconfirmed. They are not core memories, and they cannot confirm or retire an outside memory, until the owner confirms them.
- An unattended job uses the configured provider, or waits with an inbox note. It is not sent to OpenRouter when that is not the configured provider, or when the HTTP endpoint has no API key. Doctor and `/state` report an API key only when one would be sent.
- `doctor` reports leftover damaged deny rules and points at `heron doctor --clear-damaged-nevers`. It does not fail when the current rules are sound. The test guard that refuses the real `~/.heron` directory also covers the OAuth tests.
- Deleting a conversation also removes its agent binding and taint mark. The activity log stays.
- Outbound network destinations are written to an append-only ledger (`host`, surface, agent, session, bytes, allowed or denied, approval id). `GET /api/egress` and `heron egress` show it.
- Conversation text, approval text, and activity-log arguments in `heron.db` are encrypted with a key kept in the macOS Keychain or Windows Credential Manager (an owner-only `db.key` file where that store is not available). The database file stays ordinary SQLite, so backup, restore, migrations, and full-text search keep working. An older plaintext copy still opens. Format 7 rewrites those rows after the usual pre-upgrade snapshot, so restoring that snapshot brings the previous file back.

Desktop:

- The macOS app shows the accepted-risk notice before the first conversation.
- An Agents screen lists, adds and archives named agents, each with its own ceiling and voice. The composer can pick an agent, and a message that names one is routed to it.
- Talk, voice settings and per-agent voices. Kokoro is the recommended voice. Pocket TTS speaks when that voice is selected, and only a voice model whose checksum matches is kept. Microphone audio stays in memory and off the approval path. A voice whose speech engine is not linked into this build is rejected.
- A Keychain read runs off the main thread. The local endpoint starts without waiting for it.
- SwiftUI tests remove their temporary UserDefaults suites when they finish.
- A run's file writes and edits can be put back with `heron undo-run` or `POST /api/runs/{run_id}/undo-files`. Restore goes newest first and stops at a file changed afterwards, unless that file's confirmation is given. A run that is still going is refused. The activity log gains one row, and the model is not given an undo tool.
- A live activity timeline. Reminders can be paused without deleting them, and a task can be renamed from the list.
- The window wraps long text, keeps the starter buttons and category chips inside the frame, and draws the dusk theme, motion and a command palette.

Accounts and connectors:

- Several Google and Microsoft accounts can be connected. Settings can connect sources, re-run setup, and show the active model.
- v1 Tier 1 CLIs are Claude Code (`claude-cli`) and Codex (`codex-cli`). OpenCode (`opencode-cli`) is not configured or tested yet in v1 and is labelled experimental: it passed the containment check, but its task gate has not been run.

## 0.3.1 — 2026-11-14

macOS packaging fix:

- The macOS bundle shipped the CLI as `Contents/MacOS/heron`, which is the same file as the desktop executable `Heron` on the default case-insensitive macOS filesystem. The CLI silently overwrote the desktop binary, so double-clicking the app showed nothing and the bundle contained no GUI at all. The CLI now ships as `heron-cli` inside the bundle (matching the Windows name `heron-cli.exe`), and the build fails if the two executables ever come out identical again.
- The macOS installer (`scripts/install.sh`) now links `~/.local/bin/heron` to the renamed `heron-cli` binary inside the bundle.

## 0.3.0 — 2026-11-14

Native desktop beta (Slint):

- Replaced the old embedded webview desktop window with a native Slint window on macOS, Windows, and Linux. Heron's local, loopback-only Axum backend and per-launch bridge token remain in place.
- Wired the Chat, Views, and Setup components into one compiled Slint root, replacing the temporary shell placeholders.
- Chat now includes conversation history and session switching, streamed replies with turn correlation (including late memory-learning events), cancellation, saved session replay, tool-step and approval cards, copy, link opening, and undo feedback.
- Added native views for memory, tasks, reminders, awareness, activity, and usage with sidebar updates. Delivered reminders are marked read only when the Reminders view is opened, not on app startup. Acknowledging a completed suggestion does not execute it again.
- Native onboarding and settings support local models, OpenAI-compatible endpoints, and configured subscription CLIs (including Claude and Codex). CLI selection does not install or authenticate a provider; sign in to the relevant CLI yourself. Optional profile questions can be skipped.
- Confirmation prompts guard Unrestricted mode, awareness takeover, and deletion of observed information. Server-side permission enforcement remains authoritative.
- Refined cross-platform Slint packaging and added Linux installer smoke tests, bridge/SSE tests, and CI checks on all three operating systems.

Known beta limitations:

- Windows binaries are not Authenticode signed; macOS uses an ad-hoc signature rather than Developer ID notarization. Follow the operating system's documented manual-open flow if prompted.
- The release workflow verifies compilation and automated tests, but full manual native GUI installation and interaction testing on end-user machines remains outstanding. This is a beta, not a production qualification.
- Neural memory is an optional feature, not bundled into the default desktop installers.
- User data stays in the local Heron directory across reinstallations; make a copy before testing major upgrades.

## 0.2.0 — 2026-11-13

Subscription CLIs instead of an API key:

- Heron can now use the AI CLIs you already pay for (Claude Code, Codex, OpenCode, Cursor, Grok, Gemini, Cline, Copilot, Qwen, Antigravity and more) instead of needing an API key. Set the provider in Settings or with `HERON_PROVIDER`, log in with the CLI itself, and Heron uses your subscription.
- Heron never sees or stores the CLI's login. The CLI runs with its own tools switched off, in a private temporary folder, and Heron keeps its own approvals, permissions and audit.
- `heron providers` lists which CLIs are installed and logged in; `heron doctor` checks the one you picked.

Permission system (behaviour changes):

- Every tool call is now classified as one of ten effects (reads, changes to Heron's own notes, file changes, secret reads, running programs, reading the web, sending something out, changing something elsewhere, destructive, forbidden) and decided in one place.
- **Read-only mode is read-only for everything.** It used to stop file changes and commands but still let Heron save memories, add tasks and schedule jobs. It now refuses all of those.
- **"Unrestricted" no longer switches off the outside-content rule.** After a web page, email or connected app's output is in a conversation, changes and anything Heron sends out need your approval in every mode.
- **Web searches are no longer exempt.** After outside content, a search asks too. "Allow searches for this conversation" lets research continue without a prompt per query.
- **Only addresses you typed count as yours.** An address that arrived inside a page or a tool's result is asked about before it is opened. Expect more prompts in research tasks than before.
- Reading a file that may hold secrets always asks, even in unrestricted mode.
- Pressing buttons and typing in the browser, and unknown connected-app tools, ask in auto mode as well as ask mode.
- Other apps calling Heron over MCP go through the same rules; they used to bypass them.
- Approving a waiting request from two places at once can no longer carry it out twice, and a request interrupted by a restart is shown as "outcome unknown" instead of being repeated.
- Engineering documents (threat model, remediation matrix, decisions, qualification) are in `docs/engineering/`.

Durability and isolation:

- **Undo will not overwrite your edits.** If a file has been changed, replaced or removed since Heron edited it, undo says so and touches nothing. You can restore anyway; the version that was there is saved beside the file first. A saved copy never replaces an earlier one, and keeps the file's own permissions. "Restore anyway" applies only to the change you were asked about: if Heron has changed something else in the meantime, nothing is restored and you are asked again.
- File changes are written in one step, so a crash or a full disk cannot leave half a file.
- Only one Heron on the computer runs reminders and scheduled jobs. A second one waits and takes over if the first stops, and running a terminal command such as `heron inbox` while the app is open no longer reports the app's running jobs as interrupted.
- A scheduled job can no longer be started twice for the same time, and a job that was running when Heron stopped is reported in the inbox as "not known whether it finished" instead of disappearing. It is not repeated automatically.
- **Commands Heron runs no longer see your whole environment.** They get paths, language settings and toolchain locations; tokens and cloud keys are withheld. If a command needs one, add its name to `shell_env` under `[agent]`. The variable that holds the model's key is never passed, even if listed. This applies to commands Heron runs itself; your own `notify_command` and connected MCP programs still start with the full environment.

Your data across upgrades:

- **Heron saves a copy of your data before it upgrades it.** The data now carries a format number. When a newer Heron opens older data it first checks it for damage, saves a complete copy in the `backups` folder in Heron's home, and then upgrades in one step that either finishes or changes nothing. The three most recent of these copies are kept.
- **A newer version's data is never opened by an older Heron.** From this version on, Heron refuses data in a format it does not understand and leaves it untouched, instead of guessing.
- **Backup and restore.** `heron backup` (or "Save a copy of my data" in Settings) saves everything in the database while Heron keeps running. `heron restore <file>` puts a copy back; what was there is saved first, so a restore can itself be undone. If your data is damaged, a restore still works: the damaged file is moved to the `backups` folder as it is, not deleted. Settings and saved keys are separate files and are not part of a copy. Copies are not encrypted.
- Saving settings can no longer leave a cut-off settings file: the new file replaces the old one in a single step, and the settings from before the last save are kept as `config.toml.previous`.
- `heron doctor` now reports the data format and whether the database passes its integrity check.
- Piping a command into `head` (for example `heron audit | head`) no longer prints a crash report.

Found by the first runs against a real AI model (a free reasoning model through OpenRouter):

- Models that think before answering no longer come back empty: every request leaves room for the thinking as well as the answer, and a reply that is all thinking is reported as such instead of being retried.
- When nobody is present to approve a change, Heron now tells the model the real reason (outside content is in the conversation, or the action is risky), so the advice it passes on is right. It used to suggest switching mode, which would not have helped.
- Reminders understand days of the week: "weekdays 9:00", "every weekday at 9am", "every Friday at 4pm", "weekends 10:00".
- Setting a reminder no longer also saves a memory saying that a reminder was set.
- Releases no longer include the interface file as a download.

Token awareness:

- A Usage page (and `heron usage`): tokens used today and this month, what is left of your own daily and monthly limits, a projection for the month, a 30-day chart, a breakdown by model, and remaining OpenRouter credit where that applies. Every model call is recorded; where a provider reports no counts they are estimated.
- Economy behaviour as the allowance runs down: fewer steps and shorter answers at a quarter left; the cheapest model and no self-started work near the end. Heron always still answers you.
- Model routing: with a cheaper model configured, short simple requests go to it, and a request that turns out to need real work moves to the main model after two steps. The conversation shows which model is answering and why.
- Approval prompts have a middle choice, "Allow for this conversation", between once and always. It is never offered for risky actions or after outside content has been read, and it ends with the conversation.
- A written comparison with Hark Pro, Muse, Grok Bot, Dots and Claude Duet (docs/COMPARISON.md), from public sources.

Interface, checked against the Web Interface Guidelines and a review of chat-interface practice:

- While Heron works you can see it: a "thinking" indicator between steps, a cursor on the reply as it is written, and no stray symbols from half-arrived formatting.
- The page no longer pulls you to the bottom while you are reading earlier text; a "Newest message" button takes you back.
- Finished replies have a Copy button. Reminders read "Every weekday at 9:00 AM" instead of a cron pattern. The folder line shows the folder's name, not its whole location.
- Smaller things: new messages ease in, buttons respond to a press, text wraps without orphans, the composer clears the phone's home bar, the browser's toolbar colour matches the page, and the phone layout no longer truncates the title.

## 0.1.0 — first beta

The first public beta of Heron, a personal AI agent that runs on your own computer.

**What is in it**

- Desktop app for macOS, Windows and Linux, plus a command-line interface.
- Works with any OpenAI-compatible model service (OpenRouter, OpenAI) or a model running locally (Ollama, LM Studio). A built-in demo mode needs no key.
- Onboarding that gets to know you: tell Heron about yourself, let it look around your computer, and connect notes, a calendar (ICS link) and email (read-only).
- Long-term memory that keeps history when facts change, and holds facts picked up from outside sources as unconfirmed until you confirm them.
- Background awareness of what you are working on, and a proactivity dial: only when asked, suggest, prepare ahead, or take over within limits.
- Tasks, reminders and recurring jobs with per-job permissions.
- Use it from your phone through Telegram, paired to a single chat.
- Safety: four permission modes, approval for anything that changes state once outside content is in a conversation, undo for file changes, an activity log, keys in the operating system's credential store, and a daily cap on self-started work.
- Extensible through MCP connectors and skills, including skills Heron writes itself with your approval.
- An editable personality, changed in Settings or just by asking.
- "Waiting for you": steps that needed approval while you were away are kept, not lost, and can be run later with one click.
- Jobs that react to events (a file changing, an email arriving) as well as times; watches that speak up only when needed.
- A Today summary and one-click day prep; per-ability permission switches; a pause-everything switch.
- A tamper-evident, append-only activity log; picking up a reply that was cut short.
- Commands run inside an operating-system sandbox on Linux (bubblewrap) and macOS (Seatbelt).
- Automations: recurring jobs made of fixed steps (tool, ask, agent, if, for_each, set, notify, stop) that run without the AI model unless a step needs it, with templates, per-step retry, a step-by-step run record and "Run now". Heron builds them on request and you approve the outline.
- Optional neural memory search (build feature `neural`): finds facts by meaning, fused with the typo-tolerant built-in method. In the built-in test the right fact is in the top three for 33 of 34 questions (30 of 34 without it), and ranked first for 31 (28 without it).
- Memory takes a fixed share of the prompt however large it grows; sub-agents get a smaller step allowance; a provider's Retry-After is respected; model calls can be recorded and replayed for tests.
- Browser control: Heron can open pages in a real browser on your computer (Chrome, Edge, Chromium or Brave), follow links, fill in forms and press buttons, using its own separate profile. Typing and pressing buttons ask first.
- Hardening from code review before release:
  - After outside content is read, fetching any web address that was not already in the conversation needs approval (not only addresses with a query), as do connected apps' tools and scheduling a job; this now applies in read-only mode too. Facts saved in such a conversation are unconfirmed, and automatic learning uses only your own words.
  - Web requests refuse internal addresses at the moment of connecting, which closes DNS rebinding and redirects to internal names; NAT64, 6to4 and other IPv4-in-IPv6 addresses are recognised.
  - "Read-only" commands are checked by their arguments as well as their name (`sort -o`, `rg --pre`, `git branch NAME`, `/proc/.../environ`, variables that may hold secrets), and a standing "always allow" for one command no longer covers anything chained after it. "Always" is not offered for risky actions.
  - Command output is capped while it is read, so a command that prints without end cannot exhaust memory.
  - Telegram pairing uses a longer code, locks after five wrong guesses until you look at the new code in the app, and `/stop` halts a reply that is waiting on a yes or no. Reconnecting or replacing the bot token restarts the single gateway.
  - The fallback secrets file is written atomically, never overwritten when damaged, and saves are serialised; a failed removal from the credential store is reported.
  - The model client reads non-streamed replies, bounds line length and tool-call positions, rejects replies cut off before their end, and no longer switches to a fallback model after part of a reply has been shown.
  - Work Heron starts on its own re-checks the daily allowance before each piece, stops when it is used up, and takes fewer steps.
  - Calendar repeats keep their local time across clock changes and honour COUNT and EXDATE; cron times in the repeated autumn hour are always in the future.
  - Smaller fixes: MCP tool fingerprints use SHA-256; `heron chat --continue` skips empty conversations; links open in the browser on Windows; installers replace running files safely and keep the Windows uninstaller.

**Known limits of this beta**

- Not yet tested with real users. It was built and tested with automated tests and stand-ins for model, mail, calendar and Telegram services; the first runs against a real model came after this release (see Unreleased).
- The apps are not code-signed, so macOS and Windows show a warning on first launch.
- No command sandbox on Windows; no voice, mobile app, email sending or calendar writing. Browser control reads pages as text, without screenshots.
- Outlook.com and Microsoft 365 mail cannot be connected.

See the README for the full list.
