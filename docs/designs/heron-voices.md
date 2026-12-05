# Voices for named agents

**Status:** Approved by the owner on 2026-12-04. Kokoro speaks through ONNX Runtime. Pocket speaks through sherpa-onnx when that feature and its pinned files are present.
**Date:** 2026-12-04

Heron should speak in a voice the owner can tell apart from a generic system voice, on the Mac, with the network off, and fast enough that Talk can be interrupted. Each named agent gets one chosen voice. A download is checked before it is used. Cloning someone else's voice stays off.

The numbers below are other people's measurements, not a run on the owner's Mac. Treat a real-time factor under 1 as "faster than playback." Time to first audio is how long until the first sound. Both move with the chip, the runtime, and whether the model is already loaded.

## What was compared

| Engine | License | Size | Voices | Own voice per agent | Cloning | Apple Silicon speed | Rust path |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Kokoro-82M | Weights Apache-2.0. `kokoro-onnx` is MIT. | About 82M parameters. ONNX about 310 MB fp32, about 88–92 MB 8-bit. One voice file is about 0.5 MB. | v1.0 lists 54 voices across 8 languages. sherpa-onnx packs 53 or 103 depending on the bundle. | Yes. A voice id, no recording. | No. | An M5 shootout measured about 0.09–0.10 real-time factor once warm. An M4 bench measured about 15× realtime and about 490 ms to first audio on the GPU. | `sherpa-onnx` Rust API, ONNX Runtime inside that library. |
| Pocket TTS (Kyutai) | Code MIT. Released weights CC-BY-4.0. Check each bundled voice. | Small ONNX pieces. int8 packs are the ones sherpa-onnx ships. | A named catalog (alba, anna, and others). A wav file is a second way to pick a voice. | Yes, from the catalog. | Yes, from a reference clip, with no transcript. | An M4 bench put the warm first audio near 44 ms and about 8× realtime on CPU. | Same `sherpa-onnx` Rust API. |
| Piper | Voices were MIT. The maintained engine `piper1-gpl` is GPL-3.0. Read each voice card. | About 20–75 MB per voice. | A large catalog, one voice per small model. A LibriTTS pack has hundreds of speakers. | Yes, by picking a voice file. | No. | Fastest preset voice in the M4 bench: about 208 ms to first audio and about 32× realtime. Sounds flatter than the newer models. | ONNX, including sherpa-onnx. GPL on the current engine is the problem. |
| Chatterbox (Resemble) | MIT. The project said in August 2026 that it is retired research. | Turbo 350M, Nano 110M, earlier models about 500M. | Zero-shot. A reference clip is the voice. | Only by storing a clip per agent. | Yes, from a few seconds of audio. | An M5 shootout was about real time. An M4 note was about 1.1× realtime. Tight for barge-in. | Python or a sidecar. No first-class Rust binding found. |
| Sesame CSM-1B | Apache-2.0. The base model has no fine-tuned speaker. | About 1–1.5B. An MLX fp16 pack is about 3.3 GB. | None. A reference clip is required. | Only by storing a clip. | Yes. That is how a voice is chosen. | An MLX port claims about 120 ms to first audio and a real-time factor of about 0.5–0.9 for int8. An M3 Ultra streaming run measured 310–368 ms to first audio. | Python or MLX, not the Rust ONNX path. |
| Orpheus 3B | Code Apache-2.0. Weights are Llama-based and gated. The authors said the weights should follow the Llama license. | About 3.8B. | 8 English names on the production model. | Yes, by name. | Yes, zero-shot. The authors say not to impersonate without consent. | The authors quote about 200 ms streaming, about 100 ms with input streaming, on a GPU they do not name. Too heavy to sit next to the chat model on a laptop. | A Python or vLLM sidecar. |
| F5-TTS | Code MIT. Weights CC-BY-NC-4.0 because of the Emilia data. | About 336M. An MLX fp16 pack is about 670 MB. | No catalog. A reference clip plus its transcript. | Only by storing a clip. | Yes. | An M5 shootout was about 2.5× slower than playback. An M5 Pro bench was about 0.57 at 16 steps. Not the live-voice path. | MLX or Python. |
| StyleTTS 2 | Code MIT. The authors also require disclosure, or consent, when a voice is not already in the training set. Official inference pulls in GPL phonemizer code. | About 150–190M. About 1.2 GB resident on Metal in one report. | A few stock speakers, plus a reference clip. | Yes for the stock speakers. | Yes, from a few seconds. | One M-series report was several times realtime on Metal for a short sentence. | Python. GPL phonemizer unless a separate MIT phonemizer is used. |

Also looked at, and not recommended for the first voice: Qwen3-TTS (Apache-2.0, strong, but about 0.24× realtime on a 16 GB M4) and Supertonic 3 (OpenRAIL-M, archived by the publisher in 2026).

## Recommendation

Use two engines, both local, both behind one Rust trait.

**Default: Kokoro-82M v1.0 through sherpa-onnx.** It is permissively licensed, small, has dozens of distinct voices, and does not clone. On published Apple Silicon numbers it stays ahead of playback, which is what barge-in needs. Heron assigns each agent a voice id such as `af_bella` or `am_adam`. The macOS system voice remains the fallback when the file is not on disk, so a new install still speaks.

**Optional, off until the owner downloads it: Pocket TTS through the same sherpa-onnx API.** It is the higher-quality local voice that still ran several times realtime on an M4. Agents pick a catalog voice. The reference-audio path exists and stays unwired until the owner turns cloning on.

Chatterbox Turbo is the closest quality alternative and the one to revisit if Pocket's catalog voices are not distinct enough. It is MIT, but the project is unmaintained, it wants a reference clip, and published M-series runs sit near real time. Do not make it the default.

Do not use Piper as the voice the owner hears. It is faster and sounds more generic, and the maintained engine is GPL. Do not use F5-TTS, CSM, or Orpheus as the default. F5's weights are non-commercial and slow. CSM and Orpheus need a clip or a multi-gigabyte model next to the chat model.

## How it fits Heron

The agent profile gains a voice field: engine (`system`, `kokoro`, or `pocket`) and voice id. The composer chip and the agent editor already identify the agent. They gain a voice picker that lists only voices for engines that are installed. Two agents may share a voice. Heron's own voice is a Kokoro id once that model is present, and the system voice until then.

Synthesis is a cancellable stream of PCM. Talk plays it. Barge-in, already specified, drops the stream and the playback. The engine must not finish a sentence the owner has cut off.

A model file is downloaded only when the owner asks, from a URL pinned in the app, over HTTPS, into the Heron home. Before it is loaded, Heron checks the SHA-256 published next to that pin. A mismatch deletes the file and leaves the system voice in place. Synthesis never opens a network connection. There is no cloud voice API.

Voice cloning is off. Kokoro cannot do it, which is why it is the default. Pocket's reference-audio argument is not passed. If the owner later wants his own voice, that is a separate action in Settings: he records himself in the app, Heron stores that clip outside the workspace, and only then may an agent use it. The agent cannot point the clip at a file in the working folder, an email, or a download. Cloning a voice that is not the owner's is out of scope.

## What this does not build

No engine, no download, and no voice picker in this change. The next build, after the owner picks, is Kokoro only: one pinned file, one checksum, one voice id on the agent, system voice if the file is missing. Pocket waits until Kokoro is speaking in the Talk button.

## Sources

- Kokoro model card and ONNX sizes: [hexgrad/Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M), [onnx-community/Kokoro-82M-ONNX](https://huggingface.co/onnx-community/Kokoro-82M-ONNX).
- Kokoro on an M5 and the five-model shootout: [The Local TTS Shootout](https://tts.swaroop.se/).
- M4 bench (Piper, Kokoro, Pocket, Chatterbox, Qwen3): [tts-bench mac-default](https://5uck1ess.github.io/tts-bench/mac-default/speed.html).
- sherpa-onnx Rust TTS, including Kokoro and Pocket: [sherpa-onnx tts.rs](https://docs.rs/sherpa-onnx/latest/src/sherpa_onnx/tts.rs.html).
- Pocket: [kyutai-labs/pocket-tts](https://github.com/kyutai-labs/pocket-tts/), [sherpa PocketTTS](https://k2-fsa.github.io/sherpa/onnx/tts/pocket.html). Weights CC-BY-4.0 per the sherpa model registry notes.
- Piper engine license: [OHF-Voice/piper1-gpl](https://github.com/OHF-Voice/piper1-gpl/).
- Chatterbox retirement and sizes: [resemble-ai/chatterbox](https://github.com/resemble-ai/chatterbox/).
- Sesame CSM: [SesameAILabs/csm](https://github.com/sesameailabs/csm), [CSM-1B-MLX-fp16](https://huggingface.co/aufklarer/CSM-1B-MLX-fp16).
- Orpheus: [canopyai/Orpheus-TTS](https://github.com/canopyai/Orpheus-TTS). Weight license discussion: issue 29 on that repo.
- F5-TTS: [SWivid/F5-TTS](https://github.com/SWivid/F5-TTS). Code MIT, weights CC-BY-NC.
- StyleTTS 2: [yl4579/StyleTTS2](https://github.com/yl4579/StyleTTS2).
