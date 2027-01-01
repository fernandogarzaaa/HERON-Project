# Moving Heron to another computer

One encrypted file carries Heron to another computer, or back to this one after something went wrong.

## In the Mac app

Settings › General › Move to another Mac. "Save a backup…" asks for a password twice and saves a
`.heronbackup` file where you choose. On the other Mac, install Heron, choose "Restore a backup…", give the
password, and look at what the file holds before you replace anything. Heron's core then restarts with the
restored data and says how it went.

## In Terminal

```bash
heron backup --move                     # asks for a password, saves in Heron's backups folder
heron backup --move --to ~/heron.heronbackup
heron restore ~/heron.heronbackup       # on the other computer, with Heron closed
```

A script can give the password in `HERON_BACKUP_PASSWORD`.

## What is in it

Conversations, memory, agents and teams, tasks, schedules, the activity log, skills, plugins, Heron's name
and personality, and the settings that say how Heron works.

## What is not in it

- Sign-ins, passwords and API keys that your computer keeps for Heron, and so the apps on the Plugins page
  and the logins on the Passwords page, and the keys of MCP servers. Sign in, connect, import and enter them
  again. In `config.toml`, a server's variables come along without their values, and what looks like a key
  in its arguments or address is replaced by `ENTER-AGAIN`.
- Your "always allow" answers, allowed folders and safety settings. A restore never loosens what Heron may do
  on a computer: it asks again there. "Never" rules from both computers count, and of two spending limits the
  lower one. Schedules and MCP servers wait
  until you turn them on.
- Permission to read sent mail or bills, or to guess your answers. You choose that again on the new Mac.
- Background recording of app use, screen text and typing stays off, even with an older backup.
  See [Apps to leave out](quick-heron.md#apps-to-leave-out) to manage earlier visits on this Mac.
- Your paired phone and chat apps, webhooks, the other computers you added, your face and voice, and voices copied from people.
- What Heron noticed on your screen, the full text of very long tool results, and downloaded voices, models
  and virtual machines.
- Your own files and project folders, and the undo history of files.

## Good to know

- **Keep the password.** Nobody can open the file without it, not even Heron. It must have at least 10
  characters. The file is encrypted with AES-256-GCM, and its key is made from the password with Argon2id.
- Restoring replaces what Heron keeps on that computer. What was there goes to `backups` in Heron's folder.
- The file is checked in full before anything is replaced. If a restore fails, the data there stays as it was,
  and Heron says why.
- If a file is too large or could not be restored, Heron says so and makes no backup.
- `heron backup` without `--move` is something else: a copy of the database for this computer only, which
  other computers can't read.

AI use runs on your own provider account. No credits are included.
