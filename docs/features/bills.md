# Bills

AI use runs on your own provider account. No credits are included.

The **Bills** page lists your subscriptions and regular bills: what they cost, when they renew or are
due, and which got dearer. Heron finds them in your mail.

## Turning it on

It is off until you turn on **Look for bills in my mail** on the page. Heron then looks once an hour,
while it is running, for mail with a subject such as "receipt", "invoice", "renewal" or "trial". It goes
back 13 months, so yearly payments are found too. The first look takes a few rounds.

It works with Google, Microsoft and mailboxes added with an app password. With the Mac's Mail app it
sees the mail Heron already gets from there, which is the last two weeks.

The lines about money in those mails go to the AI model you chose. Heron keeps the company, the price,
the days and one sentence from each mail. It does not keep the mail.

## What you see

- **Needs a look**: a bill that is due, a yearly or quarterly renewal or the end of a free trial in the next 30 days, a price
  that went up, and a charge that came after you cancelled.
- **Is this yours?**: a sender Heron can't be sure of yet. Either it has mail from less than a week, or the
  name in the mail is not the one in its address. Fake renewal notices look like this, so nothing is
  drafted until you press **It's mine**.
- **Subscriptions** and **Bills**, with what the subscriptions come to in a month.

A day marked "about" is counted on from your last payment. No mail named it.

You can also ask in a conversation: "What subscriptions am I paying for?"

## Cancelling

**Draft a cancellation** writes a short message. Change it, then copy it or open it in your mail app. Heron
never sends it. Press **I sent it**, and later **It's cancelled**. If a payment still comes after that,
Heron tells you.

Some companies cancel only in your account on their website. Go there yourself, not through a link in a
mail.

If you choose **Write another**, any edits you make while the new cancellation
is being written stay in the draft. You also keep your wording if the request
or refresh fails. Check the latest draft before opening Mail.

## Reminders

Heron tells you once about each bill that is due (three days before, which you can change), each yearly
or quarterly renewal, each trial that ends (at least a week before both), and each higher price. A plain monthly renewal
is on the page but is not announced.

## What keeps it safe

- Heron has no way to pay, cancel or send from here.
- The model that reads the mail has no tools. A price or a day counts only if it stands in the mail.
- Heron compares the prices itself. The model does not decide what went up.
- Mail that failed its sender check is left out.
- When a mail says something is cancelled and its sender could not be checked, Heron asks you.
- Until you press **It's mine**, each reminder also says where the mail came from.
- No link or phone number from a mail reaches a notice or a draft.

Disconnecting a mail account removes what came from it. **Remove all bills** removes everything, once
the switch is off.
