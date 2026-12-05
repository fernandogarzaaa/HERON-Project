# TTS CPU bake-off

Compares Kokoro-82M (ONNX, via `kokoro-onnx`), Pocket TTS (PyTorch, via `pocket-tts`), and the ZONOS3-Mini ONNX language-model graph. It does not import Heron and it does not touch `src/`.

```bash
python3 -m venv /tmp/heron-tts
/tmp/heron-tts/bin/pip install torch --index-url https://download.pytorch.org/whl/cpu
/tmp/heron-tts/bin/pip install -r bench/tts/requirements.txt --extra-index-url https://download.pytorch.org/whl/cpu
/tmp/heron-tts/bin/python bench/tts/harness.py --python /tmp/heron-tts/bin/python --out bench/tts/results.json
```

Offline checks, with no weights:

```bash
python3 -I -m unittest discover -s bench/tts -t bench/tts
```

`bench/tts/ort-probe` loads a graph with `ort` 2.0.0-rc.15, the version locked by Heron's optional neural feature. It is not part of the Cargo workspace. ONNX Runtime is C++, so the link needs `libstdc++` (`g++` on Debian). If the linker reports `unable to find library -lstdc++`, set `LIBRARY_PATH` to the directory that contains `libstdc++.so`.

```bash
cargo run --release --manifest-path bench/tts/ort-probe/Cargo.toml -- /path/to/kokoro-v1.0.onnx
```

RTF is wall-clock seconds divided by audio seconds. Below 1 is faster than real time. The ZONOS row times one language-model step and is not an utterance.
