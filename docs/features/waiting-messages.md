# Messages sent while Heron is working

You can add something while Heron is still replying, instead of stopping it first.

Type in the message box as usual, in the Mac app or the browser. Return adds it to the reply: Heron reads it at its next
step. "After this reply" (Command-Return on the Mac) has Heron answer it once the reply is done. What waits shows
above the box, where you can change when it is read, edit it or remove it. In the browser, Escape
or Stop still stops the reply. The phone app does not offer this yet.

## API

`POST /api/chat` takes `while_busy`:

| `while_busy` | What happens when Heron is still working in that conversation |
|---|---|
| `"now"` | Heron reads the message at its next step, after the tool call in progress. Use it to correct the course. |
| `"next"` | Heron finishes its reply, then answers the message as a new one. |
| left out | `409 session_busy`, as before. |

A kept message is answered with `202` and `{"session_id", "waiting": {"id", "text", "when", "held", "created_at"}}`.
When Heron is not working in the conversation, the message starts a reply as usual.

| Route | What it does |
|---|---|
| `GET /api/sessions/{id}/waiting` | What is waiting, oldest first. `GET /api/sessions/{id}` has the same list. |
| `POST /api/sessions/{id}/waiting/{message}` with `{"when": "now"}` or `"next"` | Changes when it is read. In an idle conversation it is sent at once. |
| `DELETE /api/sessions/{id}/waiting/{message}` | Takes it back. The answer has its text, to put in the composer. |

Two events go to every client. `waiting` has the whole list after a message is added, changed, held or
taken back. `message_taken` has `id` and `text`, at the point in the reply where Heron read that
message, and it means the message has left the list.

## Good to know

- A `"now"` message that arrives after the last step is answered next. It is never lost.
- Stopping a reply holds everything that was waiting. So does a reply that fails, and a restart of
  Heron. A held message stays in the list and is never sent on its own: you send it or remove it.
- A message changes nothing about permissions. An approval that is on the screen still waits for your
  answer, and the message is read after it.
- A message with a picture, a recording or a document does not wait: it is refused as busy, so send it
  after the reply.
- Up to 20 messages wait in one conversation. They are encrypted on disk like the conversation, and
  are deleted with it.
