# Follow-ups: who owes what

Two asks, one list. **Follow-up tracker**: who owes you a reply, with the nudge drafted.
**Meeting to tasks**: after a call, who promised what, and a start on yours.

## What the owner sees

A **Follow-ups** page with two groups.

- **Waiting on others**: mail you sent that expects an answer, and what people said they would do.
  Each has *Draft a nudge*, *In a week* and *Done*.
- **You promised**: what you said you would do, in a call or in mail you sent. Each has *Start on it*,
  *In a week* and *Done*.

Every row shows the exact words it came from, so a wrong one is easy to spot. A past call on the
Calls page shows the same rows for that call, by person.

## Where they come from

| Source | When | Off or on |
|---|---|---|
| A call an agent joined | With the notes, in the same model call | With calls |
| Mail you sent (Google, Microsoft, IMAP) | At most every 30 minutes | Off until the owner turns it on |
| Mail from people you have written to | Same pass | Same switch |

The Mac's Mail app gives Heron the inbox only, so it adds no sent mail yet.

## Rules the code keeps, whatever a model says

1. **Words must be real.** The model quotes the sentence it read. Code looks that sentence up in the mail or the
   transcript and drops the row when it is not there.
2. **Code decides who.** In a call it is the speaker of the line with the quote. In mail it is the sender or the
   recipient. The model's opinion is not used.
3. **Yours only comes from you.** Mail others send can only add something *they* promised. What
   a sent mail quotes or passes on is cut off first, and words that also stand in somebody else's mail are dropped.
   In a call, a line is yours once the owner says so for that call. A name used before is only a guess to confirm.
4. **Reading has no tools.** The model that reads mail or a transcript has none, and gets the text as outside
   content.
5. **Heron never sends.** A nudge is text to edit, copy or open in the mail app.
6. **Nothing starts by itself.** *Start on it*, or *Do it* on a suggestion card, is the owner's yes. The work runs in
   a conversation marked as holding outside content, so every change or send in it asks first.
7. **Answers close rows by code.** Heron asks the mail service whether someone else has written in that thread since.
   Automatic replies and bounces do not count.

## Data

One value in the key-value table (`followups:items`), at most 400 rows, so there is no new database step. A row
keeps the quote and the subject, never the whole mail. Disconnecting a mail account removes its rows.

## Not in the first version

Sending the nudge from Heron, chat apps as a source, and sent mail from the Mac's Mail app.
Heron looks at the newest 25 sent mails of each account on a pass, so a very busy day with Heron closed can leave some out.
