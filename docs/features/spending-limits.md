# Spending limits

Models you reach with an API key are paid for by use. On the Usage page, and in
Settings › Usage and limits in the Mac app, you see about what they cost and can limit it:

- **Everything, per day** and **per month**: all of Heron together.
- **Each bot, per month**: Heron itself, each named agent, and each model account
  that works on a team without an agent.

Amounts are US dollars. An empty box is no limit; 0 means nothing may be spent.
Days and months are those of your computer's clock.

Saving changes only the limits and prices you edited. Two changes made at the same
time, for example a price in the browser and a limit on the Mac, are both kept.

## What happens at a limit

- At 80% Heron says so once, in the conversation and in the Inbox.
- When all of it is spent, the next request to a paid model is not made. The
  conversation says which limit stopped it. Work Heron starts by itself waits too.
- It goes on when you raise the limit, or when the next day or month begins.

A reply that is already being written is finished, so spending can end a little
above a limit. Several replies written at the same time are all finished, so the
more of them run at once, the further over the limit spending can go.

A bot stopped by your limit is not moved to another account. That happens only
when a provider's own limit is reached.

## What is counted

Heron works out each cost from the tokens the provider reports and the prices the
provider publishes. The page says which day those prices were read. They are
estimates: discounts, taxes, fees and paid extras are not in them, and your
provider's bill is what counts. For a firm stop, also set a limit with the provider.

If Heron does not know a model's price, the page asks for it. Until you enter it,
that model does not run while a limit applies to it, because Heron could not keep
to the limit. With no limit set it runs, and the page says how many calls the
amounts leave out.

Not counted, and never stopped: subscriptions used through a provider's own
command-line app, and models on your own computer. Search models (embeddings) are
not counted either.

A [second opinion](second-opinion.md) asks several models, so it costs several times
a normal answer. Heron says how much before it starts, and does not start one that
would probably go over a limit.

Token limits, further down the same page, are separate. They make Heron work more
sparingly and never stop it from answering. In the browser, enter a whole token
count such as 1500 or 1,500. Enter 0 to remove a token limit. Leaving a token field
blank or entering a fraction prevents the save. The dollar limits above use different
rules.

## API

`GET /api/usage` has the amounts and limits under `spending`.
`POST /api/usage/spending` changes them, only from this computer:

```json
{"day": 2, "month": 20, "bots": {"heron": 5, "account:ID": null},
 "prices": {"my-model": {"input": 1, "output": 4}}}
```

A missing field stays as it is, and `null` removes it. Prices are for a million
tokens.
