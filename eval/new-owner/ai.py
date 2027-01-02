#!/usr/bin/env python3
"""A stand-in for OpenAI's server, so that a try-out needs no account and no money.

    python3 ai.py PORT LOG [CERT KEY]

It answers the key check (/v1/models) and /v1/chat/completions. What it does follows from the owner's newest words:

- "run `COMMAND`"      it asks Heron to run COMMAND in a shell, then repeats what came back
- "Save it ... as X"   it asks Heron to write the file X (the first-run guide's jobs say this)
- anything else        it says "ECHO: " and the words, so a reply on the screen can be told from the question

Every request is one JSON line in LOG: the system prompt, the newest words and the tool results. It is an offline
stand-in: nothing here says how a real model would do.
"""
import json
import re
import ssl
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def text(message):
    content = message.get("content")
    if isinstance(content, str):
        return content
    return "\n".join(part.get("text", "") for part in content or [] if isinstance(part, dict))


def tool(names, *wanted):
    return next((name for name in wanted if name in names), None)


def answer(request):
    """(reply, tool name, tool arguments) for one request."""
    messages = request.get("messages", [])
    names = [t["function"]["name"] for t in request.get("tools", [])]
    newest = max((i for i, m in enumerate(messages) if m["role"] == "user"), default=0)
    words = text(messages[newest]) if messages else ""
    results = [text(m) for m in messages[newest:] if m["role"] == "tool"]
    command, file = re.search(r"run `([^`]+)`", words), re.search(r"Save it with your file tool as (\S+)", words)
    if results:
        return "RESULT: " + results[-1][:600], None, None
    if command and (shell := tool(names, "shell", "run_command", "bash")):
        return "", shell, {"command": command[1]}
    if file and (write := tool(names, "write_file", "file_write", "create_file")):
        return "", write, {"path": file[1], "content": "# My week\n\n- Monday: dentist at 10\n- Friday: dinner with Ana\n"}
    return "ECHO: " + words.strip().splitlines()[0][:200] if words.strip() else "ECHO", None, None


class Model(BaseHTTPRequestHandler):
    log = None

    def log_message(self, *args):
        pass

    def send(self, body, kind="application/json"):
        self.send_response(200)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.send(json.dumps({"object": "list", "data": [{"id": "gpt-6.2-sol", "object": "model"}, {"id": "gpt-6-sol", "object": "model"}]}).encode())

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["content-length"])))
        reply, name, arguments = answer(request)
        messages = request.get("messages", [])
        users = [text(m) for m in messages if m["role"] == "user"]
        self.log.write(json.dumps({"at": time.time(), "path": self.path, "system": next((text(m) for m in messages if m["role"] == "system"), ""),
                                   "words": users[-1] if users else "", "results": [text(m) for m in messages if m["role"] == "tool"],
                                   "tools": [t["function"]["name"] for t in request.get("tools", [])], "did": name or reply}) + "\n")
        message = {"role": "assistant", "content": reply}
        if name:
            message["tool_calls"] = [{"index": 0, "id": f"call_{time.time_ns()}", "type": "function", "function": {"name": name, "arguments": json.dumps(arguments)}}]
        reason = "tool_calls" if name else "stop"
        usage = {"prompt_tokens": 100, "completion_tokens": 20, "total_tokens": 120}
        if not request.get("stream"):
            return self.send(json.dumps({"id": "x", "object": "chat.completion", "model": "gpt-6.2-sol", "choices": [{"index": 0, "message": message, "finish_reason": reason}], "usage": usage}).encode())
        parts = [{"id": "x", "object": "chat.completion.chunk", "model": "gpt-6.2-sol", "choices": [{"index": 0, "delta": delta, "finish_reason": end}], "usage": used}
                 for delta, end, used in ((message, None, None), ({}, reason, usage))]
        self.send("".join(f"data: {json.dumps(p)}\n\n" for p in parts).encode() + b"data: [DONE]\n\n", "text/event-stream")


def main(port, log, cert=None, key=None):
    Model.log = open(log, "a", buffering=1)
    server = ThreadingHTTPServer(("127.0.0.1", int(port)), Model)
    if cert:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        # The handshake happens in the request's own thread, or one slow caller would hold up all others.
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    server.serve_forever()


if __name__ == "__main__":
    main(*sys.argv[1:])
