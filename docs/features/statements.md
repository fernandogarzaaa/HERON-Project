# Statements

See what came in and went out of your Philippine bank and e-wallet accounts, month by month. Connect them under **Philippine banks and e-wallets**: on Mac in **Settings › Connections**, in the browser on the **Plugins** page. The accounts themselves are on the **Bills** page, under **Statements**.

Banks tell you never to share your login, and GCash and Maya forbid robots. So Heron never signs in to your bank. It reads the statements they send you, from your mail or as a file you add.

## From your mail

Under **Philippine banks and e-wallets**, turn on **Add statements from my mail**. It is off at first.

Every hour, Heron looks for PDF and CSV files that came from these banks and e-wallets, up to 13 months back: GCash, Maya, GrabPay, BDO, BPI, Metrobank, UnionBank, Landbank, GoTyme, MariBank, Security Bank, RCBC, PNB, China Bank, EastWest, PSBank, DBP, CIMB and Tonik.

- A file that is not locked is added by itself.
- A locked one waits. Heron tells you, and you type its password in the same place. One password opens all waiting files of that bank that it fits, up to 12 at a time. It is not kept, so Heron asks again for the next one.
- A file Heron can't read as a statement is listed under **Files Heron did not add**, with the reason.

Heron opens a file only when your mail server confirmed that the mail is from the bank. It can't change, send or delete mail. No AI sees these mails or files.

This works with Gmail, Outlook and mailboxes with an app password that you connected to Heron. The Mail app on your Mac alone is not enough. For an app password mailbox, Heron looks in the inbox only and can't fetch mail above about 5 MB.

All statements a bank sends you go into one account with the bank's name. If you have two accounts there and want them apart, add their files yourself under two names.

Some banks only mail you that a statement is ready, without the file. Download that one and add it yourself.

## Adding a file yourself

1. Get the statement as a PDF or CSV. In GCash, open **Transactions**, then **Request transaction history**. It comes by mail. Banks send theirs by mail or offer it on their website.
2. On the **Bills** page, type the file's password if it is locked. The mail with the statement says how the password is made. For GCash it is your last name in small letters and the last 4 digits of your number.
3. Choose the file.

Heron tells you how many payments it added. Files may overlap: a payment that is there already is not counted twice. If Heron can't tell which account a file is from, type a name for it, such as "BDO savings". Use the same name for the next file of that account.

**Never type your MPIN, a one-time code or your bank sign-in in Heron.** It doesn't need them.

## What you see

Each account has its months, with the money in and the money out. Open a month to see its payments. Money you moved between your own accounts counts too, as out of one and into the other.

Heron checks each payment of a PDF against the balance after it. A payment that doesn't fit is shown, marked "in or out not known", and left out of the sums. If most don't fit, Heron adds nothing and says so.

Heron has been tried with made-up statements and mail only. Compare the first one you add with the file, and [tell us](https://github.com/fernandogarzaaa/HERON-Project/issues) if a bank's layout can't be read. Don't send us the statement.

## Asking about it

Turn on **Let conversations use my statements** to ask things such as "How much did I spend with GCash in May?". It is off at first. The payments and sums Heron looks up for your question go to the AI model you chose. Until you turn it on, nothing from your statements does.

## What is kept

- The day, amount, balance and text of each payment, encrypted in Heron's database on your computer. Long numbers, such as phone and account numbers, are kept only by their last four digits.
- Not the file, and not its password. Nothing is sent to your bank or to us.
- They go along in a [backup](backup.md). **Remove** deletes an account and its payments from Heron.

Only this computer can add or see statements on the page, not a paired phone. If you let conversations use them, a conversation from your phone can too.

## Not yet

Card statements that show no balance after each payment, scanned statements and Excel files. Heron can't show live balances, pay or move money.
