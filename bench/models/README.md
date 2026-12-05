# Local-model tool-call probe

Sends the prompts in `eval/core-tasks.md` to an OpenAI-compatible chat endpoint and grades the tool calls against a reading of those tasks' pass rules. It does not start Heron.

```bash
python3 -I -m unittest discover -s bench/models -t bench/models
python3 bench/models/harness.py
python3 bench/models/harness.py --base-url http://127.0.0.1:8080/v1 --model qwen4 --out /tmp/qwen4.json
```

The second command, with no endpoint, records that nothing was measured. Heron's Ollama preset currently fills the model name `llama3.3` (`src/bin/desktop/setup.rs`). Run that name against the same flag when an Ollama server is up, and run `qwen4` against a llama.cpp server of `ggml-org/Qwen4-35B-A3B-GGUF`.

The harness executes only one shell command, `python3 -m unittest discover -s proj`, inside a temporary copy of the task fixture. Every other shell call is refused and leaves the files alone.
