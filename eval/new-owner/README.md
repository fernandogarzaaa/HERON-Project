# Trying Heron like a new owner

Before a release goes out, this installs the very file people will download on a Mac that never had Heron, and uses it
by pressing what is on the screen: download, open, first run, an AI, a first job, chat, agents, every page, every Settings
tab, voice, the login item, updating. It looks for what an owner would stumble over, which tests with made-up data missed
in 0.4.2.

## How to run it

On GitHub: Actions, **New owner**, Run workflow. `tag` may be a draft release, so the signed file can be tried before it is
public. With `before` set to an older release, that one is installed and used first, then replaced. With `button` Heron's own update button does that, which works only once the release is public. An update needs the signed file, so it is not tried with a commit
(`ref`): macOS keeps a signed Heron's Keychain items from an unsigned build. One run takes one Mac
for about 10 minutes, and an hour more with `ref`, which builds that commit first.

The run's page shows the report. Its download holds `report.md`, a picture of every screen (`pictures/`) and the words on
it (`words/`). The run is red when there is a fault. 
When the try-out itself changes, it runs on 0.4.2 and 0.4.3: it must still find every fault in `known-v0.4.2.txt`, and none
in 0.4.3.

**Never run it on a Mac somebody uses.** It replaces `/Applications/Heron.app`, `~/.heron`, the login item, the sound
devices and the address of `api.openai.com`. The scripts refuse without `CI=true`.

## What is what

| File | What it does |
|---|---|
| `owner.py` | The walk and its checks. Each look ends as ok, FAULT, or "not tried" with the reason. A step that stops halfway fails the run. |
| `ax.swift` | Reads and presses the screen through macOS accessibility, as VoiceOver does. |
| `ai.py`, `cert.sh`, `setup.sh` | A stand-in for OpenAI's server on that Mac, so the key page works without an account or money. |
| `known-v0.4.2.txt` | The nine faults 0.4.2 is known to have. |
| `voice.sh`, `hear.swift` | A made-up microphone with a computer voice in it, and a check without Heron that it can be understood. GitHub's Macs don't pass that check (Apple's speech recognition isn't available there), so Talk stays a job for a person. |

A new fault found by hand gets a check in `owner.py` that fails on the version that has it. That is how this stays useful.

## What this can't try: ten minutes by hand

The AI is a stand-in, so nothing here says how good a real answer is. On a real Mac, after installing the same file:

1. **Permissions.** Press Talk. macOS asks for the microphone and speech recognition. Say yes, then say no once (System
   Settings, Privacy & Security) and see whether Heron says what to do.
2. **Your voice.** Say a sentence to Talk with the built-in microphone, then with a headset. Call an agent and talk over it.
3. **Music.** Play a song or a video, then turn on Agent Link. Heron must still say that it sees and hears, and the music
   must stay as loud as it was.
4. **Face and camera.** Agent Link with the lid open, and with the lid shut and another screen.
5. **A real AI.** Connect a real key or a signed-in app. Ask for something that takes several steps.
6. **Google and Microsoft.** Sign in for real, then ask what is in your mail today.
7. **The iPhone.** Pair it, send a job, approve one with Face ID, take a call with the phone locked.
8. **A question while you are in another app.** Does the Mac tell you that Heron waits?
9. **Restart the Mac** with "Launch Heron at login" on, then open Heron.
10. **The update itself.** From the version before, press Check for Updates and let it install. Your chats must still be there.
