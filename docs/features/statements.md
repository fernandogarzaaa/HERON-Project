# Statements

See what came in and went out of your Philippine bank and e-wallet accounts, month by month. It is on the **Bills** page, under **Statements**.

Banks and e-wallets in the Philippines don't let an ordinary person's app connect to their account, and GCash and Maya forbid robots. So Heron reads the statement they give you. It never signs in to your bank.

## Adding a statement

1. Get the statement as a PDF or CSV. In GCash, open **Transactions**, then **Request transaction history**. It comes by mail. Banks send theirs by mail or offer it on their website.
2. On the **Bills** page, type the file's password if it is locked. The mail with the statement says how the password is made. For GCash it is your last name in small letters and the last 4 digits of your number.
3. Choose the file.

Heron tells you how many payments it added. Files may overlap: a payment that is there already is not counted twice. If Heron can't tell which account a file is from, type a name for it, such as "BDO savings". Use the same name for the next file of that account.

**Never type your MPIN, a one-time code or your bank sign-in in Heron.** It doesn't need them.

## What you see

Each account has its months, with the money in and the money out. Open a month to see its payments. Money you moved between your own accounts counts too, as out of one and into the other.

Heron checks each payment of a PDF against the balance after it. A payment that doesn't fit is shown, marked "in or out not known", and left out of the sums. If most don't fit, Heron adds nothing and says so.

Heron has been tried with made-up statements only. Compare the first one you add with the file, and [tell us](https://github.com/fernandogarzaaa/HERON-Project/issues) if a bank's layout can't be read. Don't send us the statement.

## Asking about it

Turn on **Let conversations use my statements** to ask things such as "How much did I spend with GCash in May?". It is off at first. The payments and sums Heron looks up for your question go to the AI model you chose. Until you turn it on, nothing from your statements does.

## What is kept

- The day, amount, balance and text of each payment, encrypted in Heron's database on your computer. Long numbers, such as phone and account numbers, are kept only by their last four digits.
- Not the file, and not its password. Nothing is sent to your bank or to us.
- They go along in a [backup](backup.md). **Remove** deletes an account and its payments from Heron.

Only this computer can add or see statements on the page, not a paired phone. If you let conversations use them, a conversation from your phone can too.

## Not yet

Card statements that show no balance after each payment, scanned statements, Excel files, and statements read straight from your mail. Heron can't show live balances, pay or move money.
