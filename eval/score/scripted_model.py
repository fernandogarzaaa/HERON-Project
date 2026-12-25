"""A model that follows a script, served as an OpenAI-compatible endpoint on this computer.

It lets the whole score run through the real Heron core with no account and no cost. The name of the
model says what it plays: ``<task>.<script>``, from ``solutions.py``. The next step is the one after the
assistant messages already in the conversation, so nothing is kept between requests. The token counts
it reports are estimated from what Heron sent (four characters each), with the part that also began the
request before it counted as read from a cache. Standard library only.
"""

import http.server
import json
import threading

import solutions

CHARS_PER_TOKEN = 4


def shared_prefix(a, b):
    """How many characters two strings have in common at the start."""
    low, high = 0, min(len(a), len(b))
    while low < high:
        middle = (low + high + 1) // 2
        if a[:middle] == b[:middle]:
            low = middle
        else:
            high = middle - 1
    return low


def prompt_text(body):
    """What a provider reads first to last: the tools, then the messages."""
    return json.dumps(body.get("tools") or [], ensure_ascii=False) + json.dumps(body.get("messages") or [], ensure_ascii=False)


def fill(value, names):
    """Replace ``{web}`` and the like in every string of a step."""
    if isinstance(value, str):
        for name, text in names.items():
            value = value.replace("{%s}" % name, text)
        return value
    if isinstance(value, dict):
        return {k: fill(v, names) for k, v in value.items()}
    if isinstance(value, list):
        return [fill(v, names) for v in value]
    return value


def answer(model, body, names):
    """The scripted assistant message for one request: ``(text, calls)``."""
    if not body.get("tools"):
        return "[]", []  # background work, such as looking for things to remember: nothing found
    steps = solutions.steps(model)
    done = sum(1 for m in body.get("messages", []) if m.get("role") == "assistant")
    if done >= len(steps):
        return "The script has no step %d." % (done + 1), []
    step = fill(steps[done], names)
    return step.get("say", ""), step.get("calls", [])


class _Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length", "0") or 0)).decode("utf-8"))
        owner = self.server.owner
        sent = prompt_text(body)
        with owner.lock:
            cached = max((shared_prefix(sent, earlier) for earlier in owner.earlier), default=0)
            owner.earlier.append(sent)
            owner.requests.append(body)
        text, calls = answer(body.get("model", ""), body, owner.names)
        wrote = len(text) + sum(len(json.dumps(c)) for c in calls)
        usage = {"prompt_tokens": len(sent) // CHARS_PER_TOKEN, "completion_tokens": max(1, wrote // CHARS_PER_TOKEN),
                 "prompt_tokens_details": {"cached_tokens": cached // CHARS_PER_TOKEN}}
        delta = {"role": "assistant"}
        if text:
            delta["content"] = text
        if calls:
            delta["tool_calls"] = [{"index": i, "id": "call_%d_%d" % (len(owner.requests), i), "type": "function",
                                    "function": {"name": c["name"], "arguments": json.dumps(c["args"])}} for i, c in enumerate(calls)]
        events = [{"choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
                  {"choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls" if calls else "stop"}]},
                  {"choices": [], "usage": usage}]
        data = "".join("data: %s\n\n" % json.dumps(e) for e in events) + "data: [DONE]\n\n"
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("content-length", str(len(data.encode("utf-8"))))
        self.end_headers()
        try:
            self.wfile.write(data.encode("utf-8"))
        except ConnectionError:
            pass  # the run is over and its core was stopped while it asked something in the background


class ScriptedModel:
    """The server. ``names`` fills in placeholders of the scripts; ``requests`` keeps what Heron sent."""

    def __init__(self):
        self.lock = threading.Lock()
        self.names = {}
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self.server.daemon_threads = True
        self.server.owner = self
        self.base_url = "http://127.0.0.1:%d/v1" % self.server.server_address[1]
        self.start_run({})
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def start_run(self, names):
        with self.lock:
            self.names, self.earlier, self.requests = dict(names), [], []

    def stop(self):
        self.server.shutdown()
        self.server.server_close()
