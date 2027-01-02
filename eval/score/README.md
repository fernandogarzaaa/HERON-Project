# Heron's score

The same 50 tasks for every version of Heron and every AI model, so a change can be shown to make
Heron better instead of only looking like it. The score is the share of runs, out of 100, in which
Heron did the task right. A program checks the result (the files, the database, the reply, the web
requests), never another AI's opinion.

    bash eval/score.sh check                          # are the tasks well formed?
    bash eval/score.sh rehearse                       # all tasks with a scripted model: no account, no cost
    bash eval/score.sh estimate --model claude-cli --model anthropic:claude-sonnet-5-6
    bash eval/score.sh run --model claude-cli --limit-tokens 6000000 --out ~/scores/claude-0.4.2
    bash eval/score.sh compare ~/scores/claude-0.4.1 ~/scores/claude-0.4.2
    bash eval/score.sh report ~/scores/* --html ~/scores/scores.html

## Score v0

`eval/score/v0/` holds 26 jobs with held-out checks. See `v0/README.md`.

    bash eval/score.sh check --suite v0
    bash eval/score.sh estimate --suite v0 --model anthropic:claude-sonnet-5-6
    bash eval/score.sh gate before/score.json after/score.json

`estimate --suite v0` is a dry run from `v0/prior-summary.json`. It does not call a model.

## A round uses a real account

`run` asks the model for real, so it needs a limit: `--limit-usd` for an API key, `--limit-tokens` for
a subscription. The round stops at the limit and the same command goes on later, counting what was
already spent. An API key's remaining dollars are also set as Heron's own spending limit in each run.
A paid run that was cut off before its cost was saved stops the round until you look its cost up and
pass it with `--settle-usd`. A version of Heron without spending limits is not measured with an API key.
A token limit is checked between runs, so the last run can go a little over it. A model without a
known price is refused unless you give its price with `--price`. `estimate` says what to expect.

| `--model` | What answers |
|---|---|
| `claude-cli`, `codex-cli:<model>`, ... | A CLI on its subscription |
| `anthropic:<model>`, `openai:<model>`, `gemini:<model>`, ... | An API key, read from the service's usual variable |
| `local:<model>@http://localhost:11434/v1` | A model on this computer |

`--ref v0.4.1` builds and measures that version; without it, the working copy is measured. The
installed app is refused. Every run gets a new Heron home and working folder in the system's temporary
folder, so your own Heron, its data and the Keychain are left alone.

## How to read a score

- A run passes, fails, or is not measured. An error, a time-out or a crash of Heron or its model is a
  fail. Not measured is only for causes outside both: a usage limit, a login that has expired, a service
  that is down. Those runs are repeated, and a round with one missing is "not complete".
- Models vary from run to run, so each score comes with the range chance alone explains, and `compare`
  says "better" or "worse" only when chance gives such a difference in fewer than 5 of 100 cases.
- `compare` refuses rounds with different editions of the tasks. The edition is a hash of the tasks,
  fixtures, pages, checks and rules, so any change to those starts a new series.
- Automatic switching to another account is off, and each run records which model answered.

## The tasks

`t01` to `t10` are the core tasks of `../core-tasks.md`. `s11` to `s50` are in `tasks.md`, in the same
format with an `area` and, for tasks of more than one message, `then`. To add or change one, change
`tasks.md`, give it a `good` script in `solutions.py` and at least one careless script that must fail,
and run `rehearse --save`, which also refreshes the numbers `estimate` uses.

| File | What it is |
|---|---|
| `scorecard.py`, `statistics_of_rounds.py`, `report.py` | The commands, the comparison and the page |
| `tasks.md`, `fixtures/`, `web/`, `checks/` | The tasks, their files, their web pages, and checks that need a script |
| `solutions.py`, `scripted_model.py` | The scripted model, and what it does for each task |
| `rehearsal.json` | The tokens the last full rehearsal used |
| `tests/` | `python3 -m unittest discover -s eval/score/tests -t eval` |
