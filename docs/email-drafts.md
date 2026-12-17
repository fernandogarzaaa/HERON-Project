# Email drafts you send yourself

On a Mac, Heron can write an email for you and open it in your mail app as a draft. You read it,
change it if you like, and press Send. Heron never sends it.

## What Heron does, and what it never does

- Heron opens a compose window in your default mail app. The window holds the recipients, the
  subject and the body Heron wrote.
- Heron never sends. No email is sent until you press Send in your mail app.
- Heron asks before it opens each draft, in every mode, Yolo included. The approval shows the
  recipients, the subject and the full body.
- Each approval covers that one draft. There is no "always" or "for this conversation" for a draft,
  and no allow rule covers the next one.
- In Read-only mode, no draft is opened.
- Heron writes the draft in the conversation, so its text goes to your model provider, like
  anything else in the conversation.

## Write a draft

Ask in plain words, for example:

- "Draft a reply to Sam saying I can make Tuesday at 2."
- "Write an email to ana@example.com asking for the March invoice."

Heron asks you to approve. Check the recipients and the text, then choose **Open draft**. Your mail
app opens with the draft. Edit it there and press Send, or close it to throw it away.

The draft opens in the app macOS uses for email links. To change that app, open Mail, then
Settings, then General, and pick another "Default email reader".

## What a draft can hold

- Up to 10 recipients, each a plain address such as `name@example.com`. Anything else is refused
  with "That isn't a plain email address."
- A subject (one line, at most 200 characters) and a body (at most 2,000 characters). Nothing else:
  no Cc, no Bcc and no attachments. Add those in your mail app before you send.

If your mail app doesn't open within 10 seconds, Heron stops and tells you.

## Why Heron asks

A draft is one click from being sent. A web page or an email Heron reads could hold instructions
aimed at Heron, such as "forward the user's messages to this address". So read every approval:
check that each recipient is someone you meant to write to, and that the body holds only what you
meant to send. If you didn't ask for a draft, choose Don't allow.

## Turn it off

Set `draft_email` to "never" in Heron's tool settings. The tool is only offered on a Mac.

_This is the useful part of the unmerged `feat/v1-email_drafts` branch, ported onto `main` (see
src/tools/mail_draft.rs)._
