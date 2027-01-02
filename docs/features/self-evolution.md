# Self-evolution, memory consolidation, and skills

Heron can keep a long job going, look over waiting memories while the computer is idle, and propose skills from things that keep failing or that you corrected. Nothing in those passes confirms a memory, writes a skill, or changes what Heron may do. You decide at the computer.

Changes to Heron's own code are on a page of their own: [Heron changes its own code](own-code.md). On the Mac, the Evolution page starts with them, then shows what waits for your answer. The rest of this page is under **Details** there.

## Long jobs

A persistent run is started with `POST /api/organism/runs` and advanced with `POST /api/organism/runs/{id}/tick`, or driven until it waits or finishes with `POST /api/organism/runs/{id}/drive`. The same permission gate as the rest of Heron applies: a plan cannot approve itself. A step output that was only supplied in the plan is not treated as a verified result and is never stored as a verified memory, including across a handoff. Starting or advancing a run is done at the computer, not from a web page or a phone. While the core owns background work, active runs are ticked at a tool boundary.

On the Mac choose **Start text check** after entering sample text and a phrase.
The match is case-sensitive. The run stores the sample and may leave an unconfirmed
memory. The result tells you only whether the sample contains the phrase.
A goal on its own cannot start an empty run.

## Editing a memory on Mac

If saving fails, the editor keeps your draft and shows why. Try **Save** again or choose **Cancel**.
Editing a memory that still needs confirmation leaves it in **To check**.

## Reviewing a memory in the browser

**Confirm** applies to the text you saw. If the wording changed, refresh and review it
again. When saving a new memory, a failed save leaves your text in place. You can
also start typing the next memory while the first one saves.

## Overnight memory pass

When no conversation is running, Heron clusters memories that are still waiting for you. Duplicates and contradictions become proposals. Approving a proposal can retire the wording you did not keep. Outside or tainted content stays unconfirmed. Confirming a memory is still `POST /api/memories/{id}/confirm`.

In Memory Studio, review the group and choose which wording to keep. An edit,
confirmation or removal can change the group while you are reading it. Refresh
before deciding if that happens. A stale choice cannot retire another memory.

## Skills from repeated limits

A limitation or a correction that happens more than once can become a skill or preference proposal, with a diff. You approve it at the computer. Each applied revision can be rolled back. Scorecards count uses, `done_check` pass and fail, and Undo.

## Updates from another window

When you accept or reject a proposal on the Mac, open memory views refresh.
Running the same search again lets you keep editing an unchanged memory.
If the memory changes or disappears while you edit it, the Mac keeps your draft
separate from the next memory. Copy any wording you want to keep before
choosing **Discard draft** or closing the review.
Your search and any text you have started typing stay in place. A paired iPhone
can read the updated timeline. Decisions still happen on the Mac.

## Accepted changes

Only one accepted change waits for its first start at a time. Accepting another one is refused until Heron has started with the first. A later change is built on top of the ones that already run, so none of them is lost.

## Timeline

`GET /api/evolution/timeline` and `GET /api/memory/timeline` list the same items for the Mac and, on a paired phone, for reading. The Mac app's Evolution page shows the timeline, proposals, revisions, and scorecards, and can approve, reject, roll back, or start an idle pass (**Do both**), consolidation (**Tidy memories**), distillation (**Suggest skills**), or persistent run. A paired iPhone shows the same lists from Settings › Memory & Evolution and cannot approve, reject, or roll back. Approve, reject, and rollback stay at the Mac.

AI use runs on your own provider account. No credits are included.
