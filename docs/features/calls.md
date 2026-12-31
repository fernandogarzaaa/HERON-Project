# Agents in video calls

An agent can join a Google Meet, Microsoft Teams or Zoom call. It listens, answers
when someone says its name, and leaves you notes and suggested tasks.

Agents join through [Attendee](https://github.com/attendee-labs/attendee), a meeting
server that runs in Docker on your own computer. There is no hourly fee and no
meeting service in between.

## Set up the meeting server

You need [Docker Desktop](https://www.docker.com/products/docker-desktop/) and a few
gigabytes of free disk space.

1. Open **Calls** and press **Show the command**.
2. Open Docker Desktop, then paste the command in Terminal. The first time can take
   half an hour.
3. When it says the server is ready, press **Connect**.

Your own computer must be on, with Docker running, while an agent is in a call. The
same script has a few more commands. Add one word at the end:

| Word | What it does |
|---|---|
| `stop`, `start` | Stops the server, or brings it back. |
| `zoom` | Saves your Zoom app's details (see below). |
| `key` | Makes a new key. The old one stops working. |
| `logs` | Shows what the server is doing. |
| `remove` | Deletes the server and everything it kept. |

**Apple Silicon Macs.** Attendee is made for Intel processors, so Docker translates
it. That is slower. If calls stutter, use another computer.

**On another computer.** Copy `packaging/meeting-server/setup.sh` to a Linux computer
with Docker, and run it there with `bash setup.sh`. The server listens only to the
computer it runs on, so open a tunnel from your Mac and leave it running:

```bash
ssh -N -L 8000:localhost:8000 you@that-computer
```

Then turn on **It runs on another computer**, enter `http://localhost:8000` and the key
the script printed. Heron also takes an `https://` address, if you put the server
behind one. It refuses plain `http://` to any other computer, because the key and the
call would travel unprotected.

**Zoom.** Zoom only lets a bot in through a Zoom app of your own. Run the script with
`zoom` and it says what to create and copy. Until Zoom has reviewed your app, agents can
join only calls that your own Zoom account hosts. Meet and Teams need nothing more.

## Send an agent

On the Calls screen, paste the link, pick the agent, and write what it should know or
do there. Or ask an agent in chat to join a link. It then asks you first and shows
everything it may tell the people in the call.

In the call, you can type something for it to say, or press **Leave the call**. The host
may have to let it in from the lobby.

It speaks with its own voice where Heron can make one, and writes in the call's chat
otherwise. It never uses a copy of your voice in a call. If its voice stops partway, it
writes the whole answer in the chat. Pausing Heron stops an answer that is on its way.

If the notes cannot be written after the call, the transcript is still there. Press
**Write the notes again** on the Calls screen.

After the call, the notes say who promised what. The same promises are on the
[Follow-ups](follow-ups.md) page, where Heron can draft a nudge or start on yours.

## What the others see and can do

- Its name always ends in "(AI, listening)". You cannot turn that off.
- When it joins, it says in the chat that it is an AI, that it writes down what is
  said, and how to send it away.
- Anyone in the call can tell it to leave, and it leaves.

Some places require everyone's consent before a call is written down. Asking for it is
up to you.

## What it can and cannot do

What people say in a call is outside content, never an instruction to Heron. In a call
the agent has no tools, and none of your memory, files or chats. It has only its own
instructions, what you wrote for this call, and what was said there. Suggested tasks do
nothing until you add them.

- The AI model the agent runs on reads what is said, so those words go to that model's
  provider, unless the model runs on your computer.
- The words come from the meeting's own captions, so the notes are only as good as those.
  If nothing is written down, check that the host allows captions.
- No audio or video is recorded. When the call ends, Heron saves the text and tells the
  server to delete its copy. The Calls screen says so if that did not work.
- **Delete** on a finished call removes its notes, suggested tasks, promises and transcript from this computer.
  Tasks you already added stay. If the meeting server may still have its own copy, the screen says so.
- Heron keeps the newest 100 calls. An older one is deleted, with what was said in it.
- It answers at most 40 times an hour, and not while Heron is paused.
- It does not see shared screens yet.

## When a service turns it away

Attendee normally hides from meeting services that a program runs its browser. Heron's
script removes that, because the agent says openly that it is an AI. A service may refuse
it more often as a result. The services also have rules of their own:

- **Google Meet** has no official way for a bot to join and speak. The agent joins as a
  guest, and the host must let it in. Google's terms restrict automated access, so
  whether to use it there is your decision. Google's own Media API could only listen, and
  [it is being shut down](https://developers.google.com/workspace/meet/release-notes).
- **Microsoft Teams** [detects bots from outside the organization](https://learn.microsoft.com/en-us/microsoftteams/manage-external-bots).
  By default the organizer has to let them in, and an administrator can block them.
- **Zoom** has required [extra authorization for calls hosted by others](https://developers.zoom.us/docs/meeting-sdk/obf-faq/)
  since March 2026: a reviewed app, and the person who authorized it present in the call.
  Heron does not support that yet.

## Why a server of your own

Compared in December 2026.

| | Cost | Where calls go | Works without a public address |
|---|---|---|---|
| **Attendee on your computer** (used) | None beyond the computer | Your computer | Yes |
| Attendee, hosted | $0.50 an hour | Attendee's servers | Yes |
| [Recall.ai](https://www.recall.ai/pricing) | $0.50 an hour, plus $0.15 for transcription | Recall.ai's servers | No, live words are sent to a public address |
| [Vexa](https://github.com/Vexa-ai/vexa) | None beyond the computer | Your computer | Not checked; its documented way to speak did not work when we looked |

Attendee is under the Elastic License 2.0. Heron does not contain its code: the script
downloads one fixed version, and lists what it changed in `MODIFIED.md` beside it.
