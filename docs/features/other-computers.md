# Your other computers

Heron can run commands on another computer of yours over `ssh`: a Mac mini, a Linux box, a server.
Nothing is installed there.

## Use it

```bash
ssh me@mini.local                                       # it must work without a password first
heron computer add mini me@mini.local --folder '~/shop'
heron computer                                          # list them
heron computer remove mini
```

Then say it in your own words: "run the shop's tests on mini and fix what fails". Heron reads and
changes files there through commands. Its own file, page and search tools stay on this computer.

The address is `user@host`, `user@host:port`, or a name from your ssh configuration. Your keys, ssh
agent and configuration are used as they are. Heron looks for `ssh` on this computer's PATH.

## What asks

Heron's sandbox does not reach the other computer. So every command there asks, even one that only
looks, except in the mode that allows everything. You can allow one program on one computer for the
conversation or for good, such as `cargo` on `mini`. That does not cover anything chained after it.
Commands that delete, name a secret or need an administrator ask as they do here. The question shows
the computer, its address, the whole command and the text it is given.

What the other computer prints counts as outside content, as a web page does, so changes and sends after
it ask first.

## Good to know

- Heron does not accept a new computer's key for you. If it is not known yet, Heron gives you the command to connect once and compare it.
- Heron types no password.
- Your ssh agent and ports are not handed on to the other computer.
- The model can only name a computer you added. It never gives an address.
- A removed computer's name cannot be used for another address, so what you allowed there never counts for another one.
- A command ends after two minutes unless Heron asked for longer (30 minutes at most), when you stop the reply, and when Heron ends. That includes what it started in the background.
- Commands run in your login shell there (bash, zsh or ksh), so programs are found as in a terminal. With another shell, such as fish, they run in `sh`.
- The other computer needs a POSIX shell: macOS, Linux and BSD work. Windows does not, unless ssh leads into WSL.

## API

`GET /api/computers`, `POST /api/computers` `{name, address, folder}`, `DELETE /api/computers/{name}`. This computer only.
