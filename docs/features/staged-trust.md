# Staged trust

Heron can learn which kinds of permission requests you keep allowing, and keep a note of
what it would have done if a sealed class were in force. This version only watches. Every
request is still decided the way it was before.

## How a class is proposed

A class is one tool and one shape of arguments. It is proposed only when you have allowed
that kind of request at least three times, and never refused it. A single refusal means
that class is never proposed.

Some kinds of action are never proposed: sending something out, deleting, paying, and
anything that cannot be undone.

Outside content in a conversation does not create or widen a class.

## Sealing

Nothing is sealed on its own. You seal a proposed class yourself:

```bash
heron staged-trust classes
heron staged-trust seal CLASS
```

A sealed class still does not change what Heron asks. It only changes the note Heron keeps.

A sealed class expires after five unattended uses without a passing check, and after twenty
uses in total. A passing check resets the first count, not the second. The watch note does
not count as one of those uses.

## The report

```bash
heron staged-trust report
heron staged-trust report --days 14
```

The report shows how often the note agreed with your answer, and lists every case where
the note would have allowed something you refused. That list should stay empty.

The same report is at `GET /api/staged-trust/report` on this computer.
