# Bots that work while your computer is off

If you have a Mac that can stay on, you do not need a server: see [Keep working while you are away](keep-working.md).

Heron can run on a Linux server you rent or own. It is a Heron of its own, with its own agents, bot
teams, chats and memory. It is not a copy of the one on your Mac, and the two do not share anything
by themselves.

## Set it up

You need a server with Debian 12 or 13, or Ubuntu 24.04 or later, on 64-bit Intel or AMD, and `ssh` to it. 4 GB
of memory is enough to start; take 8 GB if your bots will open web pages or build large projects.

Unpack `Heron-linux-x64.tar.gz` on the server and run:

```bash
tar xzf Heron-linux-x64.tar.gz
sudo ./Heron-linux-x64/server/setup.sh Heron-linux-x64.tar.gz
```

It ends with a private link and an `ssh` command. Run that command on your own computer, leave it
running, and open the link there. Run the script again with a newer package to update; it saves a copy of
your data first.

| Command | What it does |
| --- | --- |
| `sudo setup.sh link` | Prints the private link again, with the port the server last opened |
| `sudo setup.sh signin` | Signs in to Claude on the server |
| `sudo setup.sh phone` | Shows the code that pairs your iPhone |
| `sudo setup.sh timezone Europe/Berlin` | Sets the time zone for "every day at 8", the morning brief and quiet hours. Rented servers usually start on UTC. Without a name, it prints the one in use |
| `sudo setup.sh backup` | Saves a copy of Heron's data |
| `sudo setup.sh logs` | Shows what it is doing |
| `sudo setup.sh remove` | Removes the program and keeps your data |

## Give it a model

Paste an API key in Settings, or use your own Claude subscription. For the subscription, install Claude
Code for the `heron` account, then sign in. Each person signs in for themselves:

```bash
sudo runuser -u heron -- env HOME=/var/lib/heron bash -c 'cd && curl -fsSL https://claude.ai/install.sh | bash'
sudo ./Heron-linux-x64/server/setup.sh signin
```

Scheduled jobs on a subscription wait until you allow them in Settings, as on the Mac. Heron tells you when one
first has to wait.

## Your iPhone

Run `sudo setup.sh phone` and scan the code with Heron on the iPhone. The phone comes in through
[Heron's relay](phone.md#away-from-home), so the firewall needs no change. For a direct way as well, set
`phone_host` in `/var/lib/heron/.heron/config.toml` to the server's name and let port 7879 through.

## What is on the server

- The agents, chats and memory you make there, and the projects you put in `/var/lib/heron/work`.
- The sign-ins and keys you give it. They are encrypted with a key in `/etc/heron/vault.key`. Keep a copy of that file somewhere safe: without it, the data cannot be read.

Nothing on your Mac goes there by itself: not your Keychain, saved website logins, screen, camera, or
face and voice data.

## How it is protected

- It listens only inside the server, and the way in is your `ssh`. Once you pair a phone, Heron also opens port 7879 for it, with encryption and the phone's own key. Your firewall can keep that port closed.
- It runs as an account of its own, which can write only in `/var/lib/heron`.
- Agents' commands run in a sandbox (bubblewrap) that hides Heron's data and its key. Heron does not start as a server without it, or from the root account. The sandbox does not limit which websites a command can reach, and a command can read what other programs keep for the heron account. It can't see or stop programs it did not start.
- Commands can't reach the address where cloud providers hand out a server's credentials. Give the server no role or secrets of its own in the provider's settings all the same. Google Cloud is not tried: it uses that address to look up names, too.
- The company you rent from controls the machine. The encrypted vault protects a stolen backup or copied folder, not a server someone else has taken over, because Heron must be able to read its own key.

## Not there yet

- Heron on the Mac does not connect to it yet. Use the browser through `ssh`, or the iPhone.
- Handing a running chat or team from the Mac to the server.
- Approving risky steps, such as sending email, needs the link above. Those steps wait until you do.
- Saved website logins, which need the Mac's Keychain or 1Password.
