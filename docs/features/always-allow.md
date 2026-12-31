# Always allow

When Heron asks for permission, you can answer for this time, for the conversation, or for
good. **Always allow** is the last one: Heron does it now and stops asking about that kind of
action.

## What it covers

The card says it before you press. Some examples:

| Heron asks to | Always allow covers |
|---|---|
| Run `cargo test` | Commands that start with `cargo` |
| Run `cd app && npm test` | Commands that start with `npm` |
| Run a script, or a command that writes to a file | Exactly that command |
| Read a file in another folder | That folder |
| Read a file that may hold a password | Exactly that file |
| Click on a website | Clicking on any website, but not paying |
| Press a button that buys something | Buying or paying on any website |
| Sign in with a saved login | Every login you saved, on the site it belongs to |

It counts in new conversations and in your scheduled jobs. In a joined command, each program
needs a yes of its own. On Windows, a joined command is allowed only exactly as it stands.

For everyday actions Heron still asks when one is risky, and once the conversation has read a
web page, mail or other outside content.

## Risky actions

You can always allow these too: deleting, installing, paying, signing in, and anything after
Heron has read outside content. The button then ends in dots. Press it, read what it opens, and
confirm. Take care with these. A harmful web page or message can try to make Heron use what you
allowed, and Heron will not ask you first.

If a password or key is in the conversation, the card says that Heron could then send it out.
An answer given without that sentence does not count there.

## What still asks or stays blocked

- Your "never" rules, and what Heron never does in any mode.
- Your "always ask" rules, and those of a bot.
- What you ask by voice, from your phone, or from a chat app such as Telegram. Your iPhone says
  yes once, with Face ID for risky actions. One exception: a call on your iPhone that
  [began with Face ID](phone.md#so-heron-knows-its-you) goes by what you allowed here.
- Jobs and bots that someone else wrote.
- Read-only mode changes nothing, whatever you allowed.

## Taking it back

**Settings › Permissions › What you've allowed** on the Mac, or Settings in the browser, lists
every one. Take one back and Heron asks again at once, also in a job that is running.
