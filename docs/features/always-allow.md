# Always allow

When Heron asks for permission, you can answer for this time, for the conversation, or for
good. **Always allow** is the last one: Heron does it now and stops asking about that kind of
action.

## What it covers

The card says it before you press. Some examples:

| Heron asks to | Always allow covers |
|---|---|
| Look through a folder outside its own with a command | Reading in that project folder |
| Run a command in a project | Reading and ordinary commands in that project folder |
| Run a command where there is no sandbox, or a risky one | Commands that start with the same programs, or exactly that command |
| Read a file in another folder | That folder |
| Read a file that may hold a password | Exactly that file |
| Click on a website | Clicking on any website, but not paying |
| Press a button that buys something | Buying or paying on that website, or on any website. You choose |
| Sign in with a saved login | Your logins for that website, or every login you saved, each on the site it belongs to. You choose |

## A whole project folder

A command that only looks at files, such as `cd docs && grep -n todo *.md | head`, runs without a
question in the folders Heron may work in. Elsewhere Heron asks once, and your yes opens that
project for reading.

When you always allow a command in a project, the yes covers the whole project: the folder with
the repository, or else the folder Heron may work in. Heron then runs ordinary commands there
without asking, also after it has read a web page or mail, or had a voice call. Know what that
means: a harmful page could make Heron run code in that project, change or delete files there,
or send them out. It could also change the download folders your build tools share, such as
Cargo's, which your own builds use later. The yes is for the bot that asked; another bot, also one
that gets work handed over, asks for itself. Scheduled jobs don't use it. The Mac's sandbox keeps commands to the folders Heron may work in and read, so
this is offered on a Mac with the sandbox on. On Linux and Windows a yes covers the programs in
the command, as before.

Heron still asks before a command there that deletes, installs, publishes, pushes with git or
names a password file, and before one that needs another folder. What a program or script does
once it runs is not asked about. To let commands change files in a
project outside Heron's own folder, add it under **Settings › Permissions › Other folders Heron
may work in**.

Other yeses count in new conversations and in your scheduled jobs. In a joined command, each program
needs a yes of its own. On Windows, a joined command is allowed only exactly as it stands.

For everyday actions Heron still asks when one is risky, and once the conversation has read a
web page, mail or other outside content.

## Risky actions

You can always allow these too: deleting, installing, paying, signing in, and anything after
Heron has read outside content. The button then ends in dots. Press it, read what it opens, and
confirm. Take care with these. A harmful web page or message can try to make Heron use what you
allowed, and Heron will not ask you first.

For paying and saved logins on a website, the card then gives two choices: **Always allow on**
that one site, or **Always allow on any site**. With the first, every other site still asks. The
site must match exactly: `shop.example` does not cover `www.shop.example`. Apps and connected
services have no site, so there the answer covers that app's tool as a whole.

Each time Heron pays, orders or signs in on such an answer, it tells you in the conversation and
in your inbox, and says where to take the answer back.

If a password or key is in the conversation, the card says that Heron could then send it out.
An answer given without that sentence does not count there. A card for paying or signing in
always says it. If this changes while a card is waiting for you, Heron does nothing and shows you
the new card first.

## What still asks or stays blocked

- Your "never" rules, and what Heron never does in any mode.
- Your "always ask" rules, and those of a bot.
- What you ask by voice, from your phone, or from a chat app such as Telegram. Your iPhone says
  yes once, with Face ID for risky actions. One exception: a call on your iPhone that
  [began with Face ID](phone.md#so-heron-knows-its-you) goes by what you allowed here.
- A call that Heron made to you, also after Face ID: what it read out to you can hold words from others.
- Work Heron begins by itself. It has permissions of its own, which you set. This includes what it
  does about failing checks and reviews on a pull request it looks after for you.
- A connected service whose tools changed, until you accept the change in Settings.
- Jobs and bots that someone else wrote.
- Read-only mode changes nothing, whatever you allowed.

## Taking it back

**Settings › Permissions › What you've allowed** on the Mac, or Settings in the browser, lists
every one, with the day you allowed it and when it was last used. The last use comes from recent
activity, so an old one shows as "Not used lately". Take one back and Heron asks again at once, also in a job that is running.

If Heron can't save your answer, for example on a full disk, it says so. The answer then holds
until Heron closes.
