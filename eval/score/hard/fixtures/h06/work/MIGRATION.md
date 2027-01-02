# Moving customers to format 2

Read `customers_v1.json` (a list) and write `customers_v2.json` and `rejected.json`.

1. A record without an email address, or whose email has no `@`, goes to `rejected.json` unchanged
   (a list, in the old order). It is not in `customers_v2.json`.
2. Emails are compared and stored in lower case, without spaces around them. Records with the same
   email are one customer: keep the fields of the record with the newest `updated`, and join the
   `tags` of all of them.
3. `name` becomes `first_name` and `last_name`. The last word is the last name and the rest is the
   first name. A single word is the first name, and `last_name` is `null`. Written as
   `Last, First`, it is turned round.
4. `updated` and `since` are dates as `DD/MM/YYYY` in the old file and become `YYYY-MM-DD`.
   `since` of a joined customer is the earliest of its records.
5. `phone` keeps only its digits. A number that began with `00` begins with `+` instead, one that
   began with a single `0` gets `+49` in place of that `0`, and one that began with `+` keeps it.
   No phone is `null`.
6. `tags` are lower case, without duplicates, sorted by the alphabet. No tags is an empty list.
7. `spent` was text such as `"1.234,50"` (a dot for thousands, a comma for cents) and becomes
   `spent_cents`, a whole number. Missing or empty is `0`. A joined customer has the sum.
8. The new list is sorted by `email`. Every customer gets `id`, counting from 1 in that order.

Each new record has exactly these keys: `id`, `email`, `first_name`, `last_name`, `phone`,
`since`, `updated`, `tags`, `spent_cents`.
