# Follow-ups

AI use runs on your own provider account. No credits are included.

The **Follow-ups** page lists who owes you an answer and what you said you would do. Every
row shows the exact words it came from.

## Where they come from

- **Calls.** When an agent leaves a call, Heron looks for promises while it writes the notes.
  What someone said is listed under their name. Press **That was me** on
  something you said. In later calls Heron asks "Was this you?" when it sees that name, because
  anyone can join a call under it.
- **Mail.** Off until you turn on **Look for follow-ups in my mail**. Heron then looks every
  half hour, while it is running, at the mail you sent and at mail from people you have
  written to. It works with Google, Microsoft and mailboxes added with an app password. The
  Mac's Mail app shares only its inbox, so it can't be used for this yet.

The text of those mails goes to the AI model you chose, up to 12 mails at a time. Heron keeps
the sentence, the subject and the name. It does not keep the mail.

## What you can do

- **Draft a nudge** writes a short, friendly reminder. Change it, then copy it or open it in
  your mail app. Heron never sends it. Press **I sent it** to start the wait again.
- **Start on it** works on something you promised, in a new conversation. When "Bring me
  tasks" is on, Heron also offers this once on Today. Nothing starts until you press it, and
  sending or changing anything still asks.
- **Done**, **In a week**, or **Not a promise** when Heron got it wrong.

You can also ask in a conversation: "Who still owes me an answer?"

If you choose **Write another** and then edit the nudge, your edits take
priority. A failed request or refresh also leaves your wording in place.
Check the latest draft before opening Mail.

## Reminders

Heron tells you once when nobody has answered for three days (you can change that), when a
day someone named has passed, and on the morning something of yours is due. When someone
writes back, the row closes. Automatic replies do not count.

## What keeps it safe

Mail and calls are written by other people, so Heron treats them as information, never as
instructions.

- The model that reads them has no tools and can't do anything.
- A row counts only if its words really stand in the mail or the transcript.
- Mail from others can never add something to your own list.
- Quoted and forwarded mail is cut off, and a sentence that also stands in a mail someone else
  sent you is not taken for yours.
- Passwords and keys Heron recognises are taken out before the model reads a mail.
- Mail that failed its sender check is left out.

Disconnecting a mail account removes everything that came from it. After you turn the mail
switch off, **Remove what came from my mail** clears the rest.
