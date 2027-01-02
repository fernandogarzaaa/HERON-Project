# The office

The office is a small 3D room where your agents are characters. The loft lights follow the local hour and the day's weather; see [Living 3D world](living-world.md). Each one shows
what that agent is really doing, and you can change how each one looks.

Open **Office** in the sidebar, in the Mac app or the browser. The Mac app draws
the room itself and needs no browser. There the sun (the moon at night) comes in
through the windows, and the view outside them is a picture of one of the app's
3D places.
On the Mac the furniture is modelled with wood grain, woven fabric, metal and
leaves; the browser draws it in plainer shapes, in the same places and colours.

## What you see

| The character is | Because the agent is |
| --- | --- |
| at a desk, with the tool named above it | using a tool, such as writing a file |
| at the team table | in a team chat |
| marked "Speaking" or "Listening to you" | talking out loud with you |
| on the gold mat, waving | waiting for your answer |
| celebrating with confetti | just finished a job: work with a tool, not only an answer |
| slumped, with "Stopped by a problem" | in a run that failed |
| in the lounge or by the pond | free |
| facing another one, with a speech bubble | free, and making small talk |

The whiteboard lists the tasks of the team that is working. Nothing in the room
is made up: with no work running, everyone is free.

Click a character to read what it is doing, open its chat, start a new one, or
answer its request. The request is the same card as in the chat, with everything
it would do shown before the buttons.

## Make it your own

Choose **Change the room** on the Office page.

- **Say what you want**, such as "blue walls and a red sofa", and Heron's model
  changes the room. This uses your AI model, like a chat message does.
- **Style** changes the whole room at once: its walls, colours, window and
  furniture. Furniture you arranged yourself stays, unless you choose
  **Use its furniture too**. You can also choose what is outside the window and
  make the room bigger.
- **Colours** paints the walls, floor, wood, fabric, and lamps and pots.
- **Furniture** adds pieces. Drag a piece to move it, or click it and use the
  buttons or the arrow keys. R turns it and Delete takes it out.

Every change can be undone while the panel is open, and is saved by itself. The
same office shows in the browser and in the Mac app.

Desks, the team table and the gold mat can move but not leave, because agents
use them. A piece is not put where it would block the way. Gold and violet keep
their meaning (waiting for you, and content from outside), so the room uses a
yellow or a plum in their place.

## Travel and treats

A Mobile Office room is this office in another style. Everyone keeps their desk, and furniture you arranged yourself
stays. The iPhone shows the same office: both apps draw it with `shared/HeronVisit/Sources/HeronVisit/Office/`. If you change the
room after a trip, the trip's style becomes the office's own. On an outdoor floor up to four other agents stand around the main one.

The Mac and a paired iPhone share a room, a finish and a feeding count. Giving a treat
on either device updates both. Heron eats a new treat once, in three bites, in the room or in the
team's office, where it turns to you and the view comes closer for a moment. Opening
the office again only shows the saved count. Changing an outfit gives a brief sparkle on either device.
With Reduce Motion, a treat is shown beside
Heron's mouth and gets smaller with each bite, without moving. On the Mac, an outdoor floor stands Heron in a real 3D place (a city roof, dunes, snowy
mountains, a lake or a garden), at the hour it is. The paper plane and steam also stay still.
The Mac and iPhone share one window frame, without the planner’s overlapping panels.

A trip keeps the finish. A finish change keeps the room. If the Mac refuses a change,
the controls show the problem and keep the last confirmed value. Check the feeding
count before trying again if you lost the connection during a feed.

## Looks

A new agent gets a look of its own. Click it to change that; Heron too. See
[Avatars](avatars.md). Models from a team that are not saved agents get a look
too, but it cannot be changed.

The room shows up to twelve characters. With more agents, the ones that wait for
you are always among them, then the ones at work.

## Levels

Heron counts the jobs each agent finishes, by kind: email, writing, code,
research and so on. A job counts when it made or changed something, such as a
file, a calendar entry or a sent message. An answer alone doesn't. The kind an agent does most is what it is known for. Its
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
- `shared/HeronAvatar/Characters/room.js` is the one description of the room:
  styles, furniture, what fits where, the spots agents use and where they can
  walk. The browser runs it, and the Mac app runs it through JavaScriptCore
  (`OfficePlanner`). After changing it, run `scripts/embed-characters.sh`.
- `GET /api/office/room` answers `{"plan": …}`. `POST /api/office/room` takes
  `{"plan": …}`, or `{"style": "seaside"}` to change only the style. A plan holds
  only what differs from its style, so `{"style": "seaside"}` is a whole room.
- `POST /api/office/room/describe` takes `{"words": …, "plan": …}` and answers
  `{"change": …, "note": …}`. It saves nothing. The model can only choose from
  fixed lists, in `src/office_room.rs`, which match `room.js`.
- The panels are `assets/office/decorate.js` and, on the Mac,
  `Views/OfficeDecorator.swift`. Change both together.
- How looks are stored, described and changed is in [Avatars](avatars.md).
- The scene is `assets/office/office.js`, with the characters from
  `assets/office/figure.js` ([Avatars](avatars.md) says how they are made). All
  shapes are made by code; there are no model files. It uses [three.js](https://threejs.org) (MIT), in
  `assets/office/three.min.js`, which `scripts/build-office-three.sh` rebuilds.
  All of it is part of the program, so the office works offline.
- The browser paints its surface textures and the three layers of the view from
  the windows as the office opens, and shades corners, the foot of walls and the
  floor under furniture; no pictures are downloaded for them.
- The Mac app draws the same room with SceneKit, in
  `macos/HeronMac/Sources/HeronUI/Office/`, with the characters from
  `shared/HeronAvatar`. Its poses and states are those of the web scene, so change
  both together.
- Set `HERON_PROOF_DIR` to a folder and run `swift test --filter OfficeTests` to
  get pictures of the Mac office.

AI use runs on your own provider account. No credits are included.
