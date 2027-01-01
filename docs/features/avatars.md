# Avatars

Heron and each of your agents is a small 3D character. It is the same one
everywhere: in the sidebar, on the Agents page, in team chats and in
[the office](office.md).

## What Heron's avatar shows

It moves with what Heron is doing: it thinks, talks while a reply arrives, waves
when it waits for your answer, and slumps when a run fails. The ring around it
and the words beside it say the same, so you never have to read the movement.

In the Mac app you can choose another style (Ripple, Heron, Monogram or your own
image) in **Settings › Appearance**. In the browser, the ripple is shown where 3D
cannot be drawn.

## Changing a look

Click Heron in the sidebar (browser), open **Settings › Appearance** (Mac app),
or click any character in the office.

**Describe it.** Write what you want, such as "a red fox with round glasses and a
green cape", and the character changes in front of you. Go on from there ("and a
crown"), then press **Keep it**, or **Undo** to go back. Nothing is saved before
you keep it. Your words go to the model Heron uses for small jobs, with the
character's name and its look now, and nothing else about the agent.

**Or choose.** There are eleven characters, any colour for the character and its
outfit, and hair, hats, glasses, faces, clothes, chest signs, body shapes and
something for the desk. The preview stands the character on a curved paper
backdrop with a soft shadow under its feet, light or dark as your computer or phone is.

A description can use only the shapes in those lists. If a part is unavailable,
the preview tells you which choice to change. If the description fails, try
again or choose the parts yourself.

Gold and violet have a meaning in Heron ("waiting for you" and "outside
content"), so a colour very close to one of them becomes the nearest yellow or
plum.

If another device changes the same character while you save, review the newer look
before saving again. Your edits stay in the preview. If the saved look changes while
**Restore original** is open, review it and choose **Restore original** again.

## Cost

A moving avatar draws only while it is on screen, and rests when Heron does. Small
pictures are drawn once and kept. The larger a
character is shown, the more feathers or fur it has. With **Reduce motion** on, the
avatar takes its pose and stands still.

## For developers

- `GET /api/looks` answers with `looks`: `id`, `name` and `look`, Heron first with
  the id `heron`.
- `POST /api/looks/{id}/describe` with `{"words": "...", "look": {...}}` answers
  with a `look` to try on and a `note`. `look` is the one to start from; without
  it, the saved one. Nothing is saved.
- `POST /api/looks/{id}` with `{"look": {...}}` saves a look, and
  `{"look": null}` goes back to the first one. These routes can change nothing
  else about an agent.
- The choices are in `src/looks.rs`. Tests keep them equal to the ones in
  `assets/office/office.js` and `shared/HeronAvatar`.
- `shared/HeronAvatar` is a Swift package for macOS and iOS with the SceneKit
  character. `AvatarFigure` is the moving view, `AvatarPicture` and `AvatarStill`
  draw a still, and `AvatarCharacter` is a character for a scene of your own.
  `ScenePace` says when a moving scene takes its next step, so steps are equally
  long on every screen. `PlaceScenery.made` builds a place away from the main
  thread. `FrameTimesTests` in the Mac app measures both when asked.
  The portrait, call, and look stages use a warm key, a cool fill, a golden rim,
  and the shared lighting environment so feathers, fur, and eyes keep catchlights.
- All apps use one description of the shapes and the movement,
  `shared/HeronAvatar/Characters/characters.js`. It is plain JavaScript that works
  out numbers and draws nothing: `assets/office/figure.js` draws them with
  three.js, the Swift package with SceneKit. After a change to it, or to
  `pictures.json` beside it, run `scripts/embed-characters.sh`, which copies both
  into `CharacterFiles.swift`. A test in `src/looks.rs` notices when that is
  forgotten.
- `pictures.json` holds the small pictures of feathers, fur, wool and eyes.
  `scripts/build-character-pictures.cjs` draws them from code.

AI use runs on your own provider account. No credits are included.
