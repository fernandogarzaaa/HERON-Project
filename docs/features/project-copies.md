# Copies of a project

A conversation can work in its own copy of a git project. Several can then work on the same project
at the same time, and the project itself stays as it is until you decide.

## In the Mac app and the browser

On the page of a new conversation, tick "Work in its own copy of a project" and choose a folder of a
git project. Above that conversation you see how much it changed. "Look at changes" shows each file and
lets you save the changes, bring them into the project, publish them as a pull request, or throw the copy
away. "Start from" picks another branch of the project than the one it is on. If the project moved on, "Update the copy" brings the newer commits in, and when both changed the
same lines you can ask Heron to settle them. "Copies" lists every copy, with the ones that wait for you
first. In the browser, type the folder; the copies are listed on the page of a new conversation. A browser
tab stays with a conversation while it is replying, so open another tab to start a second one.

## In Terminal

```bash
cd my-project
heron run --copy "add a dark mode"      # makes a copy and works there
heron run --copy "fix the login test"   # another one, at the same time, in another terminal
heron run --copy --from feature/cart "finish it"   # start from another branch, here or on origin
heron copy                              # list the copies and what each one changed
heron copy show 3f2a --patch            # look at the changes
heron copy bring-in 3f2a                # put them in the project
```

| Command | What it does |
|---|---|
| `heron copy save <id> -m "..."` | Commits the changes on the copy's branch. The project does not change. |
| `heron copy update <id>` | Brings the project's newer commits into the copy. If both changed the same lines, those files get conflict marks and Heron can settle them in that conversation. |
| `heron copy bring-in <id>` | Saves what is not saved, then merges the branch into the branch the project is on. |
| `heron copy publish <id>` | Pushes the branch and opens a pull request with GitHub's `gh`, using your own sign-ins. The next time it updates that pull request. |
| `heron copy look-after <id>` | Lets Heron work on the pull request's failing checks and comments: [how](pull-requests.md). |
| `heron copy discard <id>` | Removes the copy and its branch. It asks for `--yes` when the project lacks some of the work. |

`<id>` is the start of the conversation's id. Go on in a copy with `heron run --session <id> "..."`.

## Split a job up

Ask Heron in an ordinary conversation to split a job on a git project, and it proposes up to six
pieces. You see every word each piece is told, and nothing starts before you approve. Each piece then
works in a conversation and a copy of its own, three at a time, with the model and agent of the
conversation that split the job. When all of them have ended you get a notification, and the first
conversation says where the whole job stands: what is ready, what failed, and in which order to bring
the pieces in. You look at each piece and bring it in under "Copies", as with any copy.

For hard work you can ask for several tries, for example "split this up, and give the parser three
tries". This needs a [check](harnesses.md#done-when-a-check-passes) on the conversation, a command only
you can set. When a piece says it is finished and the check fails, the same words go to a new
conversation with a fresh copy that knows nothing of the failed one, until one passes or the number you
approved (at most four) is used up. Each try uses your model account. Once one passes, the copies of
the failed tries are thrown away, unless something in them changed since. Their conversations stay.
When none passes, all copies stay and Heron says that the work is not done. Work that was stopped,
broke off, changed nothing or waits for your yes is not tried again.

Ask that conversation how the pieces are doing, to stop one, or to send one back with a correction
(you approve that message too). A piece asks you before risky steps like any conversation, can't split
its own work, and works only while the Heron app is running. After a restart, a piece that was working
counts as stopped, and what it changed is still in its copy.

If Heron may not use a subscription on its own (the switch in Settings), you get the notification and
the summary waits until you ask for it.

## Reopening an imported conversation

When an imported session has no new messages, **Continue** returns to its existing
conversation. It does not send the prompt again. If you pick a different account, or
ask for a copy the conversation cannot use, the Mac explains the conflict. Choose
**Continue** to read the existing history, or start a new conversation with the
account or project copy you want.

## Good to know

- A copy of another branch opens its pull request into that branch. It can be brought into the project only while the project is on that branch, or already has its work.
- The conversation is given the project's `AGENTS.md`, or else its `CLAUDE.md`, from your own local branch it started from, or from the branch the project is on when you have no such branch here. What the conversation writes in that file, or what a branch on the remote has there, counts only once it is in your own branch.
- A copy starts from the project's last commit. Files you have not committed are not in it, and Heron says how many there are.
- Files git ignores, such as installed packages and `.env`, are not in it either.
- Copies share ports, databases and other things on this computer. Two dev servers still need two ports.
- Copies live in `~/HeronCopies`. Set `[agent] copies_dir` to change that.
- Bringing in is all or nothing. If lines conflict, or a file you have not committed is in the way, the project is left as it was.
- A copy that was thrown away can be brought back with the command Heron prints. Ignored files cannot.
- Your git hooks do not run for Heron's own saves, merges and pushes, and its commits are not signed.
- It needs git 2.38 or later.

## Safety

- What you bring in is exactly what you looked at. If the copy changed in between, nothing happens and you look again.
- Permissions, approvals and the sandbox work as everywhere else, with the copy as the working folder. A step you approve later happens in the copy too.
- If a copy is missing or was thrown away, its conversation stops. It never goes on in the project instead.
- Heron never follows a `.git` the agent wrote in the copy, and never enters a repository inside it. Both could name a program to run outside the sandbox.
- Heron runs no git filter for a copy except Git LFS, because the conversation could change the script a filter names. A project whose files go through another filter (git-crypt, say) can't be copied, and Heron refuses such a file later too.
- In a copy, Git LFS uses the files this computer already has and does not go online. A file it lacks stays a pointer until you run `git lfs pull` there. Publishing does not upload new LFS files.
- Another device cannot use any of this. It is for this computer only.

## API

`GET /api/copies` lists them with `doing`: `waiting` (for you), `working` or `idle`, and `part_of`, the title of the conversation that split the work.
`POST /api/copies` `{folder?, name, branch?}` starts a conversation with a copy.
`GET /api/copies/branches?folder=` lists the branches it can start from.
`GET /api/copies/{id}` gives the changes, file by file, and a `tree`, which `save`, `bring-in` and `publish` need back.
`POST /api/copies/{id}/update` and `DELETE /api/copies/{id}?sure=true` do the rest.
A refusal has `error`: `changed`, `conflicts` (with `files`), `has_work` or `refused`.

Inside Heron, `project_copy::attach` lets other conversations work in one conversation's copy, as the
bots of a team do. They only work there. The conversation that owns the copy decides what happens to it.
