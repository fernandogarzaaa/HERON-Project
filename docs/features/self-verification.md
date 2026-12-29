# Self-verification after a turn

When a conversation has a done check, Heron still runs that command before it calls the work finished ([harnesses](harnesses.md)). After the turn it also runs a few cheap checks of its own:

- the reply is not empty;
- work that should have been checked actually ran the check on this turn, for the command that is set now;
- a check that failed is not described as done;
- a check that passed earlier and fails now is a regression.

If a check is missing or the reply still reads as finished, Heron adds **Not verified** and does not treat the turn as complete. The failure is stored as a structured signal for the evolution loop (`src/evolution/`). A tainted conversation is remembered and is not drafted from.

You see a missing verification with the answer as it arrives. It stays with the same
answer when you reopen the conversation on either device or ask for a second opinion.
The warning leaves out the local command.

These checks call no model. The code is in `src/verify.rs`.

AI use runs on your own provider account. No credits are included.
