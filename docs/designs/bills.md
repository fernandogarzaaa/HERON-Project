# Bills and subscriptions

Heron spots renewals, price increases and due dates in the owner's mail, and drafts the cancellation.
Code: `src/money/`, `src/oauth/bills.rs`, `mail::fetch_about`, `src/server/money.rs`. User text:
[features/bills.md](../features/bills.md). It builds on [follow-ups](follow-ups.md).

## Facts first, conclusions in code

A model reports facts, at most two for each mail: `charge`, `renews`, `trial`, `due`, `price`, `cancelled`. Each has to pass
`money::read::facts`. A row keeps its last 14 facts, and `Bill::view` works out the rest each time: the
price, the period, the next day, what is news. So the order mail is read in does not matter, which it
must not, because the first look back starts with the newest.

| Rule | Why |
|---|---|
| An amount counts only when that whole number stands in the mail, with its currency | A model can misread or invent one |
| A day counts only when its number stands in the mail | The same |
| Two charges a month (or a week, quarter, year) apart set the period | A receipt often does not name it |
| Two charges more than twice apart in size do not | They are two purchases |
| One payment with no period is kept but not shown | It may be a purchase |
| Only a subscription can get dearer | An electricity bill varies |

## What a mail may not do

Mail is outside content, and fake renewal notices are a common trick.

1. The reading model has no tools and gets the mail wrapped as outside content, with secrets blacked out.
2. Mail that failed DMARC is left out. Google and mailboxes with a known server name give a full
   answer; for Microsoft only a clear failure is read; the Mac's Mail app gives none.
3. A name with a link, an address or a phone number is replaced by the sender's domain.
4. A sender with mail from less than one week, or a name that does not begin with the sender's domain, is
   "Is this yours?" until the owner says so. It is not in the monthly sum, and the server refuses to
   draft for it. Every notice names the domain until then.
5. Rows join by domain, and by the whole address at mail services anyone can join.
6. Only a mail that passed DMARC ends a row. Any other "cancelled" becomes a question.
7. HTML is made into text in one pass without nesting (`flat_html`), at most 400,000 characters. A mail
   that was being read when Heron stopped, twice in a row, is not read again.
8. A draft with a link or phone number in it is thrown away. The address shown is the sender's own.
9. Nothing here pays, cancels or sends, and there is no route or tool for it.

## Data

Rows are in the key-value table (`money:items`, at most 300), so there is no new database step. Mail
that was looked through is remembered by its id (`money:read`).

## Not in the first version

Cancelling on a website, the bank's side of the story, bills attached as PDF, mail in archive folders
of app password mailboxes, and joining one service seen in two mail accounts under different senders.
The subject words are English, so mail in other languages is found only when its subject has one of them.
