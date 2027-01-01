# Statements of banks and e-wallets

Code: `src/money/statement/`, `extract::pdf_lines`, `src/server/money.rs`. User text: [features/statements.md](../features/statements.md).

## Why files

Checked on 1 and 2 January 2027:

- The central bank's [open finance pilot](https://www.bsp.gov.ph/Pages/InclusiveFinance/Open%20Finance/Annex%20H.pdf) takes only banks, e-money issuers and payment operators, and joining is voluntary.
- [Brankas](https://www.brankas.com/data-terms-and-conditions/introduction-to-brankas-data) and [UnionBank](https://developer.unionbankph.com/terms) give live access to partners they have accepted.
- [GCash](https://gcash.com/terms-and-conditions) and [Maya](https://maya.ph/terms-and-conditions) forbid robots and scraping. GCash forbids giving the MPIN or a one-time code to anyone.
- GCash [mails every customer their history](https://help.gcash.com/hc/en-us/articles/360034155433) as a locked PDF, and banks send statements.

So nothing here signs in anywhere, and there is no field for a bank's password or code.

## Reading

| Rule | Why |
|---|---|
| No model reads a statement | The figures have to be right, and stay here |
| A PDF row counts when the balance before it, plus or minus its amount, is the balance after it | It works for every layout with a running balance, and says which way the money went |
| A row that doesn't follow is shown and not summed | A wrong sum is worse than a gap that is named |
| Under 80% that follow, the file is refused | It is no statement, or a layout Heron can't read |
| A page that can't be read refuses the whole file | Half a statement looks whole |
| 05/06 is May 6, unless a number above 12 says otherwise | Philippine statements write the month first |

The PDF is opened in a process of its own with limits on time and memory. The password goes to it on stdin, because other programs can list arguments.

## Keeping

One entry for each account, `money:statement:<id>`, sealed with the database's key. It moves with a backup. The switch for conversations is in `money:settings`, which stays on its computer. Runs of seven digits or more are cut to their last four before anything is saved.

Files overlap. A row counts as often as the file that has it most often, so two equal fares on one day stay two.

## In conversations

`look_at_statements` only reads, answers nothing until the owner turns it on, and marks what it gives as outside content: a sender can write anything into a transfer's note.
