# Heron Score v0

Twenty-six jobs taken from the existing 50-task score. Each job has a held-out
check in `heldout/`. Heron sees the prompt and the fixture. It does not see the
check.

```bash
bash eval/score.sh check --suite v0
bash eval/score.sh estimate --suite v0 --model anthropic:claude-sonnet-5-6
bash eval/score.sh gate before/score.json after/score.json
```

`estimate` is a dry run. It prints tokens, dollars, and sequential wall time from
`prior-summary.json`. It does not call a model. Do not start `run --suite v0`
until that estimate is approved.

The score of a round is the held-out pass rate, with cost per task and wall time
per task, recorded with the commit and the model. `gate` adopts a candidate only
when its Wilson lower bound is higher than the baseline at the same budget.

`heldout/` is locked to mode 0700. A canary string in the keys fails the check if
it appears in jobs, fixtures, prompts, or diffs.
