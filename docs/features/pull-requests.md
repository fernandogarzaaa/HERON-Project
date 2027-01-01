# Looking after a pull request

After Heron opened a pull request from a [copy of a project](project-copies.md), it can keep an eye
on it: work on failing checks and review comments, settle conflicts, and merge it when it is done.
It is off until you turn it on, for one pull request at a time.

## Use it

In the Mac app, open "Look at changes" in the copy's conversation. Under the pull request are three
switches: fix what checks and reviewers find, send the fixes without asking, and merge when everything
passed. In Terminal:

```bash
heron copy publish 3f2a                       # opens the pull request
heron copy look-after 3f2a                    # Heron prepares fixes, you send them
heron copy look-after 3f2a --push             # Heron sends its fixes too
heron copy look-after 3f2a --push --merge squash
heron copy look-after 3f2a --off
heron copy                                    # where each one stands
```

It needs GitHub's `gh`, signed in, and works while the app or `heron serve` is open. Pausing Heron
pauses this too.

## What it does

Heron looks about once a minute while something is going on, and every five minutes while only you or a reviewer can move it on.

| It sees | It does |
|---|---|
| A failed check | Reads the end of its log, finds the cause in the copy and fixes it. |
| A review comment | Makes the change where the comment is right. Where it is not, it says why in the conversation. |
| A conflict with the branch it goes into | Brings in that branch's newest commits and settles the lines both changed. |
| Checks still running | Waits up to 30 minutes, to fix everything at once. |
| Everything passed, with `--merge` | Merges it. |

The work happens in the copy's own conversation, so you can read along, answer and step in. You get a
notification when a fix was sent, when it needs you, and when the pull request was merged or closed.

**Changes still ask.** What GitHub says was written by others, so in that conversation every changed
file and every command asks you first, in every mode, unless a rule of yours allows it. `--push` is about sending the finished fix,
not about those questions.

## When it stops and tells you

- Heron looked into it and changed nothing, or could not finish.
- Part of the fix waits for an approval you did not give in time. Half a fix is never sent.
- It sent five fixes and there is still something to do.
- The fix changes what runs on GitHub (`.github/`, other CI files, `CODEOWNERS`, submodules), adds a file that is not text, or adds something that looks like a password or a key. You look at it first, also with `--push`.
- Someone else added commits to the pull request. Heron does not touch it any more.
- A check was cancelled. Heron does not run checks again.

After you had a look, publish again or run `look-after` again, and Heron goes on.

## When it merges

Only with `--merge`, and only when all of this is true: at least one check passed, every check is
known and none failed or is still running, GitHub says it can be merged, it is not a draft, no reviewer is still asking for changes, comments by people were followed by
an approval of this very commit or by you turning this on again, and three minutes have gone by
since the last push. The merge names the commit, so a commit added in between is never merged. Heron
does not go around the repository's rules. A check that was skipped or gave no opinion does not count as
passed, so a pull request without checks is left for you to merge.

## Safety

- Comments are read only from people who may change the repository, and from apps its owner installed. Those of others are counted, not read.
- Logs and comments reach the model marked as outside content, with the approvals that brings.
- Another device cannot turn this on. It is for this computer only.

## API

`POST /api/copies/{id}/look-after` `{on, push, merge}` with `merge` one of `merge`, `squash`, `rebase` or null.
`POST /api/copies/{id}/look-now` looks at once.
`GET /api/copies` has `pull_request` for each copy: `url`, `on`, `push`, `merge`, `stage` (`watching`, `fixing`, `ready` for you to look at, `merged`, `closed`), `note`, `tries` and `outsiders` (comments that were not read).
