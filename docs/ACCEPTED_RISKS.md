Version: 3

# Accepted risks

Heron is a research preview. This page lists the known security gaps that Heron does not close
in this version. The owner reviewed each one, decided to ship with it, and signed it below.
Heron shows you this list before your first conversation, and again whenever it changes.

Each entry says what can go wrong, who it can affect, and where the engineering notes track it.

## R-1: Working-folder content can be sent out after an injected read

**What can go wrong.** Heron treats files in your working folder as yours, so reading one does
not make Heron more careful. If one of those files contains hidden instructions, for example a
downloaded document or a project you cloned, the model may follow them. It could read other
files in the working folder and send their contents to a web address the instructions name,
without asking you. Reading files outside the working folder still asks you first, and so does
reading files that look like secrets, such as `.env` files and keys. This entry covers ordinary
working-folder files only.

**Who is exposed.** Anyone who puts files written by other people into the working folder and
asks Heron to read them. To reduce it, keep private files out of the working folder, and don't
ask Heron to read files you don't trust from a folder that also holds private ones.

**Where it is tracked.** R-1 in the
[security threat model](engineering/SECURITY_THREAT_MODEL.md#accepted-risks) and in the
[remediation matrix](engineering/REMEDIATION_MATRIX.md#accepted-risks).

Status: Accepted by the owner (fernandogarzaaa) on 2026-11-18.

## R-2: Phone access over your local network

**What can go wrong.** When you set `bind` under `[server]` to your Mac's network address so your
phone can reach Heron, anyone on that network can reach the same port. Heron serves HTTPS there
(`tls = true`) with a certificate it makes itself, and refuses to start with plain HTTP unless you
set `allow_plain_http = true`. The certificate is not vouched for by anyone: the phone trusts it
only because you type in the fingerprint Heron prints. If you type a fingerprint from somewhere
else, the phone trusts that certificate instead. With `allow_plain_http`, the token and every
reply cross the network readable, so anyone who can watch the network can take the token. With
the token, another device can ask Heron questions and answer waiting approvals: the three calls
the phone makes. Everything else is refused from another device. A browser opening the HTTPS web
page warns that the certificate isn't trusted.

**Who is exposed.** Anyone who binds Heron to a network address. To reduce it, keep `bind` on
`127.0.0.1` unless you use the phone, use `tls = true` and copy the fingerprint from the Mac's own
screen, and turn on `allow_plain_http` only on a network that encrypts by itself, such as a
Tailscale address. Don't put Heron behind `tailscale serve` or another proxy on the Mac: Heron
would see the phone's requests as coming from the Mac and give them the Mac's full access.

**Where it is tracked.** R-2, added with the HTTPS listener (src/server_tls.rs).

Status: Awaiting the owner's signature.
