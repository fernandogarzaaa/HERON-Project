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

A new agent gets a look of its own. Click it to change that; Heron too. See
[Avatars](avatars.md). Models from a team that are not saved agents get a look
too, but it cannot be changed.

The room shows up to twelve characters.

## Cost

The office draws only while it is on screen. It stops when the window is hidden
and is removed when you leave the page. With **Reduce motion** on, characters
stand still and the picture changes only when something happens.

## For developers

- `GET /api/office` answers with `agents` (id, name, look, state, session, tool)
  and the team's `board`. States come from running runs, open and parked
  approvals and the latest events. Code: `src/server/office.rs`.
- How looks are stored, described and changed is in [Avatars](avatars.md).
- The scene is `assets/office/office.js`, with the characters from
  `assets/office/figure.js` ([Avatars](avatars.md) says how they are made). All
  shapes are made by code; there are no model files. It uses [three.js](https://threejs.org) (MIT), in
  `assets/office/three.min.js`, which `scripts/build-office-three.sh` rebuilds.
  All of it is part of the program, so the office works offline.
- The Mac app draws the same room with SceneKit, in
  `macos/HeronMac/Sources/HeronUI/Office/`, with the characters from
  `shared/HeronAvatar`. It has the same measurements, poses and states as the web
  scene, so change both together.
- Set `HERON_PROOF_DIR` to a folder and run `swift test --filter OfficeTests` to
  get pictures of the Mac office.
