# Changelog

## Unreleased

- The Mac app has five places instead of a long list: **Home**, **Chat**, **Projects**, **Agents** and **Office**. Every page is still there, inside the place it belongs to. See [Finding your way](docs/features/finding-things.md).
- One search for everything, with ⌘K: pages, chats, files, people, agents and every setting. It knows the pages by their old names too. It also does small things, such as “remind me to pay the internet on Friday” or “dark mode”. Its last line always asks Heron.
- **Home** shows what needs you, what runs and what is done today, with your day and a small card for your money beside it. An eye hides the amounts. When work finishes while you look, Heron catches a fish.
- Settings open in the window, not in one of their own. **Simple** has the ten choices most people need, **Advanced** has everything.
- In a chat, the top line says who you talk to and which project it belongs to. Your other chats are beside it.
- Choices side by side look the same on every page, and pages change more smoothly.
- On Mac, **Projects** in the sidebar keeps what belongs together in one place: what waits for you, the chats, what was made in them, and notes every chat there should know. Start new work from its page, or add chats you already have. **Put it together** writes one page from everything in the project. See [Projects](docs/features/projects.md).
- Heron makes projects by itself from your sessions in Claude Code, Codex and other AI tools, once AI sessions may find them. Sessions in the same repository or folder come together, and one click removes a project without touching the sessions. If you allow it, Heron's AI names them, joins what is clearly one project and asks when it is not sure.
- Philippine banks and e-wallets are connected where your other accounts are: on Mac in Settings › Connectors, in the browser on the Plugins page. The switch for statements from your mail, the passwords of locked files and the files Heron did not add moved there. The accounts stay on the Bills page, called **Money** on the Mac.
- On the Mac, buttons, menus, pop-ups and the run list now follow Settings › Look › Text size as well. Up to size M they look as before. Only pop-ups on macOS 14 stay as they were.
- On iPhone, the largest text sizes no longer push signs out of their buttons. The catch book gives its pages and notes more room, and a question's buttons stay within reach.
- Crypto on **Money** on the Mac and on the **Bills** page in the browser. Connect Coins.ph, Binance, Kraken, Coinbase, OKX or Bybit with a key that can't withdraw, or a wallet such as Phantom by its public address. See what you have, get price alerts, and ask how a coin has done. Trade at Coins.ph and Binance with practice money first, then with your yes to each trade, limits for a trade and a day, and a switch that stops everything. Heron also prepares swaps on decentralized exchanges, which you sign in your own wallet. See [Crypto](docs/features/crypto.md).
- Sign in to Claude Code or Codex from Heron: press **Sign in** next to it in Settings › AI accounts or when you first set Heron
  up. Its own page opens in your browser, and Heron never sees your password.
- In your Inbox and on Home, results read as plain words instead of raw formatting. Steps that wait for you name the command first and its folder after it, so several from one folder can be told apart.
- The Inbox no longer shows a waiting step again in place of a suggestion or a result.
- **Schedules** say when a job runs in words, such as “Weekdays at 08:30”, where they showed a code before.
- **Improving itself** says what its buttons do: **Tidy memories**, **Suggest skills** or **Do both**.
- The Window menu opens the main window (⌘0), and the offer to pair your iPhone goes away once one is paired.

## 0.4.4 — 2027-01-02

- What this list says about the iPhone comes with its next version.
- A simpler Agents page on Mac and in the browser. Say what you want done, and Heron picks the agent or the team for it and tells you who does what before you start. You can still choose the team yourself, ask several AIs or pick one agent.
- Click any agent, your main one too, to see its profile: who it is, what it may do and its latest work, with menus for its AI provider and model.
- Describe who you need and Heron fills in the new agent, or say what to change about one. You see everything first, and nothing is saved until you say so.
- You can rename an agent. An archived agent can come back as it was.
- On Mac, a notification tells you when Heron stops to ask something while you look at something else. It says who asks, not what about. Click it to open that question. It goes away when you answer, also on another device. See [When Heron needs you](docs/features/needs-you.md).
- The menu bar panel also lists the question of the open chat.
- On iPhone, a tapped question opens that question. Settings says when notifications are off or could not be set up, and Settings › Phone on the Mac names a phone that gets none.
- In quiet hours, notifications on the Mac arrive without a sound, except urgent ones. On iPhone, a step that was put aside for you is silent then too.
- A job that keeps failing tells you the first time and then once a day, not at every run.
- A step from a chat that waits in the Inbox names the chat, not a job called “user”.
- Simple reminders ("remind me to call mum at 5") now arrive on time without using your AI model or subscription, also ones you saved earlier. Reminders that need something looked up or done still use the model.
- A morning call set inside your quiet hours now comes when they end, and Settings says so next to the time. Before, a call more than 90 minutes before the end of quiet hours never came.
- On a server, `sudo setup.sh timezone Europe/Berlin` sets the time zone for "every day at 8", the morning brief and quiet hours. The script says which zone is in use.
- **Launch Heron at login** is now called **Keep schedules running after I quit**, which is what it does. Its text no longer contradicts the one above it.
- Click the Mac's notification about a job that waits for your yes to open that step.
- Agents can look things up at the same time. When a question splits into parts that only need reading or research, Heron sends out up to four agents or helpers at once and combines their reports. They can't change anything, they ask you one after another, and your spending limits hold. See [Agents and teams](docs/features/agent-teams.md#all-your-agents-in-one-chat).
- Your chat stays free during longer research. Heron sends agents off in the background, and when all have ended it gives you one answer in the same chat. With "Keep working while I'm away" on, the research goes on after a restart or a usage limit. See [Agents and teams](docs/features/agent-teams.md#research-in-the-background).
- New, switched off: Heron can think harder on hard questions. With `thinking_effort = "auto"` in the config file, a hard request you typed goes to Claude at high effort; outside content can never raise it. In our test with Sonnet 5.6 it cost 8% more on those requests and brought no better answers, so it is off unless you switch it on. See [How hard Heron thinks](docs/features/thinking-effort.md).
- Heron keeps short [lessons from finished jobs](docs/features/lessons.md): what failed, what worked, what to skip next time. A new lesson waits under To check in Memories, and only the ones you confirm are used. Conversations with outside content teach nothing.
- Heron can read its own code. Ask how it works inside, what is new, or how it is built, published and updated, and it answers from the version you are running. See [Heron knows itself](docs/features/self-knowledge.md).
- Heron can change its own code when you ask for something it can't do. The Evolution page on the Mac has a place to choose the folder with its code. Each change starts from the newest published code, in a separate copy, and has to pass Heron's security tests. You see every line before it goes anywhere. See [Heron changes its own code](docs/features/own-code.md).
- Heron refuses a change to itself that touches its permissions, its sandbox, its memory rules, its security tests, its packages or how it is released.
- The Evolution page is shorter: what Heron is changing, what it couldn't do, and what waits for you. Everything else is under Details.
- Connect Telegram in the Mac app: paste your bot's token in Settings › Phone, scan one code and press Start. See [Telegram, models on your Mac, and heads-ups](docs/features/easy-setup.md).
- Use a model that runs on your Mac. Heron finds Ollama and LM Studio by itself, in Settings › Model and when you first set it up, and gives the model enough room for its instructions.
- Settings › General has switches for the morning brief, meetings, urgent email and quiet hours. Turning on Agent Link for the first time turns the first three on, as its page says.
- The "Phone connection" line in Settings is gone. It only ever meant Telegram, and said "Not connected" with an iPhone paired.
- The button about schedules under "Keep working while I'm away" opens the page that has the switch.
- **How well I know you**, in Memory on the Mac: Heron guesses how you answer its questions, without seeing your answer, and shows how often it is right compared with always guessing yes. It is off until you start it, keeps to a daily limit you choose, and a guess never sends, approves or pays anything. See [How well I know you](docs/features/how-well-i-know-you.md).
- See what came in and went out of your Philippine bank and e-wallet accounts. Add a statement from GCash, Maya, BDO, BPI or another bank on the Bills page, as a PDF (also a locked one) or CSV. It is read on your computer without AI, and your password for the file is not kept. You choose whether conversations may use it. See [Statements](docs/features/statements.md).
- Heron can find these statements in your Gmail, Outlook or other mailbox and add them by itself. Turn on **Add statements from my mail** on the Bills page. It opens only files whose sender your mail server confirmed, and asks for the password of a locked one.
- Bills finds mail about an SOA, eSOA, eStatement or eBill, and reads amounts written like P1,234.50.
- On iPhone, the [Mobile Office](docs/features/phone.md) is your team's office, as on the Mac: every agent has a desk of its own, works there when it has a job, comes to the gold mat when it waits for you, and takes a break when it is free. It has the furniture you arranged on the Mac. Move the room with a finger and pinch to come closer. A name with an arrow at the edge leads to whoever is out of sight.
- On Mac, choosing a Mobile Office room keeps the whole team in the [office](docs/features/office.md), at their desks, in that room's style. Before, only the main agent was there.
- On iPhone and Mac, up to four of your other agents stand beside your main one on the outdoor floors. Their names stay clear of the "Unrestricted mode" notice, and a tap on one opens what you can do with it. The clock and the battery stay readable in front of dark walls.
- When you feed Heron, you see it eat: the treat comes to its mouth, loses a bite three times, and is gone. This now also works on the lake on iPhone and in the team's office on Mac, where no food was shown before. All eleven characters eat this way. The feeding panel says which treat was the last one, not the "favourite". See [Feed treat](docs/features/phone.md#feed-treat).
- There is one focus timer. The lake, the office and the iPhone show the same one, and you can pause or stop it from any of them. A focus you finish on the iPhone while it is away from your Mac still counts.
- Focus days add up and are never lost. Everything that has grown on your lake stays.
- While you focus, Heron reads beside you. Fishing now always means that Heron is working, and sleeping that your computer can't be reached.
- In the office, the coffee mug starts a break, a newspaper on the desk brings the morning briefing, and the lamp switches its light.
- The office and the iPhone say why it rains. The iPhone's lake has the same rain and snow as the Mac's.
- An agent's level rises only for jobs that made or changed something. Levels you have stay.
- On iPhone, every hat is free to wear, as on the Mac.
- With more than twelve agents, the office always shows the ones that wait for you.
- On Mac, the lake, calls and the office move evenly on every screen, also on one that shows 100 or 144 pictures a second. Today, calls, the office, visits and the recap open without waiting for their 3D place, and a page that lies under a call or the recap stops drawing. A long answer no longer slows down everything that moves while its words arrive.
- On iPhone, the lake opens and changes its place without standing still: the 3D place is built while you can already tap, and the last one stays until the next is there. The view from the office's windows comes in the same way.
- On Mac, the first line on Today counts the same open questions as the list below it. Before, it could say that nothing was waiting for you above a step that was.
- VoiceOver names the menu for choosing the company of an API key.
- On Mac, a page you left before it had loaded no longer shows “The operation couldn't be completed. (Swift.CancellationError error 1.)”, as Team chats on the Agents page did. The iPhone's list of other AI tools' sessions had the same fault.
- Words are larger everywhere in the Mac app, on the iPhone and in the browser, also the names in the office and on the lake. On the Mac, Settings › Appearance › Text size now changes the words on every page; before, it changed only the replies. Menus and some buttons keep the size macOS gives them. The iPhone keeps following the text size in iOS Settings.

## 0.4.3 — 2027-01-02

- On Mac, Agent Link uses the camera and listens again after music or a video has played. Heron took the moving bars macOS shows beside a playing song for a call, and kept both off.
- Settings › Agent Link says whether Heron can see and hear you, and if not, why. It also says why macOS may not ask for the camera and microphone again.
- With a MacBook's lid closed, Talk, calls and hands-free listening say that its microphone is off, instead of hearing nothing.
- Talk, calls and live practice on Mac understand you again. The echo canceller delivers the microphone's sound on several channels, and speech recognition heard only silence in it.
- Hands-free listening on Mac knows the names of your agents, so it mishears them less. When you are alone in view of the camera, Heron also answers to what its name is often taken for, such as "Karen, what time is it?". See [Agent Link](docs/features/agent-link.md).
- The sentences you read aloud to enroll your voice are no longer taken as requests. Settings offers enrolling only while Heron can see and hear you.
- Live practice says that the MacBook's lid is closed before the paid part begins.
- Enrolling your voice stops when the microphone picks up no sound. Before, silence could be saved as your voice.
- Gmail, Google Calendar and Outlook sign-in works with a Google or Microsoft app of your own. Settings › Connections › **Set up Google sign-in…** or **Set up Microsoft sign-in…** shows how and takes its client ID, and for Google its secret. Only your password store keeps them. Google Drive file search asks for its secret too. See [Connecting accounts](docs/oauth-integrations.md).
- On Mac, Settings › General shows your version, a **Check for Updates…** button, when Heron last looked, and a switch for the daily check.
- With **Launch Heron at login** on, the Mac app no longer says that another Heron runs your schedules after you quit and open it again. The login item finishes the job it is in, steps back while Heron is open, and takes over when you quit. So split-up jobs, looking after pull requests and refreshing your file search go on while it is open.
- Fewer questions while Heron works in a project. Commands that only look at files, also several joined in one line, run without a question in the folders Heron may work in. In another folder Heron asks once, says that it only reads, and "Always allow" opens that project for reading.
- On a Mac, "Always allow" for a command in a project now covers ordinary commands in that whole project folder, not only the same programs. Heron still asks before a command that deletes, installs, publishes, pushes with git or names a password file. See [Always allow](docs/features/always-allow.md).
- Command all your agents from one chat. Every agent now knows who else is on the team. In a chat with your main agent, say "ask everyone to…", or start with `@Name`, and it hands out the work and gives you each answer there. Each agent works on its own model and within its own limits, and a permission card names the one who asks. Pictures, recordings and documents you send along reach the agent too, and the office shows who is working.
- With a Claude API key, a reply no longer fails with "Invalid signature in thinking block" after Heron loads a tool it needs in the middle of a conversation. Heron sends the step again and Claude answers.
- Opened from Finder or started at login, Heron now finds `node`, `npx`, Homebrew and similar tools, so Codex, Gemini CLI, MCP servers and shell commands that need them run.
- Gmail and Google Calendar under Apps and services no longer say "Connected" when you never signed in. Heron points you to Settings › Connections › Google instead. Other apps that sign in through the browser now always ask you to sign in.
- A schedule or reminder that has to wait (for example on a subscription login) now sends you a notification, once, and says where to allow it. A one-time reminder stays in the list so you can press "Run now". When you ask for a reminder in chat, Heron says right away if it will have to wait.
- A scheduled job or automation that needs your yes now says so: its notification reads "… is waiting for your yes", the Mac's Inbox number goes up and your iPhone is asked.
- After you approve a step that was waiting, its conversation now says what happened, so you see the result and Heron no longer thinks the step was not done.
- Removed advice to change a setting that does not exist when a reply is cut off, and corrected directions that named screens Heron does not have.
- When Heron can't take a camera look, it now says what to do: type the request if you spoke it, or enroll your face and voice in Settings › Agent Link if you haven't.
- On Mac, the sidebar can show all your conversations, not only the 8 newest: press **Show all**.
- On Mac, opening a conversation picks the agent it belongs to, so your reply stays in it. In a new conversation, "@Name" talks to that agent.
- The note about subscription logins under **Keep working while I'm away** now opens Settings > Model, where that switch is.
- With the next iPhone version, pairing again with the same computer keeps your jobs at places and what Heron can reach there. Jobs left behind by an earlier pairing are removed, and no longer go off.
- With the next iPhone version, pairing again with the same computer ends the old pairing's notifications, so each one no longer comes twice. If the computer can't be reached at that moment, remove the older entry in Settings, then Phone, on the computer.
- The conversations of an agent you removed stay, and you can still ask about them. Heron answers there, but it changes and runs nothing. Start a new conversation when you want something done.

## 0.4.2 — 2027-01-01

- Every permission request has an **Always allow** button on your computer, also for commands, risky actions, paying and saved logins. The card says what it covers, and a risky one asks you to confirm. You can take each one back in Settings. Your "never" and "always ask" rules still win. See [Always allow](docs/features/always-allow.md).
- "Always allow" also counts for scheduled jobs, and for steps joined in one command, such as `cd app && npm test`. A step a job left waiting can be allowed for good too.
- For paying and saved logins, "Always allow" can be held to the website you are on, or cover any site. Heron tells you each time it pays, orders or signs in without asking. Settings shows when you allowed something and when it was last used, and Heron says so when an answer could not be saved.
- On iPhone, a call can begin with Face ID, so Heron knows that it's you and talks with you as usual. It still asks before anything risky, unless you chose "Always allow" for it on your Mac, and paying always asks. This needs Face ID approvals switched on in the app, and the new Heron on both.
- Choose a model from a menu of the ones your API key offers, in Settings, for a new account and for each bot. A button gets the latest list, also on iPhone. You can still type a name.
- All eleven [characters](docs/features/avatars.md) are new sculptures in felt, knitwear and painted metal, in the office, on the lake, on calls, on visits and in the look editor. The colours, clothes, hats and glasses you chose stay. Maple in the Practice Room has finer fur and knitwear.
- On iPhone, the top bar shows more of your computer's name. With very large text, a card on a call stays short enough to see the character.
- On iPhone, a call goes straight to whoever you call and shows their face higher up. On Apple Watch the character is no longer behind the button. Names on the lake wait until the characters are there.
- In video calls and visits, the character's face stays in view, also while you type or pick a trip or a treat. What was said in a call wraps instead of being cut.
- On Mac, a new conversation keeps the files you added to its draft. Speech goes on after the sound device changes.
- Heron asks before it imports several AI sessions at once, and before it deletes more than one old conversation. You can stop an import.
- A long conversation keeps all its messages. Only the model works from a summary of the first ones. What a stopped answer had written stays too.
- Schedules keep to their times when the clocks change, and "every night at 12" means midnight. A repeating job you turn on again waits for its next time.
- Your "never" and "always ask" rules about a file hold however its path is written.
- What you ask through Siri and Shortcuts follows your normal permission mode, also while unrestricted mode is on.
- Heron leaves out passwords and keys under more names, such as `DB_PASSWORD`, from what it saves and shows in its activity log.
- Two similar facts that name different people, dates or amounts are both remembered. Heron's notes on its own errors no longer ask to be confirmed as memories.
- A calendar event of several days is listed until its last day is over.
- On iPhone, words you send again right after a lost answer are not done twice.
- The bear, the dog and the rabbit have round chins, clean lips and a clear mouth while they talk.
- The Mac download and the iPhone app are smaller: the characters' files pack better and look the same.
- The text of a reply that is cut off stays in the chat. A model that reports an overload in the middle of its answer is tried again.
- A team that stops says why in its chat, and names the bot whose account was removed.
- Files with Windows line endings can be edited over several lines and keep their endings. Heron says what to do with a PDF, Word or Excel file it can't read directly.
- A request stopped by read-only mode stays in the list until you allow it again.
- A one-time job set in the hour skipped by a clock change runs when the clock goes on. A morning brief turned on late in the day waits for tomorrow.
- The recap tells of automations, and of jobs that wait for your approval.
- Heron keeps 100 calls, as its guide says, and deletes an older one with its transcript. The memory list shows every memory.
- A local MCP server that stopped is started again on the next call, and the limits you set for it apply. Several servers no longer add up their waiting time at the start.
- A borrowed bot asks before it looks anywhere outside the working folder.
- **Your files** reads older Latin-1 text with its umlauts.
- The browser has a button to use a Claude Code or Codex version that Heron was not tested with.
- On a call, Heron treats a casual remark or a joke as small talk.
- On iPhone, the names on the lake sit just above their characters and keep off each other and off faces.
- Spending limits say whether a request without a confirmed cost was charged.
- An app being installed is still watched after one failed check, and an open sign-in step stays through a failed refresh.
- On iPhone, Heron asks before it removes something that was not sent, and closing Travel no longer keeps a place you only tried.
- In a second opinion, two voices with the same name each show their own words.
- Small scanned pages are read at full size.
- Heron merges a pull request on its own only when at least one check passed and every check is known. Skipped, missing or unread checks leave the merge to you.
- An automation stops at a command that ended with an error, and the activity log shows it as failed.
- A job or suggestion with a step that waits for your approval shows as waiting, not as done. A notice that could not be saved makes the run fail.
- Triggers no longer miss or repeat file changes when many arrive at once, or when a source can't be read for a while.
- A plan's messages reach the inbox once each, and a plan that stops early says why. A check with nothing to look for is refused and never counts as verified.
- A team takes a turn that was cut off again, so your request is not lost. When work is sent back, the next bot is told why.
- The Agents screen lists older teams too, and names the model that really answers for a bot on your Settings model.
- Heron reads the time zone in a usage-limit message, so an account is tried again at the right time.
- Restoring an older backup no longer turns on a schedule you turned off or deleted because another one looks the same.
- Heron no longer suggests the same work twice at once.
- A change you accept is built on the ones already running, and waits while another one has yet to start.
- A drafted change whose tests were not allowed to run can be drafted again once they are. The older draft makes way.
- Saving a skill replaces it whole or leaves it as it was. Heron says so when a skill is too long or one too many to be read.
- Deleting a skill takes its card and shown task with it. A new skill of the same name is left alone.
- Skill scores count a skill only when it was found and read, and a check only for the skills of its own run.
- Replies through a CLI keep repeated words, and part of a reply that ended in an error is no longer shown as the answer.
- A reply that arrives damaged is reported instead of shown with words missing, and a cut-off action is never run.
- In long chats Heron keeps what you asked for earlier, and no longer counts a failed write as a changed file. It can also read very long lines to the end.
- A conversation repaired after an interruption is saved every time.
- Pausing or cancelling a persistent run holds when a step was still under way.
- When split work can't be recorded, nothing of it is left behind.
- A new task never takes the number, or the plan, of one you deleted.
- A run's changes never show another file's earlier text. When the saved copy is gone, Heron says so.
- Saving an automation finds two steps with the same name and values that no step provides, also inside branches and loops.
- When two jobs are due together, one that reads the other's result runs after it.
- "Every 90 seconds" is refused instead of rounded, and "in 2h" keeps its time.
- A plan that asks for automatic retries is refused and says why. A plan saved as a recipe asks for the values it was started with.
- A new agent with the name of one you removed starts fresh, without its conversations and jobs.
- A shared bot is added together with its jobs or not at all, and blanks in its jobs keep their own names.
- Exact-match evaluations tell the number 5 from the text "5".
- In the browser, a message waits until every file you chose for it has loaded. A file that could not be read stays beside the message with **Try again**. Escape closes a dialog and leaves the reply running.
- In the browser, approvals answered on another device, page watches, team starts, call lines and **Mark all messages as read** recover after a slow or failed answer and are sent once. The activity log shows a decision as a decision.
- The browser saves only the spending limits you edited, also when the page loads slowly or the limit is 0. Two limits or prices saved at the same time are both kept.
- Heron no longer writes over a file you saved while it was editing it. The other version stays in Undo.
- An account keeps its key when a change to it cannot be saved. A password import does not replace a login that changed after the preview.
- **Your files** says when only part of a document was read, and numbers files with the same name in different folders apart. Your documents are read once more after this update.
- Heron does not make a backup that it could not restore, and says what is in the way.
- Search in imported conversations leaves out a tool's instructions, helper runs and internal entries. New messages in older OpenCode sessions and threads in older Zed versions are found.
- In [calls](docs/features/calls.md), an answer that the voice could not finish is written in the chat in full. A pause stops an answer that is on its way. When the notes could not be written, Heron says so and you can write them again.
- [Show Heron](docs/features/show-once.md) can check that a choice was made for the recording it is used on.
- `/catchup` on Telegram runs the waiting messages one after the other. `/stop` and `/pause` end it and keep the rest. `/new` and `/mute` say when they could not be saved.
- Slack, Discord and Teams messages keep their lines and indentation. Teams messages keep the names of other people and signs such as "<". A busy bot is no longer shown as last seen minutes ago.
- A voice recording that could not be kept whole leaves nothing behind, and you can read the page again.
- `heron inbox` marks only the messages it showed as read. `--before` shows older ones.
- Heron searches inside files of up to 256 MB and names the larger ones it left out.
- Word, PDF and slides keep struck text, and code keeps its indentation and blank lines.
- A web search result no longer shows the snippet of another one.
- The most a [second opinion](docs/features/second-opinion.md) should cost includes a comparison that another AI has to write again.
- A [page watch](docs/features/page-watches.md) keeps the currency you type with the amount.
- Two changes to Heron's character at the same time no longer leave the text and its history apart.
- An exported activity log head still checks out after more was logged.
- A login item that does not start is taken back. A snapshot that failed is tried again at the next run.
- Token economy notices no longer promise a cheaper model.
- [Connected apps](docs/features/plugins.md) and MCP servers offer all their tools, also when a list has several pages or two names are nearly the same. An app opens again after a wrong tool name. An app that is switched off is no longer suggested as ready.
- Two reads in the same Mac folder at the same time wait for one answer from macOS.
- A meeting that could not be saved no longer pushes out an older one.
- `heron link` names the port that is open. `heron doctor` ends with an error when the model does not answer.
- [Page checks](docs/features/check-own-work.md) refuse a step that does not say what to click or type.

- Mac and iPhone check the selected AI session again before continuing. A failed refresh removes stale import choices. Changed session files can be picked up even when their size and modification time stay the same on Mac.

- On Mac, you can opt into wider local search across accessible files, synced mail and calendars, saved chat summaries and allowed AI sessions. Review coverage and connected app lookups in Connections. You can stop the scan or remove its index at any time.

- The **Your files** panel shows counts from the file index and flags incomplete scans. Heron now scans beyond 20,000 documents and repairs missing summaries on refresh.

- Check the last working-folder scan, new changes and memory suggestions in Awareness. Review what goes to the model before sharing activity. Turn suggestions off without clearing your history.

- The optional Feature tour explains which controls to use on Mac, iPhone and the web. Pick a goal, see what it uses, then open its settings or leave it off. The iPhone welcome page scrolls at larger text sizes.
- On Mac, **Settings → General** now lets you turn automatic learning from chats on or off. Settings also refreshes the choice to read replies aloud after a change on iPhone.
- iPhone waits for a confirmed schedule before editing Quiet hours and explains when the phone has view-only access.
- In the browser, opening Reminders keeps unread messages unread until you choose **Mark all messages as read**.

- Browse connected apps from Mac Settings. The Mac and browser catalogs add 18 services across work, customer accounts, files and developer documentation. Each connection stays off until you choose it.
- Search Mac Mail by sender or subject, including older messages and other mailboxes. Review each search before running it. The regular inbox sync stays at up to 300 messages from the past 14 days.
- Connections now labels the information saved by **This Mac** as a system profile. **Your files** shows the folders and files indexed separately.

- The browser starts a conversation once. Draft text and messages you take back for editing stay with their chat in the current tab. A model change keeps the reply's citations and actions available.
- A schedule receipt in the browser points to the current status in Reminders. On Mac, Inbox picks up new schedule suggestions when a run ends. Searching again leaves an unchanged memory editable. If the memory changes, you can still copy your draft.
- Team runs record the starting commit of a shared project copy when available. Mac handoffs show the checked-out commit and count approvals for the team chat when its owner can be verified.

- Review schedule suggestions in the Mac Inbox. Confirm saves a disabled job. Dismiss creates no job.
- Reopening an imported conversation checks the account and project copy you selected. The Mac tracks the current team speaker and Stop action during remote turns. Browser chats show when a backup model answers.
- Memory views refresh after proposal decisions. The Mac and iPhone character editors check for paired changes during a save or reset.
- The phone checks consent before each queued send and renews notification delivery after a token change.
- Debugger comparisons distinguish evaluations with similar names. Mac handoffs distinguish a recorded project copy commit from the current pull request head.

- The browser submits each task or reminder once while a save is pending and keeps newer edits. Paused one-time jobs can resume. Completed ones need a new time. Connected reports show when a lookup resumes.
- Practice Room closes deleted transcripts on refresh and keeps long spoken answers available to edit on Mac and iPhone.
- AI sessions list a Cline or Muse transcript once when two sources point to the same file. File search keeps documents under a folder you still share.
- Expired iPhone shares free space offline and no longer appear as waiting to send.

- In the browser, switching chats keeps the displayed conversation and reply destination together. On Mac and in the browser, a file that finishes loading after you switch stays out of the new chat.
- The browser checks token limits before saving. Enter 0 to remove a token limit. Editing a limit preserves your model routing settings.
- The browser confirms the exact memory text you reviewed. A failed save keeps your draft, and a slow save leaves newer edits alone.

- The Mac office visit stage, the iPhone visit stage, the lake, calls, Dress-Up, and look pickers share one warm cinematic light: a sunlit key, a cooler fill, a golden rim, contact shadows, and HDRI on PBR materials. Camera presets keep the figure clear of sheets and the toolbar. Feathers stay tactile under Dress-Up finishes. Mobile Office walls close the sky gap without a ceiling slab, the outdoor deck reads as warm timber, and the contact shadow fades out before the quad edge ([docs/features/living-world.md](docs/features/living-world.md), [docs/features/phone.md](docs/features/phone.md), [docs/features/avatars.md](docs/features/avatars.md)).
- The iPhone lake and the names to call use the main bot's chosen name, including "Pip is on it" instead of a leftover "Heron".

AI use runs on your own provider account. No credits are included.
- A [one-time page watch](docs/features/page-watches.md) saves its result and switches off in one step. An unsuccessful manual save appears in the Inbox.
- In [Bills](docs/features/bills.md) and [Follow-ups](docs/features/follow-ups.md), late replies keep newer draft edits. A failed save or reload leaves the last confirmed mail setting visible.
- When two conversations use different providers at the same time, [the reply and activity log](docs/features/smart-routing.md) identify the provider that answered each one.
- Background recording of apps, screen text and typing stays off. [Apps to leave out](docs/features/quick-heron.md#apps-to-leave-out) lets you manage exclusions and delete earlier visits.
- When a [character](docs/features/avatars.md) needs a different part, the preview tells you what to change. You can retry a failed description.
- [Office](docs/features/living-world.md) opens the matching chat, question, job or briefing. A new chat on iPhone keeps unsent drafts with their recipients.
- The name you choose follows your bot through setup, Today, Focus, team notices, spending, second opinions, signed approval cards and iPhone Pages. Renaming it leaves past messages intact. A failed memory edit on Mac keeps your draft for another try. Once you answer a suggestion, an older view cannot change that answer or save a rule for it. All 13 team templates use the same rules on Mac and iPhone. If choosing a model fails after adding a bot, you can retry without adding the bot twice.
- AI sessions keep their source when tools have the same name. A second pass reaches older sessions, and a failed import leaves no half-saved memory. Memory Studio checks the reviewed words again before applying a choice.
- Travel, Dress-Up and feeding keep changes from the other device. A new treat plays once in the same room. The apps tell you when a change could not be saved.
- The Mac and paired iPhone check for changes to unrestricted mode. The phone shows when the mode is due to end and can retry a failed status check.
- The Mac can start a text check in Evolution. Both apps show what ran. A missing verification stays with the reply in chat history. Retrying a habit decision keeps a single disabled job.

### Getting started

- On a new computer, `heron init` writes the AI provider it found. Heron asks for a key only when the model you chose needs one.
- The Windows installer starts the new version once before it replaces the old one. A download that is not complete leaves your Heron as it was.
- Server setup says that Heron runs only when it answers at its link. The link also works with an IPv6 address.
- Setup for your own meeting server keeps the port you chose and never replaces a folder it did not make.
- Installing an AI app from Heron works on Windows again.
- A working folder is checked before it is saved. The Mac shows why a folder was refused and keeps the one you picked.
- A version that Heron built itself is no longer taken back because you opened Heron twice, or because its port was in use. When one is taken back, Heron uses the newest copy of your data from before it.
- Name your main bot during Mac setup or keep Heron. Upgrading keeps the name you already chose.
- The [Mac setup guide](docs/getting-started-mac.md#3-follow-heron-to-your-first-job) covers risks, connecting an AI, and a first job. Plan your week, review a folder, draft text, or ask your own question. Heron asks before saving. Optional steps stay on **Today**.
- The Mac guide opens when the core is ready. The sidebar groups **Activity**, **Agents**, **Runs** and **Evolution** under your bot’s name. Reopen **Find Your Way Around** from **Help**. Keyboard shortcuts stay the same.
- Browser home shows your day, pending questions and **Prep my day**. Approval cards separate one-time answers from standing permissions. Settings recognizes demo and command-line setups. Usage charts appear once you have data.
- When started from your home folder or above it, the Mac app and service default to a Heron folder in your home directory. Settings and `-C` override it. Starting the service in a project keeps that folder.
- After two failed starts or two exits within a minute, the Mac app stops retrying. Review the details and choose **Restart Heron's core** to try again.

### Bots and teams

- A long request reaches the lead of a team whole, in any script.
- Projects list all their entries, also after the first 100.
- Pinned and archived chats stay in the list, however many newer ones there are. The list says there are more only when there are.
- On the Mac, another bot name is asked for only when the name is taken.
- The Mac shows work that waits for an approval.
- Choose one of 13 [bot templates](docs/features/agent-teams.md) on Mac or iPhone. Pick a name, try another look on iPhone, or edit the role on Mac. Descriptions grant no permissions.
- Give each bot a model and adjust roles before starting a [team chat](docs/features/agent-teams.md) with two to four bots. The Orchestrator can propose a teammate for your approval on the Mac.
- On a [paired iPhone](docs/features/phone.md#several-bots-in-one-chat), tap a bot to answer first or start with `@Willow` or `Willow,`. Retrying a team message after a dropped connection delivers it once. Phone teams ask before changes.
- In a new team chat on Mac or in the browser, select **Work in its own copy of a project**. All bots share that copy until you bring changes into your Git project.
- Name bots in any writing system. Editing a bot keeps a missing voice selection. Only open tasks count toward the limit of 40. Hermes imports keep existing skills with matching names.

### Approvals and verification

- A request from a messaging channel that you approve at the Mac now runs.
- An approval request that was withdrawn is no longer shown as answered. One that still waits comes back when you open Chat again.
- When the risk notice changed, the Mac shows it before you can accept it.
- On the Mac, Return and Escape refuse what a dialog asks. An app's changed tools can be accepted with the keyboard.
- `tree` and `grep` options that Heron can't be sure about ask first.
- Commands on Linux see fewer browser profiles.
- A phone that may only look can't change anything on the computer.
- Asking Heron from Shortcuts needs an unlocked Mac.
- Heron leaves a sign-in form that would put your password in the page address.
- In a plan, the last step is no longer dropped when a private step is added.
- A paused job is called paused, not finished.
- Use [Face ID](docs/features/phone.md#allowing-with-face-id) on a paired iPhone for one eligible request at a time. Bot proposals to add teammates and financial orders, transfers, or withdrawals through connected tools require Mac approval.
- Return no longer approves a new request on Mac or in the browser. Mac cards indicate when to scroll. After a one-second delay, Escape means **Don't allow**.
- Approval cards show arguments, edits and files used by commands. They flag shortened actions. The Mac shows which files are in your working folder. Changed files or higher risk need fresh approval.
- A red notice stays on the Mac and paired iPhone while unrestricted mode is on. The mode expires after four hours by default. Turn it off sooner on the Mac.
- Heron flags missing checks and checks that passed before but now fail. A [verification warning](docs/features/self-verification.md) such as **Not verified** stays with the reply when you reopen the chat.
- Heron can [request a folder](docs/features/self-knowledge.md) such as Downloads for a single command. Approve on Mac or with Face ID on iPhone. If macOS asks separately, the phone tells you to answer on the Mac.
- Ask about [settings and connections](docs/features/self-knowledge.md) on Mac, iPhone, or a call. Broader access, listening, or spending requires approval, with Face ID on iPhone. Outside content can’t change settings. Manage keys and sign-ins in Settings.
- Heron asks before pressing most Mac dialog buttons, unreadable buttons, and labels such as **OK** or **Continue** in seven languages. **Stop** still works just before a click or keypress.
- After you approve a keypress, Heron checks the active field and clipboard again. It also excludes more mail, messaging, browser, and coding apps from Mac control.
- Browser approvals flag protected actions. **Do it** preserves suggestions while a reply is in progress. Spending limits accept thousands separators.
- Before opening a link in a message, the Mac app shows the destination site and asks for confirmation. Only HTTP and HTTPS links can open.
- Leave a Mac chat and pending requests move to **Inbox**. Return to reply. The Mac reports failed answers, changes to tasks, memories, schedules or settings, and unsuccessful attempts to pause work.
- Request a [second opinion](docs/features/second-opinion.md) in **Agents** or under the latest reply. Preview calls and costs. Two to four models answer independently, then compare answers for up to two rounds. Heron summarizes disagreements.

### Model accounts and spending

- A paid request that never left, or that the provider turned down, no longer counts against your limits. An answer you paid for is saved, also when a setting changed meanwhile.
- **Usage** in the browser lists the paid requests whose cost was never confirmed.
- When your privacy setting leaves out one account, the next one answers. With no other account, the model you chose is asked.
- Each switch to another provider is recorded with the reason the one before it failed.
- A sign-in ends when you close the browser page. A token limit has to be a usable number.
- [Smart routing](docs/features/smart-routing.md) considers the request, likely tool use and remaining token allowance. A pinned model or a bot’s own model takes priority. Outside content cannot select a stronger model.
- In **Usage**, set [daily and monthly spending limits](docs/features/spending-limits.md) plus monthly limits per bot. Heron warns at 80% and stops affected calls when estimated charges reach the limit. Subscriptions and local models are exempt.
- The local spending API tracks token use and estimated cost by bot and routine. Set daily alerts, prices and backup providers on the computer. An alert leaves hard spending limits and approval rules in force.
- At a provider usage limit, Heron can ask first or use another connected account until the original recovers. Unattended work needs separate permission to use a subscription. Spending limits still apply.
- Paste an API key in **Agents** on Mac or in the browser. Heron checks available models, suggests one when possible, and requests a test reply before keeping the account.
- Heron uses Anthropic’s native Messages API and requests prompt caching for repeated instructions, tool definitions, and parts of the conversation.
- With a compatible account, [Claude Code or Codex](docs/features/harnesses.md) can lead a bot or chat under Heron’s tool, approval, sandbox, and spending rules. Set a command that must pass before work counts as done.
- Before a reply starts, [another connected account](docs/features/agent-teams.md#when-an-account-cant-answer) can answer if yours fails. It receives your chat and attachments and may charge within spending limits. Disable switching in **Settings › Model** or set `switch_accounts = false`.
- [AXIOM](docs/axiom.md) is on by default. It shortens descriptions of rarely used tools, removes duplicate results, and stores long results from earlier requests. **Usage** shows estimated token savings and lets you disable it.

### Continuing AI sessions

- Taking over a session that can't be saved, or a `/new` that fails, leaves no empty conversation behind.
- On the Mac, a new conversation in a project is there at once, and a draft in Chat stays when another page starts a conversation. In the browser, a draft in a new conversation stays until you send it.
- Enable [AI sessions](docs/designs/session-inheritance.md) to continue local work in Heron. The receiving provider gets text marked as outside content. You can continue finished work in a separate project copy.
- Heron can read sessions from Codex, Claude Code, Claude Desktop, OpenCode, Kilo Code, Cline, Muse Code, Cursor, Grok Build, GitHub Copilot Chat, T3 Code, Qodo, Axiom, Gemini CLI, Aider, Windsurf, Continue and Zed.
- With **AI sessions** enabled, select **Unfinished AI sessions** under task suggestions to get offers to resume work. Continuing in the original tool dismisses the suggestion.

### Memory and Evolution

- Each of several memories you forgot can be brought back, for a full minute.
- A line you remove from your profile card is gone, however many facts Heron knows.
- A skill in a folder of its own can be deleted. An exported skill keeps ordinary words that only looked private.
- Plugins of a local collection are found by their own folder.
- An app that was opened whole keeps all its tools.
- Review [memory and skill proposals](docs/features/self-evolution.md), timelines, revisions and scorecards on Mac or paired iPhone. Approve, reject or undo a skill revision on Mac. If memories changed during review, refresh before deciding.
- When Heron is idle, it can flag duplicate or conflicting memories and suggest skills for repeated problems. You decide which changes to keep on Mac. Outside content stays unconfirmed.
- Start or advance a long job on the Mac or through the local API. Each step still needs the usual permissions.
- Use the skill card API to save a successful, trusted run as an editable skill. Review the redacted JSON and Markdown export before you share it.
- Editing your profile in **Settings** preserves confirmed facts that didn't fit on the card, including facts confirmed after you opened it.
- When a suggested correction replaces an older memory, the Mac and browser apps show the previous wording before you confirm the change.
- After **Forget** on Mac, **Undo** can restore the original entry, use count, dates and history for five seconds. If the service restarted, it can save the fact again without that history.

### Agent debugger

- Use the [Agent debugger](docs/features/agent-debugger.md) on Mac or paired iPhone to compare routing, tools, timing and verification. Replay saved steps and scores without repeating actions. Compare human and judge labels. Export the report or OpenTelemetry JSON. Automatic trace export stays off until you set a destination.

### Office, visits and Focus

- Choose a room or outdoor setting in [Mobile Office](docs/features/office.md). Use **Travel**, change outfits and finishes in **Dress-Up**, or give your companion a treat. A paired iPhone and Mac share visits, outfit finishes and feeding history.
- Local time and weather change the [office lighting](docs/features/living-world.md). Your companion’s beak moves with speech. Start a Focus timer on either device, check the iPhone widget or Lock Screen, and run actions from Shortcuts.
- The [lake](docs/features/lake.md) in Today and the browser changes with the hour, season and workload. Ducklings show meetings left today. Focus streaks grow the lake. **Always cheerful** clears the sky. **Reduce Motion** keeps the water still.
- Agents earn [office](docs/features/office.md) titles and levels for the work they finish most often. Levels never change permissions. Idle agents can chat using prewritten lines without calling a model.
- In [Office](docs/features/office.md) on Mac and in the browser, visit a desk or the team table, or answer requests at the gold mat. **Change the room** offers seven styles and automatic saving. Undo works while the panel stays open.
- The 3D [avatar](docs/features/avatars.md) reacts as Heron works. Describe a look and preview it before saving. Dress up a dog, fox, bear, rabbit, owl, dragon, or frog.

### iPhone and Apple Watch

- The phone asks before it continues several sessions at once.
- Changes to a page on the phone are kept until they are saved. One that the computer refused can be let go.
- The phone says so when something else answers at your computer's address. A page opens at the right computer.
- Paired phones connect again as soon as their port on the computer is free. The phone no longer rings for a call that is over.
- The focus widget says when a break ends. You can write before the slower parts of a page have loaded.
- [Pair your iPhone](docs/features/phone.md#pair-a-phone) by scanning the code in Mac **Settings › Phone** or using `heron phone pair`. Revoke each phone separately. Heron names each new AI provider and asks before sending messages.
- An [encrypted relay](docs/features/phone.md#away-from-home) connects your paired iPhone away from home while your Mac is awake and Heron is running. Both apps show the daily reset time. Set `phone_relay = ""` under `[server]` to disable it.
- Setting up [Face ID](docs/features/phone.md#allowing-with-face-id) again uses a fresh six-digit code. The existing key works until your Mac accepts its replacement. Both apps need compatible versions.
- In iPhone Settings, edit the main bot’s name and personality, adjust automatic memory and spoken Mac replies, and review estimated spending. Named bots can switch to models already connected on the Mac.
- Share text, links, PDFs, or pictures from another iPhone app. If your Mac is offline, choose **Send it later**. You can also ask about a photo you take in Heron.
- Review tasks from outside content before starting them on the iPhone lake. Heron distinguishes call speech from speech at the Mac. Saying yes aloud never approves an action.
- Tap, hold, or drag a character on the iPhone lake for different reactions. After a dive, the page it brings back stays clear of its sweater.
- [Your jobs](docs/features/phone.md) on iPhone shows active, waiting, and upcoming work. Pause jobs or run them with Face ID when required. Adjust quiet hours and add **Ask me first** rules. Remove rules on Mac.
- The Lock Screen and Dynamic Island show how many bots are working and whether they need you. Calls continue while locked if the call's Live Activity stays visible.
- Check team activity and pending requests on [Apple Watch](docs/features/phone.md#widgets-and-apple-watch). After one iPhone call, talk to a bot on the watch. Your nearby iPhone sends only the transcript to your computer.
- Use Siri or the Action button on supported iPhones to [call a bot](docs/features/phone.md#calls). Locked phones require authentication. Cards for places, pages, and files stay in chat after calls and grant no approvals.
- Create and pin a [checklist, tracker or plan](docs/features/phone.md#little-pages) as a paper boat. Recurring updates preserve checkmarks. After a save failure, including a full relay, choose **Try again** without retyping your edits.
- In [iPhone app settings](docs/features/phone.md), **What Heron can reach** has separate switches for calendar, reminders, chosen contacts, approximate location, and jobs triggered by arrival or departure. Adding events or reminders requires approval.

### Day-to-day changes

- Saving settings in the browser changes the permission mode and the working folder only when you changed them there. **Don't ask** asks you first, as it does at the top of the page.
- When a click in the browser fails, the page says so. This covers finishing setup, disconnecting the phone, tasks, and turning down a waiting request. Forgetting follow-ups found in mail asks first.
- Long replies no longer slow the browser page down while they are written.
- **Mark all messages as read** leaves alone the ones that came after the page was loaded.
- The morning brief leaves out events you declined, and later updates count every calendar change. Today counts all unread notices and new mail.
- Outlook shows your newest mail while the first reading still goes on.
- One calendar link that does not answer no longer keeps you from adding another.
- A follow-up says that your promise is due, not that it was for today. A bill you marked as yours stays in the list however many newer ones come.
- A task you reopen is no longer kept as finished.
- **Your files** finishes also when a document is locked or damaged. Search finds a folder by its name after something in it changed, and Heron says so when a folder did not open.
- Word, PDF and slide files keep the addresses of links.
- A Google file session goes on when one file is closed or Google is busy.
- Messages from Slack are read as they were typed. A forwarded `/catchup` on Telegram is not taken as your command.
- Runs that were cut off when Heron stopped are closed in the history. Replies you stopped are no longer reported as cut off.
- When a task's Linux computer can't do something, Heron says so.
- An artifact shows the text, number and history of the same version.
- When a web address could not be looked up, Heron says that, not that it is private.
- The lake says how many meetings are left when it shows fewer ducklings.
- After three matching requests that you typed, Heron can [suggest a job](docs/features/habits.md). Schedules, forwarded messages and conversations with outside content do not count.
- [Background checks](docs/features/idle.md) run less often while Heron is paused. Adding a watch, saving a job or resuming Heron wakes them up.
- Choose **Confirm** in the browser Inbox to save the job once. Turn it on in **Schedules** when you want it to run. **Dismiss** stops future offers for the same request.

### Calls and voice

- Heron checks again right before it calls you. Quiet hours, a meeting or another call that began meanwhile hold the call back.
- Heron's own voice saying a bot's name no longer moves the conversation to that bot.
- A voice that could not be prepared is tried again after ten minutes. A wake word that can never match is refused.
- Changing an agent's voice in a call keeps the new instructions you gave it. Deleting a cloned voice keeps one that is saved at the same moment.
- In practice, a stray star or bracket no longer cuts off the rest of a reply. Feedback no longer lands in a new practice after you deleted the old one.
- On the Mac, the meeting notice says how many minutes are left.
- Select **Call** or press Shift-Command-C on Mac to [talk to a bot](docs/features/voice-calls.md). Its 3D character answers aloud. Talk over it to interrupt or press Escape to minimize. Spoken replies never approve actions.
- Address a bot by name in [Talk](docs/features/talk-and-share.md) or hands-free. Talk remembers your choice until you switch or pause for ten minutes. Review team dictation before sending. Kokoro gives bots distinct voices.
- Choose each bot’s voice, including Apple’s Personal Voice for calls on iPhone. Apple silicon Macs support 54 [Kokoro voices](docs/features/voice-calls.md), including 13 bundled voices. Check sizes and languages before downloading packs to Mac.
- For [voice cloning](docs/features/voice-calls.md#clone-a-voice), an adult reads three prompts in person, starting with consent. Heron labels copies for in-app calls only and keeps recordings locally until deleted. Optional Qwen3-TTS supports ten languages.
- Parakeet transcribes each reading locally. The iPhone recorder stops at its limit. Voice settings leave active calls alone.
- Talk and calls keep working when you connect or remove headphones.
- [Practice room](docs/features/practice.md) on Mac and paired iPhone. Rehearse an interview, pitch or hard talk with one of six 3D characters. Choose text or voice, track four goals, and return to your answers and feedback on either device. All six partners blink, look around and nod as they talk. Reduce Motion keeps the portrait still. If the Mac can’t reconnect a lost microphone, it ends the voice session and tells you why.
- Talk and calls open the microphone once, however often you press while they start.
- Talk says so when the Mac has no microphone connected.
- Enable [calls from Heron](docs/features/heron-calls-you.md) in **Settings › Voice** for morning briefings, requests unanswered after ten minutes, or urgent mail from known senders. Mac and paired iPhone calls wait through quiet hours, meetings, and other apps’ microphone or camera use.
- Hands-free listening preserves playback volume and Bluetooth audio quality. On Mac, Heron yields the camera to other apps and uses notifications for unprompted alerts during playback. Talk can still lower other audio.
- In hands-free conversations, you can repeat a short phrase after Heron finishes speaking. The echo filter now compares your words only with recent playback.
- [Heron Calls](docs/features/calls.md) uses your Attendee server with Docker for Google Meet and Microsoft Teams. Zoom needs a configured Zoom app. The bot joins visibly. Notes flag truncated transcripts. Deleting a call keeps tasks you added.

### Chats and files

- Reopening a browser conversation reconnects to a reply in progress. On Mac, the answer and sources appear when complete. After a service restart, open chats and pending approvals reload.
- Ask about PDFs, Word files, slides, spreadsheets and text in [selected folders](docs/features/ask-my-files.md). Numbered citations open passages. Heron indexes locally, limits long headings, lists skipped credential files and sends relevant passages to your model.
- [Attach, drop or paste](docs/features/talk-and-share.md) pictures, recordings and documents in chat. On Mac, ⌘V accepts screenshots and Finder files. Claude Code and Codex accept pictures. **Agents** shows model support. Attachments count as outside content.
- PDFs support Western European characters. If a character won’t display, Heron suggests Word before writing the file. Each numbered list in Word starts with its own first number.
- On Mac, in the browser, or through the API, [add a message during a reply](docs/features/waiting-messages.md) for the next step or afterward. Edit or withdraw queued messages. **Stop** holds them until you act.
- Find automated runs in **Activity**, separate from your chats. Delete several chats on Mac or clean up inactive ones after 7, 30 or 90 days. Pinned chats, active runs and pending approvals stay.

### Jobs, schedules and reminders

- **Jobs** on Mac and the web includes nine ready-made jobs. Review [shared jobs and bots](docs/features/share.md) before saving. Files omit accounts, permissions, and memories. Imports ask before changes, commands, messages, and first access to private data.
- Preview an automation recipe and choose **Dry run** before importing it. Heron saves the job switched off, with no permissions.
- In Mac **Schedules**, choose **Dry run** for a saved automation or use `heron dry-run <id>`. Preview each step, approval, refusal, and stopping point without running tools or calling a model.
- [Watch a public page](docs/features/page-watches.md) for changes, matching text, or price drops. Checks use no AI. Heron can notify you or start a job you chose. Changes and sends still need your approval.
- On a [paired iPhone](docs/features/phone.md), **Run now** checks a [watched page](docs/features/page-watches.md) first. The job runs only if the page meets your condition, just as on the Mac.
- Enable [Bills](docs/features/bills.md) on Mac or the web to find renewals, price increases, and due dates in mail. Your model reads billing excerpts. Heron drafts cancellations but never pays, cancels, or sends messages.
- [Follow-ups](docs/features/follow-ups.md) on Mac and the web quotes commitments from calls. Optional mail checks track unanswered messages and close them on reply. Start work on a promise or draft a reminder to send yourself.
- [Keep working while I’m away](docs/features/keep-working.md) keeps a plugged-in Mac awake until Heron quits. At login, Heron can resume interrupted teams. Stopped teams stay stopped. Unattended subscription use requires permission.
- After 30 minutes away, the Mac recap shows finished and failed jobs, recorded actions, and each bot's report. Review pending approvals individually. Turn off automatic recaps in **Settings › General**.
- Share [your year with Heron](docs/features/while-away.md#your-year-with-heron) as a picture of finished jobs, hours worked, and bots. It omits job titles and files. Hours saved appear only with your own estimates.
- Email and calendar triggers check all connected accounts even with **Awareness** off. Heron explains missing connections. Triggers for changes to local files still require **Awareness**.
- If the model fails while checking whether an email is urgent, Heron retries up to four times, waiting longer after each failure.
- Pause schedules individually. A failed save removes the incomplete job. You can clear a task’s due date. After seven days, a completed task leaves **Done this week** and stays in your records.
- While a scheduled job uses a conversation, you can't delete it or start a second reply. Restarting Heron leaves jobs running in another instance alone.
- Finish a due task in **Today** without opening **Tasks** first. Browser settings preserve the permission you chose for reminders when you change another setting.
- Turn on **Bring me tasks**. Selected email, calendar, task, and branch details go to your model for suggestions. Review offers from Heron and your bots in **Today** or **Inbox**. Edits and sends still require approval.
- Up to three due jobs can run together. Each waits for its own previous run and any job whose results it needs. Heron reports stuck or failed jobs while other work continues.

### Browser, Mac and project tools

- Start [Show Heron](docs/features/show-once.md) to demonstrate a task on Mac. Review clicks and typed text before sending them to your model. Edit and try the steps before saving. The encrypted recording expires within 24 hours.
- Press ⌃⌥H on Mac to [review selected text](docs/features/quick-heron.md), rewrite or replace it, translate it, or draft a reply. Nothing leaves until you ask. Adjust or disable Quick Ask in **Settings › General**.
- Heron [remembers missing capabilities](docs/features/self-knowledge.md) and suggests settings, apps, or skills that could help. With local source code configured, it can propose a change for approval and review in a separate copy.
- Review 30 days of activity in **Changes** or `heron changes`. Preview [Undo](docs/features/undo.md) for supported files, skills, tasks, reminders, new memories and meeting notes. Later edits stay intact.
- Start a [project copy](docs/features/project-copies.md) from a branch on Mac, in the browser or with `heron run --copy --from <branch>`. Each chat gets a Git worktree. Review changes before bringing them back. Heron follows local project instructions.
- Ask Heron to [split a project](docs/features/project-copies.md) into up to six tasks. Approve the plan before work begins. Each task gets its own chat and copy. The original chat reports results.
- If undo stops at an edited file, Heron counts the files restored. It asks before undoing older changes it cannot verify and keeps a copy. Git fetches and pushes time out after ten minutes.
- Heron reads whole files up to 10 MiB. It refuses devices, pipes, and sockets and checks the size again as it reads.
- Retry a failed virtual machine setup on Mac. Commands run one at a time and check the whole string before typing. The previous machine image stays available until its replacement is complete.
- Each conversation gets its own browser tab. Several conversations can browse at once without moving another chat to a different page or clicking its buttons.
- Heron keeps the words in deeply nested web pages and HTML email while dropping extra formatting. It tells you when a page takes too long to read in full.
- Open [artifacts](docs/features/artifacts.md) from Mac replies or tasks. Pin items, edit documents and trackers, or restore earlier versions. Export documents to Word or PDF, trackers as CSV for Excel, and pages as HTML.
- Add [another computer](docs/features/other-computers.md) with `heron computer add`. Heron uses your existing SSH setup without installing software there. By default, each command asks and shows its destination. Stopping the reply ends the command.
- Use `heron copy look-after` for [pull requests](docs/features/pull-requests.md) Heron opened. It addresses failing checks, trusted review comments, and conflicts. Opt into `--push` and `--merge` separately. Workflow edits still need review.
- Heron can [check a project page](docs/features/check-own-work.md) in a fresh browser, click, type, and report script errors and failed requests. Access beyond servers started by the conversation requires approval for specific HTTPS hosts.
- For sign-in, a CAPTCHA or a second factor, only that run waits. The Mac names the site, explains what it needs and keeps your session. Choose **Hand back to Heron** to resume without granting approval.

### Connected apps and messaging

- The catalog lists X, Buffer, Meta Ads, Gmail, Google Calendar, Slack, Calendly, Figma, CoinGecko, and Coinbase. Connect each service you want to use.
- Connect a remote MCP server over HTTPS and limit how often each tool runs and how much it returns. On Mac, Heron starts local MCP servers only inside the required sandbox.
- After reconnecting, Telegram holds messages older than 15 minutes for `/catchup`. The Inbox reports queue outages and recovery. Unpairing clears queued replies.
- `heron channel` lists Slack, Discord and Microsoft Teams. It no longer offers iMessage or WhatsApp. New bot connections time out after 20 seconds.
- Queued chat replies wait up to a day if the server is unreachable. Other temporary failures get ten attempts. A rejected email password stops delivery and triggers an Inbox notice.
- Email resumes in batches and reports skipped mail beyond the newest 300 messages. Discord waits longer between reconnects. Default MCP limits reset hourly. A custom `max_calls` lasts until restart.
- Calendar feeds recognize Outlook, Exchange and custom time zones. Unknown zones skip timed alerts. File triggers recognize `calendar.ics`.
- Connect apps for bots and teams in [Plugins](docs/features/plugins.md) on Mac or in the browser. Review Claude plugin instructions before importing. Heron skips plugin programs, asks before changes, and supports opt-in read-only lookups.
- Calendar feeds handle changes to a single occurrence in a series. Refresh warnings remain until the feed recovers. All-day events appear in briefings but don’t count as your next meeting.

### Privacy and permissions

- Heron checks command options, paths and expanded filenames before treating a command as read-only. Unfamiliar options, filenames starting with a dash, suspected secrets and paths outside approved folders can prompt for permission.
- **Always ask** rules ignore capitalization. A rule that prompts you to review an action mentioning "invoice" now catches "Invoice" too.
- [Unrestricted mode](docs/features/unrestricted.md) lets commands run outside the sandbox in chats you type on the Mac. Enabling it requires confirmation in Mac Settings. Review the risks and remaining approval checks first.
- On Linux, bubblewrap limits access to saved credentials, shell history, sockets and Git settings. Where namespaces are available, a command sees and can stop only processes in its own sandbox.
- The browser app explains when your model receives search results from connected email, calendars, and documents. **Learn from it** sends excerpts separately to identify facts worth remembering.
- Add or import a login on the Mac [Passwords page](docs/features/passwords.md). Review imported entries and delete the plaintext export. Under **Settings › Permissions**, bind each login to an HTTPS site and a Keychain or 1Password item.
- If Heron can't decrypt a conversation, it reports the problem and leaves the messages intact. It won't save unencrypted replies while the key is unavailable.
- Saved and environment API keys stay with their original service. Enter the key again if the server address changes. Heron won't send keys over plain HTTP outside your network.
- Heron checks the site, page, frame and form destination before retrieving a saved password. Approval shows the login and site. The username can remain visible after filling a single field. Passwords stay hidden.
- Deleting a conversation removes associated long-running jobs and handoffs. After 30 days, Heron clears runs that finished, were cancelled, or exhausted their budget.
- [Slopguard](docs/slopguard.md) checks public package names, including more npm, Yarn and pip commands inside shells. Private registries, lockfiles and local paths stay out of public lookups. Installs ask by default.
- `heron bot connect` hides tokens and passwords as you type. Browser **Settings** explains when Heron keeps keys in an owner-only file because the system keychain refused them.
- With `heron run "summarize this"`, piped text counts as outside content and changes require approval. Without a separate prompt, the piped text remains your request.
- Enable [crash reports](docs/features/crash-reports.md) under **Settings › General** or with `heron crash-reports on`. Reports exclude chats, files, and keys. Review, copy, save, or delete them locally. Heron sends only the report you choose.
- Heron labels tasks **from outside content** and counts them without treating their wording as your instructions. Edit the title or notes yourself to remove the label.
- Heron treats text that commands fetch online or receive from another computer as outside content. With default permissions, later file changes and sends require approval.
- The Mac command sandbox blocks access to signing keys. With default permissions, Heron also asks before reading protected certificate files.
- Heron strips hidden characters from outside text while preserving emoji and script joiners. Approval cards spell out hidden characters in commands, such as `⟨U+202E⟩`, and omit **Always allow**. Local files stay unchanged.
- Under test isolation, temporary databases keep their keys with the test data instead of leaving entries in the system password store.
- [Agent Link](docs/features/agent-link.md) keeps face and voice templates on your Mac until you delete them or disable it. Voice recognition approves nothing. Sending a camera frame to your model requires approval every time.

### Speed and battery use

- The Mac waits for virtual machine requests instead of polling several times per second. Retries don’t deliver duplicates. In Linux guests, a timeout or background command no longer blocks the next request.
- Mac pages and calls open while Heron draws character portraits in the background. If Heron encounters an unfamiliar badge, it draws the character without it.

### Backups and upgrading

- Heron saves a copy before upgrading a 0.4.1 database. The upgrade starts at format 11. Format 19 adds skill revisions and scorecards. Format 20 adds spending and provider switch records.
- If the upgrade fails, Heron rolls back the database changes. Restoring a saved copy with this version opens it in the current format. A restore keeps the stricter spending limits and [Never rules from both copies](docs/features/backup.md).
- If a newer database or missing backup stops Heron’s core on Mac, choose **Open Backups Folder**. When Heron knows the backup path, **Copy restore command** gives you the `heron restore` command.
- To [move to another Mac](docs/features/backup.md), use **Settings › General** or `heron backup --move`. Ordinary backups need the original computer for encrypted chats. Reconnect accounts, grant permissions and [reenter secrets](docs/features/backup.md#what-is-not-in-it) after moving.
- You can read conversations again after restoring a database backup made with Heron 0.3.1 or earlier, before Heron encrypted saved messages.
- With a source checkout and verification configured, review proposed code changes in **Evolution** on Mac. Optional rebuilds check startup, keep the previous app and tell you when to reopen. Rebuilds start turned off.
- If other computers connect directly to your server, switch those clients to HTTPS before upgrading and check the certificate fingerprint. Connections on the same computer stay unchanged.
- The Mac installer asks you to quit an open copy. It checks the new app's developer signature and Apple notarization before replacing the old app.
- A second Mac copy using its own `HERON_HOME` keeps separate preferences and leaves the regular copy running. Only the regular copy can change the login item.
- The legacy Slint window, `heron-desktop`, is gone. You can still use the command-line tool, background service, native Mac app, and iPhone companion.
- See the [Heron Companion License](LICENSE) for the terms that apply starting with 0.4.2, the [previous license](LICENSE-APACHE) for earlier versions and the [third-party notices](THIRD_PARTY_NOTICES.md).
- In the office, characters celebrate only a finished job, not every answer, and in a team only those who had a turn.
- An agent no longer stays "Speaking" or "Listening to you" when the app that said so quits: the mark ends after about half a minute.
- Characters no longer jump to the ground in one step when you tap them again mid-hop or when a cheer starts or ends. The movement code can also keep two bots with the same look from moving as one, though the apps do not use that yet.
- On a call in Mobile Office or an outdoor place, on Mac and iPhone, the character's mouth now opens and closes with the words instead of hanging half open.
- On an iPhone call, Heron's own voice is not shown or sent as something you said.
- On a call, saying "okay" or "thanks" while Heron works lets it go on.
- On iPhone, the character's mouth moves while Heron speaks with your Personal Voice.
- On Mac, after sleep or a restart of Heron's core, the sidebar character shows what is really happening: it no longer stays on working or waiting, and does not miss an approval.
- On Mac, the sidebar names your open conversation only when that one is working, and says "Working…" for a scheduled job or another bot.
- On Mac, the bottom of the sidebar says "Starting…" until Heron has answered and "No model connected" when there is none, with a grey dot, and names no safety setting before it is read.
- The Mac lake, outdoor visits, the recap and your year's picture keep showing what was there while a 3D place is prepared, instead of holding the window still, and the iPhone finishes the widget's lake pictures even when the lake keeps changing; the widget's picture is sharper.
- In a 3D place on the iPhone's [lake](docs/features/phone.md), the homes are built as real things (rafts of lashed planks, canvas tents, crates, camp desks, woven rugs, lily pads and folded paper boats), and in the iPhone and Mac visit rooms of [Mobile Office](docs/features/phone.md) the window shows one of the 3D places, sunlight lies on the floor and the room's feature piece is the Mac office's furniture model.
- The lake widget, the Lock Screen cards and the [Watch](docs/features/phone.md) show your character standing by the 3D lake of the hour, and on Mac the [recap and your year's picture](docs/features/while-away.md) use that lake too, with the characters in its light.
- In the browser, the [office](docs/features/office.md) has wood grain, plaster and woven fabric, cushions and feet on the seats, soft shadows, sunlight through the windows and a painted view with depth, by day and by night.
- The [look editor](docs/features/avatars.md) stands the character on a photographer's curved backdrop with a soft shadow under its feet, in light and dark, and on Mac an [outdoor visit](docs/features/office.md) stands Heron in a real 3D place, on weathered boards, lawn, tiles, sand or snow, instead of on a flat floor under painted hills.
- On Mac, the [lake](docs/features/lake.md) on Today and behind the first-run guide is the same 3D place as on iPhone, with your Heron wading in it, water that mirrors, haze and the light of the hour; visitors, what grew and the weather still show your day.
- On Mac, the [office](docs/features/office.md)'s furniture looks like real miniature furniture, with legs, rounded edges, wood grain, woven fabric and metal, in the same colours as before.
- On Mac, sunlight comes into the [office](docs/features/office.md) through its windows, the view outside is one of the 3D places, and the room casts a soft shadow on the ground.
- On the iPhone's lake, in a 3D place, the rafts, rugs, desks and other homes have grain, wood streaks and raised wood, fabric and stone that catch the light, and darken where they meet the ground, instead of one flat colour each. The Mac's 3D office has the same relief.
- In a 3D place, on the iPhone's lake and on a Mac [call](docs/features/voice-calls.md), the characters are lit by the place and the hour, so their edges take its sky and ground instead of the same warm studio light everywhere.
- On iPhone, the lake and the seven other [places](docs/features/phone.md) stand in real 3D around the characters: a town below a roof terrace, hills, trees, dunes, mountains, still water that mirrors them, haze in the distance, and a soft background on calls. A place with your own colours or things keeps its drawn backdrop.
- On Mac, the character on a [call](docs/features/voice-calls.md) stands by the lake in 3D at the hour it is, with trees, hills and water that mirrors them, darker at night. On iPhone, the row of cards on the lake fades at its ends.
- On the iPhone's lake, names no longer cover each other or a neighbour's face. Each name sits just above its own character and follows it smoothly.
- The [look editor](docs/features/avatars.md) shows a small picture of the character on each choice of character, hair, face, clothes, hat and glasses, on Mac and iPhone.
- The Mac sidebar groups its 22 pages under four headings: Keeping track, Heron's team, Automation and Tools. Click a heading to fold it. Automation and Tools start folded and still show the page you have open. The Go menu and ⌘1 to ⌘9 reach every page as before.
- On Mac, the controls over the team room and the lake sit in frosted bars, as rounded buttons with icons.
- On Mac, a main button that can't be pressed yet is grey with readable words instead of faded, in light and dark.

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
