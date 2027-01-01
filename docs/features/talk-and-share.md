# Talk to your agents, and show them things

Every agent can be spoken to by name, answers in its own voice, and can be shown pictures,
recordings and documents.

## Talk to an agent by name

- Press **Talk** (or use hands-free listening, see [Agent Link](agent-link.md)) and start with a name:
  "Mango, are the beds watered?" The conversation goes on with Mango, without the name, until you
  call someone else, choose another agent in the app, or say nothing for 10 minutes.
- "Hey Mango", "Mango?" followed by the question, and an agent's call names work too. In Talk a name
  counts only when it sounds like calling someone, so "Mango smoothies are good" goes to the agent
  you were talking with. Hands-free, words with no name are ignored, as before.
- To keep talking without pressing anything, [call the agent](voice-calls.md).
- A new agent gets a voice no other agent has. Change it on the Agents screen. Voices that differ
  need Kokoro, which is in the Apple silicon app. Elsewhere all agents share the Mac's voice.
- The reply is said sentence by sentence while it is written. Code, tables and web addresses are
  left on screen. "Stop" ends the whole reply, and asking something new ends the old answer.
- In a team chat, what you say is put in the message box for you to check and send. With "Read
  replies aloud" on, each bot's post is read in its own voice.

Speaking changes nothing about permissions: a spoken turn asks before every change, and nothing you
say approves anything.

In the browser, wait for the conversation to open before sending. If you switch while a team
or project is still loading, the earlier request cannot replace the chat you chose.
While **Preparing…** appears, you can type the next message. Only the first
message starts a conversation.

If a send fails, you can edit the message and try again. If you already started
another draft, send or clear it first, then choose **Restore draft**.

When you switch between existing chats, this browser tab keeps each draft’s
text with its chat. This includes messages you take back with **Edit**. Reattach
files after switching. Reloading the page or closing the tab clears unsent drafts.
If you have yet to send the first message in a new chat, copy your draft before
leaving it.

## Share pictures, recordings and documents

In the Mac app use the paperclip, drop files on the message box, or paste with Command-V. In the
browser use Attach, drop, or paste. Up to six things go with one message, typed or spoken.
If you switch conversations or start a new one while a file loads, attach it again in
the conversation where you want to share it.

When you copy cells or text from an office app, Command-V pastes the words. Shift-Command-V shares the
picture that came with them.

| | Mac app | Browser |
|---|---|---|
| Pictures | any format macOS opens | what the browser opens |
| Recordings | any format macOS opens, up to 7 minutes, with the words written down on the Mac | WAV and MP3, without the words |
| Documents | PDF, Word, OpenDocument, RTF, text | text |

Pictures are made smaller (2,048 pixels at most) and lose their location and camera details before
they leave the app. You can ask about a picture again for 30 minutes.

What you share counts as outside content, so the conversation asks more often from then on.

## Which agent can see and hear

The Agents screen says so for each agent. It depends on the provider:

| Agent runs on | Pictures | Recordings |
|---|---|---|
| Claude, API key or Claude Code sign-in | yes | the words only |
| ChatGPT through Codex sign-in | yes | the words only |
| Gemini, API key | yes | yes |
| Gemini through Antigravity or Gemini CLI sign-in | no | the words only |
| OpenAI API key | depends on the model | on models with "audio" in the name |
| Other OpenAI-compatible address | tried, and dropped if refused | the words only |

An agent that can't take something is told so and says it, and you get a notice that names the file.
Heron does not send it to another provider on its own.

## For developers

- `src/senses.rs` decides what each model takes. `POST /api/chat` and `POST /api/voice/utterance`
  take `attachments: [{name, data, text}]`, with `data` in base64. `text` is a document's text or a
  recording's transcript.
- `GET /api/agents` has `senses: {see, hear}`, each `yes`, `no` or `maybe`.
- `link::addressee` finds the agent a transcript calls. The `verdict` event names it in `agent_id`.
- `POST /api/voice/activity {agent_id, state}` tells every client who is `speaking`, `listening` or
  `idle`, as an `agent_voice` event. A team bot without an agent is `account:<id>`, which
  `/api/voice/speak` also takes. A report holds for about 30 seconds unless it comes again (each sentence
  reported as played keeps "speaking" going); then the core says `idle`. The Mac app says its reports again every 10 seconds.
- `team_said {bot, speaker, text}` is one bot's finished post.
