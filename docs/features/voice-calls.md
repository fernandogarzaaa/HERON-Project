# Call an agent

Talk with Heron or any of your agents as on the phone. The microphone stays open, the agent answers
out loud in its own voice, and you can cut in at any time.

## In the Mac app

- Press **Call** under the message box, next to an agent on the Agents screen, or Shift-Command-C.
- Just talk. The agent answers when you pause.
- Talk over it to stop it. A "yeah" or "mhm" does not stop it. "Stop" ends the answer.
- A nod or a "thanks" while it works or waits for your click does not stop the work either.
- On iPhone, what the microphone picks up of the agent's own voice is not shown or sent as your words.
- Say another agent's name first to talk with that one: "Mango, are the beds watered?"
- **Mute** closes your side. **Voice** changes how the agent sounds and lets you hear it at once.
- Escape shrinks the call to a bar, so you can use the rest of Heron. "Goodbye" or **Hang up** ends it.
  Work you asked for goes on.
- A call also ends when the screen locks or sleeps, when another user takes over the Mac, and after
  five minutes in which nobody speaks. Talk ends when the screen locks too.

A call looks like a video call. The agent is there as its 3D character: it looks at you while you
talk, thinks, waves when something needs your click, and its beak or mouth follows its voice. Change
how it looks by describing it ([avatars.md](avatars.md)). With Reduce Motion on, it holds still.
On the Mac it stands by the lake in 3D, at the hour it is: hills, trees and still water around it, darker at night.
The character is lit by the place it stands in, so its edges take the sky and ground of that hour.

What was said is in the conversation "Heard at the desk" among your chats.

A call works best with headphones. Heron takes its own voice out of what the microphone hears, and
says so on the call when the Mac can't do that. With a Bluetooth headset and other sound playing, it
listens through the Mac's own microphone, so the headset keeps its music quality.

## Heron can call you

See [heron-calls-you.md](heron-calls-you.md).

## What a call may do

The same as Talk. The words count as outside content, so every change asks, and only a click on the
screen approves it: a spoken "yes" does not. The agent says when something waits for you. Audio stays
in memory, words are recognized on this Mac, and no recording is kept. The words themselves are saved
in the conversation and go to the agent's model, as a typed message does.

A call from your iPhone can begin with Face ID, and then your words count as yours: see
[So Heron knows it's you](phone.md#so-heron-knows-its-you).

## Voices

Kokoro has 54 voices: American, British, Spanish, French, Hindi, Italian, Japanese, Portuguese and
Chinese. The Apple silicon app comes with 13 of them: Heart, and the 12 that Heron gives to new
agents. Pick Heron's in Settings › Voice and each agent's on the Agents screen; **Preview** says a line
before you save.

Get the rest under **Voice packs** in Settings › Voice: **Download** beside a language, or **Download
all** (about 21 MB). You can use a voice as soon as it has arrived, and it speaks without the internet.
If the voice you chose is not on this Mac, a Download button for it shows under the picker. The files
come from Hugging Face, and Heron keeps one only if its checksum matches the one built into Heron. A
download that fails or is cancelled can be started again, and keeps the voices that already arrived.

They speak English. A voice from another language reads English with its accent, and words in other
alphabets are left out. Heron knows how about 180,000 English words sound and works out the rest from
their spelling. espeak-ng (Settings › Voice) does better on names. Intel Macs use the Mac's own voice.

## Clone a voice

On the iPhone, open a bot, then **Voice**, then **Clone a voice**. A copy sounds related to the person. It
is not the same voice.

- First download what copies a voice, there or in Settings › Voice on the Mac. Its size, its languages
  and the memory it uses are shown before. **Remove** deletes it again, and the copies stay.
- **Pocket TTS** (230 MB, English) is enough to clone. **Qwen3-TTS** (2.5 GB, ten languages) makes every copy sound
  much closer to the person, though still not the same. It uses up to 4 GB of memory while a copy speaks, and warns
  before the download on a Mac with less than 16 GB. Each copy is prepared once, about 20 seconds in the
  background. Until then, and whenever Qwen3-TTS can't speak, you hear Pocket TTS.
- The person is there, is an adult, and reads three short texts aloud. The first is their yes. The texts hold
  words picked for that one time. Your computer listens to each one: the words must be there, in the voice that
  said yes. There is no way in for a recording, a video or a famous person.
- The recording is kept on your own computer, for your user only. The copy speaks in calls inside Heron,
  always named "(cloned)". It can't speak in video calls with others, nor while Agent Link is on.
- **Delete** removes the recording. Whoever spoke with it gets one of Heron's own voices.

Your iPhone can also make a **Personal Voice** of you (Settings, Accessibility, Personal Voice). Heron speaks
with it on that iPhone only. The character's mouth moves while it speaks, but can't follow the words, because iOS gives no app
its sound.

## For developers

- A call is `POST /api/voice/utterance` with `source: "talk"` and `call: true`, once for each phrase.
  The agent is told to answer in a few spoken sentences. If its last answer in that conversation is
  still going, it is stopped and what it had written is kept. Without `call` that is a 409.
- `interrupted: true` tells the agent that the owner cut its last answer off.
- `screen: "phone"` or `"car"` says where the call is held; the phones' door sets it. On a phone the agent is offered
  `show_card` (`src/tools/show_card.rs`), and in a car it is told to keep to words. The card comes live as a `call_card`
  event on the reply's stream, and its result `{"card": …}` is the tool's message in the conversation. A file's facts
  come from the disk, a link must have been in the conversation before, and no picture is ever loaded.
- None of these changes the verdict, the taint or the `room` policy. They are ignored for `desk`.
- `known_call` does, at the phones' door only: the pass of a call that began with Face ID (`src/server/signed.rs`). The verdict
  is then `owner`, and the turn runs as `Turn::KnownCall`, under the phone's ceiling and never above ask. When the
  pass counts no longer, the same conversation goes on as outside content.
- Speak the reply a sentence at a time with `GET /api/voice/speak`, as its `text` events arrive.
- "Stop" answers `{"stop": true}` and leaves the run going: the app ends it with `POST /api/cancel`.
- In the Mac app: `CallStore` is the call, `CallEars` hears it, and `CallWords` decides when a phrase
  is over and what interrupts.
- `CallWords`, `CallEars`, `ReplyStream`, `SpokenText` and `SpeechCollector` are shared with the iPhone app (`ios/HeronPhone`), so they
  use nothing that only the Mac has.
- The mouth comes from the sound: `SpeechMotion` in `shared/HeronAvatar` turns samples into how open,
  how wide and how stressed each 60th of a second is. `AvatarVoice` hands it to `AvatarFigure`.
- `src/pronounce.rs` turns English into Kokoro's sounds (cargo feature `pronounce`, part of `kokoro`).
  The voices and their checksums are in `packaging/macos/kokoro.sha256`, and the ones that come with the
  app in `packaging/macos/kokoro-starter.txt`.
- `GET /api/voices/packs` lists the packs with what is missing, and `job` with `state` (`running`,
  `done`, `failed`, `cancelled`), `received`, `bytes` and `error`. `POST` with `{"pack": "british"}`,
  `{"pack": "all"}` or `{"voice_id": "bf_lily"}` starts a download (409 while one runs), and `DELETE`
  cancels it (`src/voice_packs.rs`). `engines` lists what copies a voice, `{"engine": "pocket"}` downloads one,
  and `POST /api/voices/packs/remove` with the same body removes voices or an engine. Read `GET /api/voices` again when it ends.
- Clones: `src/voice_clones.rs` and `src/server/clones.rs`. `POST /api/voices/clones/start` gives the texts,
  `/take` gets each as it was read (16-bit sound at 24 kHz), and `DELETE /api/voices/clones/{id}`
  deletes one. `GET /api/voices/chosen` and `POST /api/voices/chosen/{agent}` are the choice of voice. A phone may
  use all of them. The core hears the words itself, with Parakeet 110M, and checks the voice with WeSpeaker.
- Another engine joins as an entry in `ENGINES` (`src/voice_packs.rs`) and a speaker in `src/speech.rs`. The copy
  is the recording itself, so it carries over.
- Qwen3-TTS (`src/qwen.rs`) speaks the same copies: they stay `pocket` voices with a `clone-…` id. The engine is the
  program `qwen-tts` in the app, which runs for one sentence, opens no port, and ends.
  What it prepares from a recording is `clone-….qwen.bin` beside it, and is deleted with it.
- Licences: Qwen3-TTS is Apache-2.0 and its engine MIT. Pocket TTS by Kyutai and Parakeet by NVIDIA are CC BY 4.0, which asks for the credit shown beside its Download button.
  sherpa-onnx is Apache-2.0. Kokoro's weights and misaki's dictionaries are Apache-2.0, misaki-rs is MIT. The notice
  ships in the app beside the voices. espeak-ng is GPL-3.0 and is not included.
