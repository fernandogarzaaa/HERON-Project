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
| facing another one, with a speech bubble | free, and making small talk |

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

## Levels

Heron counts the jobs each agent finishes, by kind: email, writing, code,
research and so on. The kind an agent does most is what it is known for. Its
title, such as "Postmaster", stands over its name while it is free, and its
level is on its card. Level 2 takes three finished jobs, level 3 six, level 4
ten.

Levels are for fun. They change a title and nothing else: an agent of any level
asks for the same permissions.

## Small talk

Now and then two free agents walk over to each other and say one line each.
Every agent has a way of talking: cheerful, dry, calm, curious or careful.
Change it on the agent's card. The lines are written in advance, so small talk
never asks a model and costs nothing. Numbers in them are real counts.

An agent that gets work, or that you click, leaves the talk at once. To turn
small talk off, open the lake's line on the home page. With **Reduce motion**
on there is none.

## Cost

The office draws only while it is on screen. It stops when the window is hidden
and is removed when you leave the page. With **Reduce motion** on, characters
stand still and the picture changes only when something happens.

## For developers

- `GET /api/office` answers with `agents` (id, name, look, state, session, tool)
  and the team's `board`. States come from running runs, open and parked
  approvals and the latest events. Code: `src/server/office.rs`.
- Levels are in `src/levels.rs`, and the lines and ways of talking in
  `src/small_talk.rs`. `rank` and `manner` of an agent and the `talk` going on
  come with `GET /api/office`; `POST /api/office/manner/{id}` changes a manner.
  The room says where two agents can stand together (`chats`), and the scene
  decides when they walk and speak.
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
