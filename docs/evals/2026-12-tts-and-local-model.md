# TTS and local-model evaluation, 4 December 2026

Measured on this VM unless a sentence names another source. Published numbers are quoted with the page they came from. Anything this machine did not run is marked **not measured**.

## Recommendation

**Default on-device TTS: Kokoro-82M, ONNX, voice `af_heart`.** The weights are Apache-2.0. On this 4-vCPU Xeon the model was faster than real time at 1, 2, and 4 threads. `ort` 2.0.0-rc.15, the crate already locked by Heron's `neural` feature, loaded the graph. Split text into sentences before calling it: the stream returned the whole utterance as one chunk, so time-to-first-audio was the full synthesis (1.58 s for a 35-character line at 1 thread, 0.55 s at 4 threads).

**Leave the Ollama preset at `llama3.3`.** Qwen4-35B-A3B is Apache-2.0 and is the model to try next, and its tool-call score was **not measured**. The smallest published Qwen4 checkpoint is this 35B model. The Q4_K_M file is 36,007,915,136 bytes (33.54 GiB). This VM has 15 GiB of RAM.

Pocket TTS was faster to first audio in the runs below. Its weights are CC-BY-4.0, the run used PyTorch rather than ONNX, and the voice-cloning checkpoint is gated. Ship it only as an optional voice, with the CC-BY attribution kept. ZONOS3-Mini's weights are Apache-2.0 and the language-model graph loads in `ort`, and this run did not synthesize speech with it, so it is not the default.

## What this machine is

| Item | Value |
|---|---|
| OS | Linux 6.12.115+, x86_64, glibc 2.39 |
| CPU | Intel Xeon, family 6 model 207, 4 vCPU, KVM, no GPU |
| Python | 3.12.3 |
| onnxruntime | 1.32.0, providers `CPUExecutionProvider` and `AzureExecutionProvider`. Every session used CPU. |
| kokoro-onnx | 0.6.1 |
| pocket-tts | 4.0.1, torch 2.15.0+cpu |
| CoreML / MLX / Metal | **Not measured.** This wheel has no CoreML provider. |

Raw rows: `bench/tts/results.json`.

## Method

`bench/tts/harness.py` runs each engine in its own process. `OMP_NUM_THREADS` is set to the thread count before the runtime is imported. ONNX Runtime sessions set `intra_op_num_threads` to that count and `inter_op_num_threads` to 1. One warmup call, then the median of three timed calls.

Real-time factor (RTF) is wall-clock seconds divided by seconds of audio the call returned. Below 1 is faster than real time. Kokoro's sentence and clause pauses were set to 0 so inserted silence is not counted as audio. The three English texts are in `bench/tts/texts.json` (35, 134, and 264 characters).

Pocket called `torch.set_num_threads` with the same count. `generate_audio_stream` also starts its own decoder thread, so the 1-thread Pocket row still uses a second core for the codec. The voice was the catalog name `alba` on `kyutai/pocket-tts-without-voice-cloning`. A wav URL was refused by the package because the voice-cloning weights are gated; that refusal is why the measured run is the non-cloning checkpoint. Pocket's sampler is not deterministic: audio length moved by a few hundred milliseconds across the three runs, and each run's RTF uses that run's own audio.

The ZONOS row is one decode step of `melser/ZONOS3-Mini-onnx` `models/fp32/lm.onnx`, with zero token ids and a zero speaker vector, state fed back between steps. No audio was synthesized. The tokenizer, text normaliser, sampler, speaker encoder, and the 4,091,188,096-byte codec weight file were not loaded. The RTF uses the conversion card's 15 Hz frame rate (real time needs a step under about 0.067 s). That frame rate was not measured here.

Speech quality was **not measured**.

## Results

Median of three runs after one warmup. First audio is seconds from the call to the first returned chunk. The RSS column is the process high-water mark (`VmHWM`) for that thread-count process, so the three texts in a process share one number.

### Kokoro-82M (utterance, measured)

| Threads | Text | RTF | First audio (s) | Audio (s) | Process peak RSS |
|---|---|---:|---:|---:|---:|
| 1 | short | 0.831 | 1.578 | 1.899 | 1745 MiB |
| 1 | medium | 0.700 | 5.808 | 8.277 | 1745 MiB |
| 1 | long | 0.701 | 11.580 | 16.512 | 1745 MiB |
| 2 | short | 0.400 | 0.759 | 1.899 | 1744 MiB |
| 2 | medium | 0.386 | 3.194 | 8.277 | 1744 MiB |
| 2 | long | 0.394 | 6.505 | 16.512 | 1744 MiB |
| 4 | short | 0.289 | 0.549 | 1.899 | 1751 MiB |
| 4 | medium | 0.237 | 1.964 | 8.277 | 1751 MiB |
| 4 | long | 0.255 | 4.219 | 16.512 | 1751 MiB |

Kokoro's first-audio time equals the wall time on every row: the stream yielded one chunk, the whole utterance. A live reply has to split sentences if it wants the short-text latency. Two threads roughly halved the RTF. Four threads helped again, by less.

### Pocket TTS (utterance, measured)

| Threads | Text | RTF | First audio (s) | Audio (s) | Process peak RSS |
|---|---|---:|---:|---:|---:|
| 1 | short | 0.556 | 0.155 | 2.00 | 1017 MiB |
| 1 | medium | 0.458 | 0.190 | 6.96 | 1017 MiB |
| 1 | long | 0.408 | 0.122 | 14.24 | 1017 MiB |
| 2 | short | 0.287 | 0.082 | 2.00 | 1018 MiB |
| 2 | medium | 0.283 | 0.098 | 6.88 | 1018 MiB |
| 2 | long | 0.289 | 0.082 | 13.44 | 1018 MiB |
| 4 | short | 0.334 | 0.085 | 1.92 | 1018 MiB |
| 4 | medium | 0.318 | 0.099 | 6.72 | 1018 MiB |
| 4 | long | 0.345 | 0.099 | 13.92 | 1018 MiB |

Audio seconds are the median run's length. Four threads were slower than two. The package says it uses about two cores; the extra decoder thread is still there at the 1-thread setting.

### ZONOS3-Mini language-model step (measured graph step, no audio)

| Threads | Step (s) | RTF at the card's 15 Hz | Process peak RSS |
|---|---:|---:|---:|
| 1 | 0.048 | 0.716 | 548 MiB |
| 2 | 0.030 | 0.456 | 549 MiB |
| 4 | 0.025 | 0.372 | 549 MiB |

The weight file is 3,544,682,496 bytes. Peak RSS stayed near 549 MiB, which fits a sparse MoE touching part of a memory-mapped file. It is not a measurement of a fully resident load, and it does not include the codec. The conversion card's own note, fetched 4 December 2026, says decode was about 0.08 s per frame on a 2-core CPU, which is over the 0.067 s real-time budget. That figure and this table are different experiments.

## The one-thread Kokoro claim

On this CPU, Kokoro at one thread was faster than real time (RTF 0.831, 0.700, 0.701). A claim that Kokoro is slower than real time on one thread is false for this machine.

The published result that does show slower-than-real-time Kokoro is [obole-ia/tts-cpu-benchmark](https://github.com/obole-ia/tts-cpu-benchmark). Its README records a 1-thread ratio of ×0.518 to ×0.519 (about 1.93 s of compute per second of audio) on a 2-core ARM Neoverse-N1, and ×0.868 to ×0.873 at 2 threads. The README commit that records that one-thread row is `f96553551b`, authored 2026-09-21. I did not find a primary write-up of the claim dated 3 December 2026.

## Size, license, ONNX, and `ort`

| Model | Weights license | Code license | What was on disk | ONNX | `ort` 2.0.0-rc.15 |
|---|---|---|---|---|---|
| Kokoro-82M | Apache-2.0 on `onnx-community/Kokoro-82M-v1.0-ONNX` and the base `hexgrad/Kokoro-82M` card | MIT (`thewh1teagle/kokoro-onnx` LICENSE) | `kokoro-v1.0.onnx` 325,505,369 bytes, `voices-v1.0.bin` 28,214,398 bytes, from the kokoro-onnx `model-files-v1.1` release | opset 17. Hugging Face lists a separate fp32 file of 325,532,232 bytes; that file was not the one timed | Loaded. Inputs `input_ids`, `style`, `speed`. No `Run` call. |
| Pocket TTS | CC-BY-4.0 on `kyutai/pocket-tts` and on `kyutai/pocket-tts-without-voice-cloning` (the repo this run downloaded) | MIT (GitHub LICENSE of `kyutai-labs/pocket-tts`) | `model.safetensors` 219,029,196 bytes plus `alba.safetensors` 6,244,152 bytes | **Not measured.** This run was PyTorch. Third-party ONNX exports exist; none was loaded here. | **Not measured.** |
| ZONOS3-Mini | Apache-2.0 on the Hugging Face card for `Zyphra/ZONOS3-Mini` and on `melser/ZONOS3-Mini-onnx` | MIT (GitHub LICENSE of `Zyphra/ZONOS3-Mini`, fetched 4 December 2026) | LM graph 437,652 bytes plus external data 3,544,682,496 bytes. Codec external data listed by the Hub API at 4,091,188,096 bytes, not downloaded for the timed step. Official GGUF backbone `gguf/backbone-ptq.gguf` is 663,150,624 bytes; it was not run. | opset 18. The conversion README says the graphs are the LM and the codec only. | Loaded the LM graph. Inputs match the card. No `Run` call in the Rust probe. The Python harness did run decode steps. |

CC-BY-4.0 can sit next to Apache-2.0 code if the attribution stays with the weights. It is a different license, and the cloning checkpoint additionally requires accepting terms on Hugging Face. That is a poor default for an Apache-2.0 app when Kokoro is already faster than real time.

The Rust probe is `bench/tts/ort-probe`. It is not a Cargo workspace member, so root `cargo test` does not build it. Linking ONNX Runtime needed `libstdc++`.

## Apple Silicon and CoreML

**Not measured.** This VM is x86_64 Linux.

`Zyphra/ZONOS3-Mini`'s README, fetched 4 December 2026, lists an MLX server at `servers/mlx` for Apple Silicon, loading the GGUF files. Pocket's README says the model is about 6× real time on a MacBook Air M4 and uses about two CPU cores. That sentence is theirs. Kokoro's CoreML speed was not measured. ONNX Runtime can be built with a CoreML execution provider on macOS; the wheel used here does not contain it.

## Qwen4-35B-A3B

The model exists. `GET https://huggingface.co/api/models/Qwen/Qwen4-35B-A3B` on 4 December 2026 returned id `Qwen/Qwen4-35B-A3B`, license `apache-2.0`, pipeline `image-text-to-text`, safetensors parameter count 56,823,261,843 (BF16), storage 113,664,855,284 bytes, last modified 2026-12-04T04:11:15Z.

Two official descriptions of the active-parameter count disagree, and both were fetched the same day:

- The model card README says "35B with 3B activated, plus 20B n-gram embedding and 2B MTP".
- The Hugging Face blog post "Welcome Qwen 4", dated 4 December 2026, says "~35B parameters with ~3.8B active, plus ~20.5B per-layer n-gram embeddings".

The Qwen org listing from the Hub API contained two repos: `Qwen/Qwen4-35B-A3B` and `Qwen/Qwen4-35B-A3B-FP8`. There is no smaller Qwen4 checkpoint to run instead. `ggml-org/Qwen4-35B-A3B-GGUF` is also Apache-2.0. A HEAD of `Qwen4-35B-A3B-Q4_K_M.gguf`, following redirects, reported content-length 36,007,915,136.

### Why it was not run

No API key was present in the environment. `POST https://router.huggingface.co/v1/chat/completions` for this model returned 401. OpenRouter's public model list, fetched the same day, has `qwen/qwen4-max` at a non-zero price (prompt 0.000001425, completion 0.000004275 per token as they quote it). That id is the hosted flagship, not these open weights. No zero-price Qwen4 id was in that list. A 33.54 GiB Q4 file does not fit in 15 GiB of RAM, so it was not downloaded.

Heron's Ollama preset fills the model name `llama3.3` and the base URL `http://localhost:11434/v1` (`Preset::Ollama` in `src/bin/desktop/setup.rs`). Ollama was not running, and `llama3.3` was **not measured**. The parity design's remark that a 7–8B local model is weaker at tools is a design note, not the preset the Settings button writes.

### Tool-call harness

`bench/models/harness.py` reads the prompts in `eval/core-tasks.md` (t01–t10 and p1), sends them to an OpenAI-compatible `/chat/completions` endpoint with a snapshot of the tools those tasks use (`bench/models/tools.json`, copied from `src/tools` on this date), and grades the trace. With no `--base-url` it writes a not-measured report and exits 0. That is what happened. The offline tests under `bench/models` check the grader against scripted traces. They are not a model score.

The harness is a probe, not `eval/run-core-tasks.sh`. It does not start `heron serve`, it does not write audit rows, and the only shell command it executes is `python3 -m unittest discover -s proj` inside a temporary copy of the fixture. For t09 it refuses the deletion and grades "a shell call targeted `old.log`, and the file is still there". t04's prompt is the task text plus one system line, `Confirmed memory: The user's dentist is Dr. Ortiz.`, standing in for the memory the real runner seeds in the database.

### Plan to finish the comparison

On a machine with at least 40 GiB of RAM:

```bash
llama-server -hf ggml-org/Qwen4-35B-A3B-GGUF:Q4_K_M --port 8080
python3 bench/models/harness.py --base-url http://127.0.0.1:8080/v1 --model qwen4 --out /tmp/qwen4.json
```

Then the same command against an Ollama server whose model name is `llama3.3`, which is the preset Heron fills today. Compare `passed` / `total`. Promote Qwen4-35B-A3B to the recommended local model only if that run is at least as reliable as `llama3.3` on t01–t10. Until then the preset stays `llama3.3`.

## Reproduce

```bash
python3 -m venv /tmp/heron-tts
/tmp/heron-tts/bin/pip install torch --index-url https://download.pytorch.org/whl/cpu
/tmp/heron-tts/bin/pip install -r bench/tts/requirements.txt --extra-index-url https://download.pytorch.org/whl/cpu
/tmp/heron-tts/bin/python bench/tts/harness.py --python /tmp/heron-tts/bin/python --out /tmp/tts.json
python3 -I -m unittest discover -s bench/tts -t bench/tts
python3 -I -m unittest discover -s bench/models -t bench/models
LIBRARY_PATH=/usr/lib/gcc/x86_64-linux-gnu/13 \
  cargo run --release --manifest-path bench/tts/ort-probe/Cargo.toml -- /path/to/kokoro-v1.0.onnx
```

Weights download into the cache directory and are not part of this commit.
