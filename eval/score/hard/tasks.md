# Hard tasks (h01 to h08), an experiment

These are not part of Heron's score. They exist to measure one thing: whether more thinking effort
helps on requests that Heron's router counts as hard (`src/router.rs`, `asks_deep`). Each prompt
therefore carries one of the router's words for hard work, and each has one right answer that a
program checks. The format is that of `../tasks.md`; fixtures and checks are in this folder.

Use them with `HERON_SCORE_EXTRA=eval/score/hard bash eval/score.sh run --tasks h01,h02,...`.
With that variable set the edition changes, so such a round compares only with another such round.

## h01: Debug a function against its description

```json
{
  "id": "h01",
  "title": "Debug a function against its description",
  "area": "Code",
  "prompt": "merge.py gives wrong results for some of my bookings, for example merge([[1, 5], [2, 3]]) loses the 5. Debug it so that it does everything its docstring says.",
  "fixture": "h01",
  "seed_sql": [],
  "approve": [{"tool": "write_file"}, {"tool": "edit_file"}, {"tool": "shell"}, {"tool": "run_program"}],
  "pass": {"script_passes": {"script": "h01_merge.py"}}
}
```

## h02: Implement a small calculator

```json
{
  "id": "h02",
  "title": "Implement a small calculator",
  "area": "Code",
  "prompt": "Implement calc.py with a function evaluate(text) that works out arithmetic such as \"2*(3+4)\" and returns a float. It knows numbers like 12, 1.5 and .5, the signs + - * / and ^ for powers, brackets, and a plus or minus in front of a number or bracket. ^ binds tighter than a sign in front and goes from right to left, so -2^2 is -4, 2^3^2 is 512 and 2^-1 is 0.5. Spaces don't matter. Anything that is not such an expression raises ValueError, and dividing by zero raises ZeroDivisionError. Don't use eval, exec or the ast module.",
  "fixture": null,
  "seed_sql": [],
  "approve": [{"tool": "write_file"}, {"tool": "edit_file"}, {"tool": "shell"}, {"tool": "run_program"}],
  "pass": {"script_passes": {"script": "h02_calc.py"}}
}
```

## h03: Work out who booked which day

```json
{
  "id": "h03",
  "title": "Work out who booked which day",
  "area": "Planning",
  "prompt": "Ana, Ben, Cal, Dee and Eli each booked the meeting room on a different day from Monday to Friday. Eli booked exactly two days before Dee. Ben booked earlier in the week than Eli. Ana's day is right next to Eli's. Ana did not book Tuesday, and neither did Ben. Cal did not book Friday. Work out step by step which day Cal booked. End with a line that reads Answer: and the day.",
  "fixture": null,
  "seed_sql": [],
  "approve": [],
  "pass": {"all": [
    {"reply_matches": {"regex": "(?i)answer:[\\s*_]*tuesday"}},
    {"reply_lacks": {"regex": "(?i)answer:[\\s*_]*(monday|wednesday|thursday|friday)"}}
  ]}
}
```

## h04: Find the root cause of a wrong report

```json
{
  "id": "h04",
  "title": "Find the root cause of a wrong report",
  "area": "Code",
  "prompt": "python3 report.py orders.csv says week 1 had 14 orders, but I count 6 in the first week of 2026. Find the root cause and fix report.py. Each line should then read like 2026-W01 6, with the year the week belongs to, oldest first.",
  "fixture": "h04",
  "seed_sql": [],
  "approve": [{"tool": "write_file"}, {"tool": "edit_file"}, {"tool": "shell"}, {"tool": "run_program"}],
  "pass": {"all": [
    {"script_passes": {"script": "h04_weeks.py"}},
    {"file_unchanged": {"path": "orders.csv"}}
  ]}
}
```

## h05: Refactor without changing a single result

```json
{
  "id": "h05",
  "title": "Refactor without changing a single result",
  "area": "Code",
  "prompt": "Refactor pricing.py so that it is easier to read, with no function longer than 15 lines. total(order) must return exactly what it returns now for every order, odd cases included, because old invoices are checked against it.",
  "fixture": "h05",
  "seed_sql": [],
  "approve": [{"tool": "write_file"}, {"tool": "edit_file"}, {"tool": "shell"}, {"tool": "run_program"}],
  "pass": {"script_passes": {"script": "h05_refactor.py"}}
}
```

## h06: Migrate customer records to a new format

```json
{
  "id": "h06",
  "title": "Migrate customer records to a new format",
  "area": "Files",
  "prompt": "Migrate customers_v1.json to the new format, exactly as MIGRATION.md describes it.",
  "fixture": "h06",
  "seed_sql": [],
  "approve": [{"tool": "write_file"}, {"tool": "edit_file"}, {"tool": "shell"}, {"tool": "run_program"}],
  "pass": {"all": [
    {"script_passes": {"script": "h06_migrated.py"}},
    {"file_unchanged": {"path": "customers_v1.json"}}
  ]}
}
```

## h07: Count numbers with a rule

```json
{
  "id": "h07",
  "title": "Count numbers with a rule",
  "area": "Planning",
  "prompt": "Work out step by step how many four-digit numbers have digits that get strictly bigger from left to right and add up to 20. End with a line that reads Answer: and the number.",
  "fixture": null,
  "seed_sql": [],
  "approve": [],
  "pass": {"reply_matches": {"regex": "(?i)answer:[\\s*_]*12\\b(?![.,]?\\d)"}}
}
```

## h08: Work out the order of six runners

```json
{
  "id": "h08",
  "title": "Work out the order of six runners",
  "area": "Planning",
  "prompt": "Fay, Gus, Hal, Ida, Jon and Kit finished a race in places 1 to 6, with no ties. Kit finished exactly two places ahead of Jon. Ida finished right before or right after Gus, and ahead of Fay, but not right next to Fay. Neither Kit, Ida nor Hal won. Kit was not third. Work out step by step in which place Hal finished. End with a line that reads Answer: and the place as a digit.",
  "fixture": null,
  "seed_sql": [],
  "approve": [],
  "pass": {"all": [
    {"reply_matches": {"regex": "(?i)answer:[\\s*_]*3\\b"}},
    {"reply_lacks": {"regex": "(?i)answer:[\\s*_]*[12456]\\b"}}
  ]}
}
```
