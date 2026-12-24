# The office

The office is a small 3D room where your agents are characters. Each one shows
what that agent is really doing, and you can change how each one looks.

Open **Office** in the sidebar, in the Mac app or the browser. The Mac app draws
the room itself and needs no browser.

## What you see

| The character is | Because the agent is |
| --- | --- |
| at a desk, with the tool named above it | using a tool, such as writing a file |
| at the team table | in a team chat |
| marked "Speaking" or "Listening to you" | talking out loud with you |
| on the gold mat, waving | waiting for your answer |
| celebrating with confetti | just finished |
| slumped, with "Stopped by a problem" | in a run that failed |
| in the lounge or by the pond | free |

The whiteboard lists the tasks of the team that is working. Nothing in the room
is made up: with no work running, everyone is free.

Click a character to read what it is doing, open its chat, start a new one, or
answer its request. The request is the same card as in the chat, with everything
it would do shown before the buttons.

## Looks

A new agent gets a look of its own. Pick another character (heron, robot, cat or
person), colours, a hat, glasses and something for the desk, or press
**Surprise me**. The look is saved with the agent. Models from a team that are
not saved agents get a look too, but it cannot be changed.

The room shows up to twelve characters.

## Cost

The office draws only while it is on screen. It stops when the window is hidden
and is removed when you leave the page. With **Reduce motion** on, characters
stand still and the picture changes only when something happens.

## For developers

- `GET /api/office` answers with `agents` (id, name, look, state, session, tool)
  and the team's `board`. States come from running runs, open and parked
  approvals and the latest events. Code: `src/server/office.rs`.
- `look` is a field of the agent record. Set it with `POST /api/agents/{id}` and
  `{"look": {...}}`; `{"look": null}` goes back to the first one. The allowed
  values are in `src/looks.rs`, and a test keeps them equal to the editor's.
- The scene is `assets/office/office.js`. All shapes are drawn by code; there are
  no model or picture files. It uses [three.js](https://threejs.org) (MIT), in
  `assets/office/three.min.js`, which `scripts/build-office-three.sh` rebuilds.
  Both are part of the program, so the office works offline.
- The Mac app draws the same room with SceneKit, in
  `macos/HeronMac/Sources/HeronUI/Office/`. It has the same measurements, poses
  and states as the web scene, so change both together.
- Set `HERON_PROOF_DIR` to a folder and run `swift test --filter OfficeTests` to
  get pictures of the Mac office.
