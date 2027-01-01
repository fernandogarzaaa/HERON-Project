#!/usr/bin/env python3
"""CPU bake-off for Kokoro-82M, Pocket TTS, and the ZONOS3-Mini ONNX language-model graph.

Run from the repository root:

    python3 bench/tts/harness.py --help

Each engine runs in its own process so thread env vars are set before the
runtime is imported, and so one model's weights are released before the next
load. Weights are downloaded into the cache directory and are not committed.

Real-time factor (RTF) is wall-clock seconds divided by seconds of audio the
call returned. RTF below 1 is faster than real time. ZONOS3-Mini has no
end-to-end ONNX pipeline in the published graph repo (the tokenizer, sampler
and speaker encoder are not in that repo), so that engine times one language
model decode step and converts it with the publisher's 15 Hz frame rate. That
row is labelled lm_decode_step and is not an utterance RTF.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import platform
import subprocess
import sys
import threading
import time
import traceback
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from metrics import audio_seconds, median, read_vm_kib, real_time_factor

HERE = Path(__file__).resolve().parent
KOKORO_MODEL_URL = (
    "https://github.com/thewh1teagle/kokoro-onnx/releases/download/"
    "model-files-v1.1/kokoro-v1.0.onnx"
)
KOKORO_VOICES_URL = (
    "https://github.com/thewh1teagle/kokoro-onnx/releases/download/"
    "model-files-v1.1/voices-v1.0.bin"
)
ZONOS_LM_URL = (
    "https://huggingface.co/melser/ZONOS3-Mini-onnx/resolve/main/models/fp32/lm.onnx"
)
ZONOS_LM_DATA_URL = (
    "https://huggingface.co/melser/ZONOS3-Mini-onnx/resolve/main/"
    "models/fp32/lm.onnx.data"
)
# Published by the ONNX conversion card: one frame is 1/15 s of audio, and
# real time therefore needs a step under about 0.067 s. Used only to turn a
# measured step time into an estimated RTF. This harness does not measure the
# frame rate.
ZONOS_FRAMES_PER_SECOND = 15.0
# A catalog voice name, not an audio file. Passing a wav URL asks for the
# voice-cloning checkpoint, which Hugging Face gates behind accepting terms.
POCKET_VOICE = "alba"


def download(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_file() and dest.stat().st_size > 0:
        return
    partial = dest.with_suffix(dest.suffix + ".partial")
    request = urllib.request.Request(url, headers={"User-Agent": "heron-tts-bench"})
    with urllib.request.urlopen(request, timeout=120) as response, partial.open("wb") as out:
        while True:
            chunk = response.read(1024 * 1024)
            if not chunk:
                break
            out.write(chunk)
    partial.replace(dest)


def opset_of(path: Path) -> list[dict[str, int | str]]:
    import onnx

    model = onnx.load(str(path), load_external_data=False)
    return [{"domain": item.domain, "version": int(item.version)} for item in model.opset_import]


class PeakRss:
    """Highest VmRSS observed while a timed call is running, in KiB."""

    def __init__(self) -> None:
        self.peak_kib = read_vm_kib("VmRSS")
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._sample, daemon=True)

    def __enter__(self) -> PeakRss:
        self._thread.start()
        return self

    def __exit__(self, *exc: object) -> None:
        self._stop.set()
        self._thread.join(timeout=1)

    def _sample(self) -> None:
        while not self._stop.is_set():
            rss = read_vm_kib("VmRSS")
            if rss is not None and (self.peak_kib is None or rss > self.peak_kib):
                self.peak_kib = rss
            self._stop.wait(0.02)


def ort_session(path: Path, threads: int):
    import onnxruntime as ort

    options = ort.SessionOptions()
    options.intra_op_num_threads = threads
    options.inter_op_num_threads = 1
    options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    session = ort.InferenceSession(
        str(path), sess_options=options, providers=["CPUExecutionProvider"]
    )
    # kokoro-onnx's from_session reads this attribute for its config object.
    session._model_path = str(path)  # type: ignore[attr-defined]
    return session


def load_texts(path: Path) -> list[dict[str, str]]:
    texts = json.loads(path.read_text(encoding="utf-8")).get("texts") or []
    if not texts or not all(item["text"].strip() for item in texts):
        raise ValueError(f"{path} needs at least one text, and none may be empty")
    return list(texts)


def summarise_runs(runs: list[dict[str, float]]) -> dict[str, float]:
    return {
        "rtf_median": median([item["rtf"] for item in runs]),
        "first_audio_s_median": median([item["first_audio_s"] for item in runs]),
        "wall_s_median": median([item["wall_s"] for item in runs]),
        "audio_s_median": median([item["audio_s"] for item in runs]),
        "runs": len(runs),
    }


def worker_kokoro(args: argparse.Namespace) -> dict[str, object]:
    import numpy as np
    from kokoro_onnx import Kokoro

    cache = Path(args.cache)
    model_path = cache / "kokoro" / "kokoro-v1.0.onnx"
    voices_path = cache / "kokoro" / "voices-v1.0.bin"
    download(KOKORO_MODEL_URL, model_path)
    download(KOKORO_VOICES_URL, voices_path)
    kokoro = Kokoro.from_session(ort_session(model_path, args.threads), str(voices_path))
    kokoro.create("Warm up.", voice="af_heart", lang="en-us", sentence_pause=0.0, clause_pause=0.0)
    per_text = []
    for item in load_texts(Path(args.texts)):
        runs = []
        for _ in range(args.runs):
            runs.append(asyncio.run(time_kokoro_stream(kokoro, item["text"])))
        per_text.append({"id": item["id"], "chars": len(item["text"]), **summarise_runs(runs), "samples": runs})
    return engine_record(
        "kokoro-82m",
        args,
        measured=True,
        kind="utterance",
        files=file_sizes(model_path, voices_path),
        opset=opset_of(model_path),
        sample_rate=24000,
        notes=(
            "kokoro-onnx create_stream, voice af_heart, lang en-us, speed 1, "
            "sentence_pause 0, clause_pause 0. intra_op_num_threads is the thread "
            "count; inter_op_num_threads is 1. First audio is the first yielded chunk. "
            "Phonemization is inside the timed region. Silence padding is off so the "
            "audio duration is synthesized speech, not inserted pauses."
        ),
        texts=per_text,
        extra={"numpy": np.__version__},
    )


async def time_kokoro_stream(kokoro: object, text: str) -> dict[str, float]:
    import numpy as np

    chunks: list[np.ndarray] = []
    first: float | None = None
    started = time.perf_counter()
    with PeakRss() as peak:
        async for audio, rate in kokoro.create_stream(  # type: ignore[attr-defined]
            text,
            voice="af_heart",
            lang="en-us",
            speed=1.0,
            sentence_pause=0.0,
            clause_pause=0.0,
        ):
            if first is None:
                first = time.perf_counter() - started
            chunks.append(np.asarray(audio).ravel())
        wall = time.perf_counter() - started
    if not chunks or first is None:
        raise RuntimeError("Kokoro stream produced no audio")
    samples = int(sum(len(chunk) for chunk in chunks))
    heard = audio_seconds(samples, int(rate))
    return {
        "wall_s": wall,
        "first_audio_s": first,
        "audio_s": heard,
        "rtf": real_time_factor(wall, heard),
        "peak_rss_kib": peak.peak_kib,
    }


def worker_pocket(args: argparse.Namespace) -> dict[str, object]:
    import torch
    from pocket_tts import TTSModel

    torch.set_num_threads(args.threads)
    model = TTSModel.load_model(language="english")
    voice = model.get_state_for_audio_prompt(POCKET_VOICE)
    model.generate_audio(voice, "Warm up.")
    per_text = []
    for item in load_texts(Path(args.texts)):
        runs = []
        for _ in range(args.runs):
            runs.append(time_pocket_stream(model, voice, item["text"]))
        per_text.append({"id": item["id"], "chars": len(item["text"]), **summarise_runs(runs), "samples": runs})
    weight_bytes = None
    origin = getattr(model, "origin", None)
    if origin is not None:
        root = Path(str(origin))
        if root.exists():
            weight_bytes = sum(path.stat().st_size for path in root.rglob("*") if path.is_file())
    return engine_record(
        "pocket-tts",
        args,
        measured=True,
        kind="utterance",
        files={"checkpoint_tree_bytes": weight_bytes},
        opset=None,
        sample_rate=int(model.sample_rate),
        notes=(
            "pocket-tts 4.0.1 TTSModel.load_model(language='english'), catalog voice "
            "'alba' prepared once outside the timed region. A wav URL was not used: "
            "that path requires the gated voice-cloning checkpoint. "
            "torch.set_num_threads is the requested count. generate_audio_stream also "
            "starts its own decoder thread, so a 1-thread setting still uses a second "
            "core for the codec. This engine is PyTorch, not ONNX. Weights are CC-BY-4.0."
        ),
        texts=per_text,
        extra={"torch": torch.__version__, "torch_threads": torch.get_num_threads()},
    )


def time_pocket_stream(model: object, voice: object, text: str) -> dict[str, float]:
    import torch

    chunks: list[torch.Tensor] = []
    first: float | None = None
    started = time.perf_counter()
    with PeakRss() as peak:
        for chunk in model.generate_audio_stream(voice, text):  # type: ignore[attr-defined]
            if first is None:
                first = time.perf_counter() - started
            chunks.append(chunk.detach().cpu().reshape(-1))
        wall = time.perf_counter() - started
    if not chunks or first is None:
        raise RuntimeError("Pocket TTS produced no audio")
    audio = torch.cat(chunks)
    samples = int(audio.shape[-1])
    rate = int(model.sample_rate)  # type: ignore[attr-defined]
    heard = audio_seconds(samples, rate)
    return {
        "wall_s": wall,
        "first_audio_s": first,
        "audio_s": heard,
        "rtf": real_time_factor(wall, heard),
        "peak_rss_kib": peak.peak_kib,
    }


def worker_zonos_lm(args: argparse.Namespace) -> dict[str, object]:
    import numpy as np

    cache = Path(args.cache) / "zonos"
    graph = cache / "lm.onnx"
    weights = cache / "lm.onnx.data"
    download(ZONOS_LM_URL, graph)
    download(ZONOS_LM_DATA_URL, weights)
    session = ort_session(graph, args.threads)
    # One warmup step, then the requested number of timed steps. State is fed
    # back so the step is a decode, not a fresh prefill. The tokens are zeros:
    # this times the graph, it does not synthesize speech.
    feeds = zonos_feeds(past=0)
    session.run(None, feeds)
    runs = []
    past = 0
    state = {
        "past_k": feeds["past_k"],
        "past_v": feeds["past_v"],
        "conv_state": feeds["conv_state"],
        "gdn_state": feeds["gdn_state"],
    }
    for _ in range(args.runs):
        feeds = zonos_feeds(past=past, state=state)
        started = time.perf_counter()
        with PeakRss() as peak:
            outputs = session.run(None, feeds)
        wall = time.perf_counter() - started
        state = {
            "past_k": outputs[1],
            "past_v": outputs[2],
            "conv_state": outputs[3],
            "gdn_state": outputs[4],
        }
        past = int(outputs[1].shape[1])
        frame = 1.0 / ZONOS_FRAMES_PER_SECOND
        runs.append(
            {
                "wall_s": wall,
                "first_audio_s": wall,
                "audio_s": frame,
                "rtf": real_time_factor(wall, frame),
                "peak_rss_kib": peak.peak_kib,
            }
        )
    del np
    return engine_record(
        "zonos3-mini-lm",
        args,
        measured=True,
        kind="lm_decode_step",
        files=file_sizes(graph, weights),
        opset=opset_of(graph),
        sample_rate=None,
        notes=(
            "ONNX language-model graph only (melser/ZONOS3-Mini-onnx models/fp32/lm.onnx). "
            "The published conversion does not include the tokenizer, text normalisation, "
            "sampler or speaker encoder, and this process did not load the 4 GiB codec "
            "decoder, so no audio was produced. RTF here is step time divided by 1/15 s, "
            "using the conversion card's 15 Hz frame rate. A step uses zero token ids and "
            "a zero speaker vector. inter_op_num_threads is 1."
        ),
        texts=[{"id": "decode-step", "chars": 0, **summarise_runs(runs), "samples": runs}],
        extra={"frames_per_second_assumed": ZONOS_FRAMES_PER_SECOND},
    )


def zonos_feeds(past: int, state: dict | None = None):
    import numpy as np

    feeds = {
        "ids": np.zeros((1, 11), dtype=np.int64),
        "speaker_vec": np.zeros((1, 192), dtype=np.float32),
        "speaker_flag": np.zeros((1,), dtype=np.int64),
        "cond_index": np.zeros((1,), dtype=np.int64),
        "past_k": np.zeros((2, past, 4, 32), dtype=np.float32),
        "past_v": np.zeros((2, past, 4, 32), dtype=np.float32),
        "conv_state": np.zeros((9, 1536, 3), dtype=np.float32),
        "gdn_state": np.zeros((9, 4, 128, 128), dtype=np.float32),
    }
    if state is not None:
        feeds.update(state)
    return feeds


def file_sizes(*paths: Path) -> dict[str, int]:
    return {path.name: path.stat().st_size for path in paths}


def engine_record(
    engine: str,
    args: argparse.Namespace,
    *,
    measured: bool,
    kind: str,
    files: dict,
    opset: list | None,
    sample_rate: int | None,
    notes: str,
    texts: list,
    extra: dict | None = None,
) -> dict[str, object]:
    import onnxruntime as ort

    record: dict[str, object] = {
        "engine": engine,
        "measured": measured,
        "kind": kind,
        "threads": args.threads,
        "omp_num_threads": os.environ.get("OMP_NUM_THREADS"),
        "files": files,
        "opset": opset,
        "sample_rate": sample_rate,
        "notes": notes,
        "texts": texts,
        "onnxruntime": ort.__version__,
        "providers": ort.get_available_providers(),
        "peak_rss_kib_process": read_vm_kib("VmHWM"),
    }
    if extra:
        record.update(extra)
    return record


def machine() -> dict[str, object]:
    return {
        "platform": platform.platform(),
        "machine": platform.machine(),
        "processor": platform.processor(),
        "python": platform.python_version(),
        "cpu_count": os.cpu_count(),
    }


WORKERS = {
    "kokoro": worker_kokoro,
    "pocket": worker_pocket,
    "zonos-lm": worker_zonos_lm,
}


def run_worker(args: argparse.Namespace) -> int:
    try:
        record = WORKERS[args.worker](args)
    except Exception as exc:
        record = {
            "engine": args.worker,
            "measured": False,
            "threads": args.threads,
            "error": f"{type(exc).__name__}: {exc}",
            "traceback": traceback.format_exc(),
        }
        json.dump(record, sys.stdout)
        sys.stdout.write("\n")
        return 1
    json.dump(record, sys.stdout)
    sys.stdout.write("\n")
    return 0


def spawn(python: str, worker: str, threads: int, args: argparse.Namespace) -> dict:
    env = os.environ.copy()
    env["OMP_NUM_THREADS"] = str(threads)
    env["MKL_NUM_THREADS"] = str(threads)
    env["OMP_WAIT_POLICY"] = "PASSIVE"
    command = [
        python,
        str(Path(__file__).resolve()),
        "--worker",
        worker,
        "--threads",
        str(threads),
        "--runs",
        str(args.runs),
        "--cache",
        args.cache,
        "--texts",
        args.texts,
    ]
    completed = subprocess.run(command, env=env, text=True, capture_output=True)
    line = completed.stdout.strip().splitlines()
    if not line:
        return {
            "engine": worker,
            "measured": False,
            "threads": threads,
            "error": "worker produced no JSON",
            "stderr": completed.stderr[-4000:],
            "returncode": completed.returncode,
        }
    try:
        record = json.loads(line[-1])
    except json.JSONDecodeError as exc:
        return {
            "engine": worker,
            "measured": False,
            "threads": threads,
            "error": f"JSONDecodeError: {exc}",
            "stdout": completed.stdout[-2000:],
            "stderr": completed.stderr[-2000:],
        }
    record["returncode"] = completed.returncode
    if completed.returncode != 0 and "stderr" not in record:
        record["stderr"] = completed.stderr[-4000:]
    return record


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="On-device TTS CPU bake-off")
    parser.add_argument("--worker", choices=sorted(WORKERS), help=argparse.SUPPRESS)
    parser.add_argument("--threads", type=int, default=1)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--cache", default=str(HERE / ".cache"))
    parser.add_argument("--texts", default=str(HERE / "texts.json"))
    parser.add_argument("--python", default=sys.executable)
    parser.add_argument("--engines", default="kokoro,pocket,zonos-lm")
    parser.add_argument("--thread-list", default="1,2,4")
    parser.add_argument("--out", default="")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    if args.worker:
        return run_worker(args)
    engines = [item for item in args.engines.split(",") if item]
    try:
        threads = [int(item) for item in args.thread_list.split(",") if item]
    except ValueError:
        print("thread counts must be integers", file=sys.stderr)
        return 2
    if not engines or not threads or min(threads) < 1 or args.runs < 1:
        print("choose an engine, positive thread counts and at least one run", file=sys.stderr)
        return 2
    unknown = [item for item in engines if item not in WORKERS]
    if unknown:
        print(f"unknown engine: {', '.join(unknown)}", file=sys.stderr)
        return 2
    if set(engines) - {"zonos-lm"}:  # the only one that speaks no text
        try:
            load_texts(Path(args.texts))
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
            print(f"no texts to speak: {exc}", file=sys.stderr)
            return 2
    results = []
    for engine in engines:
        for count in threads:
            print(f"running {engine} threads={count}", file=sys.stderr)
            results.append(spawn(args.python, engine, count, args))
    payload = {
        "measured_on": machine(),
        "method": {
            "rtf": "wall_seconds / audio_seconds",
            "runs": args.runs,
            "warmup_per_process": 1,
            "intra_op_threads": "the listed thread count",
            "inter_op_threads": 1,
            "pauses": "Kokoro sentence and clause pauses set to 0",
        },
        "results": results,
    }
    text = json.dumps(payload, indent=2)
    if args.out:
        Path(args.out).write_text(text + "\n", encoding="utf-8")
    print(text)
    failed = [item for item in results if not item.get("measured")]
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
