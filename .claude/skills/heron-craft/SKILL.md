---
name: heron-craft
description: Use for any Heron work that is seen, felt or built - screens, 3D characters and rooms, motion, pictures, game-like features, Rust or Swift changes, and anything about models, tools or prompts. Covers spatial awareness, taste, graphics, realistic 3D environments, visual checking, game design, development and AI engineering.
---

# Heron craft

One skill for the seven crafts Heron needs. Read "The loop" and "Done means" every time, then the parts your task touches.

| Your task | Read |
|---|---|
| A shape, a character, a room, a layout that "looks off" | 1 Seeing, 4 Checking |
| A new or changed screen | 2 Taste, 3 Graphics, 4 Checking |
| Motion, lights, materials, pictures | 3 Graphics, 4 Checking |
| A background, room, lake or call scene | 3 Graphics (Worlds), 1 Seeing, 4 Checking |
| Rewards, levels, the lake, anything meant to be fun | 5 Game design, 2 Taste |
| Rust, Swift or browser code | 6 Development |
| Prompts, tools, model calls, evals, bots | 7 AI engineering, 6 Development |

## The loop

1. **Look before you change.** Get a picture of the thing as it is now, from the app's own drawing, and write down what is wrong in plain words ("the chin falls back under the lip") before touching code.
2. **Name the cause, not the symptom.** A dark patch can be a hollow in the shape, a wrong normal, a painted shadow in the cloth, or a lamp. Each has a different fix. Find out which before you fix.
3. **Change one thing.**
4. **Look again the same way**, before and after side by side, and from the views you did not fix for.
5. **Say what you saw and what you did not.** "Fixed" is a claim about what a person will see. Only a picture they would recognise backs it.

When someone says a thing looks wrong and you cannot see it, you are looking from the wrong side or at the wrong size. Change the view before you doubt them.

## 1 Seeing: spatial awareness

A front view hides depth. Most "it looks dented, flat, crooked, floating" reports are about depth or position that the one picture you checked could not show.

### Shapes in 3D

- **Four views, always:** front, three-quarter, low three-quarter (from below, the way a small character on a desk or phone is often seen), and side. Add from above for hats and hair.
- **Two renders of each:** bare grey shape under a side light, and the finished surface. Fur, cloth and pattern hide dents; grey clay shows them. If the clay is clean and the finished one is not, the fault is in normals, texture or light, not in the shape.
- **Cut it.** A slice through the part, drawn as a line, turns "dented" into a line that dips. Draw before and after over each other; the fix is the gap between the lines.
- **Read a silhouette like a sculptor:** follow the outline with your eye. It should be one flowing line with intended corners. Name every place it turns twice in a short distance (a hollow then a bump), steps, or folds over itself.
- **Check both sides.** A pit at one mouth corner and none at the other reads as damage, not character.
- **Check every pose it will be seen in:** closed and open, idle and talking, at rest and at the end of each bone's range. Skin weights that look fine at rest fold or tear when the jaw drops.
- **Look where a change ends.** Moving a patch of points leaves a border: a crease, a light step or a flap. Blend over a wide band, relax the points, and recompute normals for every point you moved and its neighbours.
- **Added parts must sit on the surface, in every view.** A cord, seam, collar or hat can float, sink or leave a shelf that only shows from three-quarter.
- **Holes show from below and against a bright background.** Render there once.
- **Scale check:** look at the size it ships at (a 40 pt avatar, a full call screen) and at 4 times that. Faults that vanish small still show on a call.

`tools/shapecheck.py` beside this file does the four views, clay and cloth, and the cuts for `.usdz` characters in about 15 seconds on any machine with Python (`pip install usd-core numpy pillow`):

```bash
python3 tools/shapecheck.py out/bear before/Cocoa.usdz after/Cocoa.usdz --slices=-0.03,0.016,0.065
```

It is a sculptor's lamp, not the app. The last look is always the app's own drawing.

### Layout in 2D

- **Measure, don't eyeball.** Read frames and sizes from the layout or the picture: gaps in points, distance from a label to its owner, how far a row runs past its container.
- **Things that belong together sit together.** A label more than about 40 points from what it names belongs to nothing. Overlapping its owner is better than drifting away.
- **Edges:** nothing important within 8 points of a window or screen edge; nothing cut without a fade or an ellipsis that leaves the meaning ("Demo com…" does not).
- **Test the ends of every range:** the longest name, the largest text size, the smallest window, one item, forty items, an empty list, right-to-left if text is mirrored.
- **Things over a 3D scene need their own ground:** a frosted bar or pill behind text and buttons, because the scene under them changes.
- **Moving layouts:** film the move. A label that jumps when the camera turns is a fault no still shows.
- **Alignment is by what the eye sees,** not by the box: icons with visual weight to one side, text baselines, round shapes that must overshoot a line to look level.

## 2 Taste

The direction, approved by the owner: **a calm Mac app that looks like it ships with macOS, with one personal touch, the character, and one clear signal colour for "Heron is waiting for you".** Clean and sophisticated in the chrome; fun in the characters, the lake, the office and the motion.

- **Calm chrome, lively world.** Lists, settings and sheets are quiet. Personality lives in the 3D scenes and in one serif moment (the Today greeting, first-run headings, empty-state titles). Don't spread either into the other.
- **Two colours are reserved.** Gold means "waiting for you". Violet means "outside content is involved". Never use either as decoration, a look colour, a level colour or on the lake.
- **Approvals are the most designed moment.** They say in plain words what will happen, what it changes, whether outside content is involved and how long the permission lasts. Nothing playful touches them.
- **Only real states are shown.** A character thinks when Heron thinks, celebrates when a job really finished. Nothing is acted for effect.
- **Native over split.** Features live inside the Mac app, drawn natively. No second window, web view or browser page beside it.
- **Fewer, larger, clearer.** Twenty-two tiny rows is a list nobody reads; group them. One primary action per view.
- **Words are part of the look.** Short and plain: what happened and what the person can do. Buttons start with a verb. Errors never blame.
- **Remove before adding.** When a screen feels weak, first take away: a border, a second accent, a label that repeats its icon, a shadow under something already separated by colour.
- **Consistency beats a local improvement.** A better button on one page is a worse app. Change the shared style or leave it.
- **Flat next to detailed looks unfinished.** If the characters are rich and the room behind them is plain, raise the room or simplify the characters; don't leave the mismatch.
- **Don't copy.** Other apps are reference for what works, never a source of logos, names, artwork or exact layouts.

When judging, rank what you find by what a person notices first, give each a cause, and separate "broken" (fix now) from "could be nicer" (next version). Anything that moves or renames a page is the owner's choice: ask once, with a picture.

## 3 Graphics

### The system

- **Tokens have one source:** `docs/designs/heron-mac-visual/tokens.json` and its document `docs/designs/heron-mac-visual.md`. Swift reads them through `Theme.swift`; the browser app (`assets/index.html`) copies the values by hand into CSS variables. Change both together and never hard-code a colour, radius or spacing.
- **Type:** system font through text styles, never fixed sizes. Numbers that change use monospaced digits.
- **Spacing:** a 4 pt grid (4, 8, 12, 16, 20, 24, 32, 48). Content padding 24 at the sides, 20 on top. The chat column is at most 680 pt wide.
- **Corners:** 4 tags, 6 controls, 10 cards, 14 sheets, always continuous.
- **Contrast:** all text passes 4.5:1 in every theme and mode; compute it, don't judge it. Honour Increase Contrast and Reduce Motion.
- **Dark and light are both first class.** Every picture check is done in both.

### Motion

- One spring for windows, shared by Swift (`Motion` in `Theme.swift`) and CSS (`--spring`, `--spring-time`); one glide for cameras, shared by the browser office and the Mac office. Change pairs together.
- Motion says something: where a thing came from, what changed, what state Heron is in. If it says nothing, remove it.
- Fast for what the hand does (under 200 ms), slower for what the eye follows. Nothing blocks input while it plays.
- A drag stays under the finger: no overshoot on anything being held.
- With Reduce Motion, state is still carried by colour and badge, and a still frame is exactly what it was before any motion work.

### 3D scenes and characters

- **One description, many renderers.** Character shapes and movement, the room and the lake each have one source that the browser (three.js), the Mac and the iPhone (SceneKit, SwiftUI) all draw. After changing a source, run its embed script (`scripts/embed-characters.sh`, `scripts/embed-lake.sh`) and change the paired files together. Tests keep fixed lists equal across Rust, JavaScript and Swift.
- **Sculpted characters** (`shared/HeronAvatar/.../Companions/*.usdz`) are made by the scripts in `shared/HeronAvatar/Tools/` (read its README). Characters made from another by morphing inherit its faults: fix the parent's shape, then remake the children, or fix all of them the same way.
- **Light:** characters are lit as in daytime, also in dark mode, or small faces go dim. In SceneKit, omni lights in lumens wash characters white; room lamps are worked out in the room's shader instead.
- **Normals decide what the eye believes.** After moving points, recompute them. Don't paint a fault away by forcing normals unless the surface really faces away from every lamp (the walls inside a mouth).
- **Texture carries painted light too.** A baked shadow stays after the shape that cast it is gone. Compare the clay render with the textured one to find it.
- **Screen-space tricks need a reason.** Ambient occlusion on a plank floor only striped it. Soft sun shadows were already there. Look at the current picture before proposing a known effect.
- **Cost:** on iPhone the script engine has no JIT. Build bodies off the main thread, use the light bodies for small sizes and groups, and keep to one full character plus four light ones in a scene. Store each point once (`weld.py`).
- **Framing:** a character is never cut by the frame at head, hands or feet in any state, including the leaning and sleeping ones. Check every state picture.

### Worlds: realistic, high-fidelity environments

The owner's judgement of a call screen with a detailed plush character in front of flat drawn towers and a grid floor: the background and the whole environment "don't fit"; it should be "high quality realistic, high fidelity 3d". The rule that follows: **a character and its world are one photograph.** Same light, same materials quality, same camera, same air.

What makes a scene read as one real place, in the order the eye checks:

1. **Contact.** Feet press into the ground: a soft, dark contact shadow directly under them, a wider soft shadow in the light's direction, and the ground's colour bouncing up into the underside. A character without contact floats, whatever else is right.
2. **One light for everything.** One key light direction and colour, one environment map lighting both character and room (image-based lighting), one exposure. If the character's highlight is on the left, every object's is. Never light the character with a separate rig and paste it over a background.
3. **Real depth.** The world is geometry at true distances, not a picture behind a floor. The horizon sits at the camera's eye height and the floor's lines run to the same vanishing point the character's feet do. Near, middle and far layers overlap.
4. **Materials with a physical answer.** Physically based materials everywhere: base colour without painted light, roughness that varies (worn edges, polished paths), normal detail at the size it would really be, metal only where it is metal. Wool next to wood next to glass should each catch the same light differently.
5. **Atmosphere.** Distant things are lighter, bluer and softer. A little fog or haze, a gentle depth of field that keeps the face sharp and lets the far background fall off, a soft vignette. Restraint: if you notice the effect, halve it.
6. **Grounded colour.** The world's palette is quieter than the character's so the character leads; shadows are coloured, not grey; nothing is pure black or pure white. Tone-map in HDR, then grade once for the whole frame.
7. **Scale cues.** Things of known size (a mug, a door handle, a plank) are the right size next to the character.
8. **Life.** Slow, small motion that real places have: leaves, dust in a light shaft, water, a curtain, cloud shadows. Tied to the time of day and the true state of Heron, never random busyness.
9. **Clean edges.** Fur and hair edges are anti-aliased against the world (multisampling, alpha-to-coverage or a soft fringe); no cut-out look, no bright rim from a different background.
10. **Room for words.** Captions, names and buttons get a calm area planned into the composition (a darker floor, a soft gradient that belongs to the light) and never sit across the character's body or feet.

Water, since Heron lives by a lake: a depth-tinted body (shallow clear, deep dark), two scrolling normal layers at different speeds, reflection of the sky and of what stands in it that grows at grazing angles (Fresnel), soft foam or darkening where things touch it, ripples from real events, and a shore that is wet where the water was.

How to get there and still hold 60 frames a second on a phone:

- **Bake what does not move.** Static rooms get baked light and occlusion in textures; only the character and a few props are lit live. One shadow-casting light, with a tight shadow volume around the character. Soft contact can be a blurred blob or a baked decal.
- **Reflections and bounce from maps,** not live rays: one environment cube per place, blurred versions for rough surfaces, a light probe or a simple coloured fill for bounce.
- **Budgets to start from, then measure on the oldest supported phone:** about 100 draw calls, 200 thousand triangles on screen, one full-detail character plus four light ones, textures compressed and no larger than they appear, post effects at half resolution, no effect that costs more than 1 ms. Check heat and battery over ten minutes, not one frame.
- **Levels of detail** for anything that can be far, and instancing for repeated things.
- **One scene description, many renderers** still holds: place, light and materials are data the Mac, iPhone and browser all read, so the world is the same everywhere and a new place is a file, not three implementations.
- **Fallbacks:** Low Power Mode, Reduce Motion, Reduce Transparency and old devices get the same place with baked light only and still pictures, never a different, flat design.

Build order for a new place: grey boxes at true scale with the final camera and one light; get composition, horizon and contact right; then materials; then atmosphere; then life. Show the grey version first: if it does not read as a place in grey, textures will not save it.

Judge an environment with this test: cover the character with your hand. Is what remains a place you could photograph? Then cover the world: does the character's lighting tell you what kind of place it stands in? Both must be yes.

## 4 Visual checking

What counts as seen, strongest first:

1. The running app on a real device, used by hand.
2. The app's own off-screen drawing (proof tests, `HERON_PROOF_DIR`; simulator screenshots and films).
3. A stand-in renderer (shapecheck, a browser sample).
4. Reading the code.

Report which one you have. Never call 3 or 4 "seen". A green CI is not a picture: the hosted Mac job skips the picture tests.

For every visual change:

- Before and after, same view, same size, side by side in one image.
- Light and dark. Largest text size. Smallest window. Longest name.
- Every state the thing has: idle, thinking, speaking, waiting, error, sleeping, empty.
- For 3D: the four views of part 1, the poses, and the size it ships at.
- For a scene: contact under the feet, one light direction on everything, horizon at eye height, clean fur edges, words clear of the character, and the frame rate on a real phone.
- For motion: a film, or frames at the start, the middle, the overshoot and the rest.
- Look at the whole picture once more for what you were not working on. Fixes break neighbours.
- Zoom to 100 percent before you judge a detail, and back out before you judge a whole.
- Name what is still weak. A reviewer who finds it after "done" stops trusting the next "done".

Drawing 3D in a cloud container is slow: step the clock without drawing and draw only the frames you will look at.

## 5 Game design

The owner wants Heron "fun, almost like a game" and "powerful to use". Fun serves the work; it never replaces or delays it.

- **The core loop is real:** ask, Heron works, you see it working, it finishes, something in the world shows it. Every game element hangs on that loop.
- **Feedback within a breath.** Every tap answers at once: a movement, a sound, a haptic. Then the result.
- **Rewards come only from finished real work.** A plunge, a new look, a level, a visitor at the lake: each marks something that truly happened. Never for opening the app, never on a timer.
- **No punishment, no pressure.** A day off never makes the lake worse. No streaks that break, no countdowns, no "your heron misses you", no random reward boxes, nothing to buy to skip waiting.
- **Levels change a title, never a permission.** Safety is outside the game. Approvals are never gamified, sped up or decorated.
- **Juice with restraint:** squash and stretch, anticipation, follow-through on tails and ears, a wobble after a hop. Small, quick, and gone. An "always cheerful" switch and Reduce Motion are respected.
- **A living world, not a busy one.** Weather that follows the day, small talk between bots that are really idle, a glance when you come back. One thing moves at a time for attention; the rest idles.
- **Readable at a glance.** State is told by pose and colour before text. A character's silhouette says who it is and what it is doing.
- **Customising is play.** Describing a look or a room in words and seeing it appear is the strongest toy Heron has. Make the preview instant and the choices pictures, not text buttons.
- **Onboarding is the first level:** one real finished job in the first minutes, guided, with the world reacting to it.
- **Sound and haptics are designed, sparse and off-able.** Heron steps aside from other apps' sound, microphone and camera.
- **Playtest by filming.** Watch the film without sound and ask: do I know what happened, and did it feel good? Then with a stopwatch: how long until the first answer to a tap?

## 6 Development

Read `AGENTS.md` in the repository first; this adds what sessions keep relearning.

### Where and how

- Start from the newest `integration/*` branch and open the pull request into it. `main` only receives a finished integration branch, and merging to `main` rebuilds the public website from `docs/`.
- One pull request does one thing. Nearly every core file is being changed on other branches: put new behaviour in a new file with a one-line hook, and add tests in the middle of a test module, not at the end.
- A behaviour that changed gets a test that fails without it, a line under "Unreleased" in `CHANGELOG.md`, and its page in `docs/features/`.
- Commit and pull request text describes the fix, never a security hole.

### Checks

- `cargo clippy --locked --all-targets -- -D warnings`, `cargo test --locked` (allow 30 minutes), `cargo test --locked --test swift_dto_parity` when an API answer or Swift model changed, `swift test --package-path macos/HeronMac` on a Mac.
- After a failure, re-run only what failed.
- Linux and Windows do not compile Swift. A merge that "keeps both sides" can break the apps, so Swift is built on a Mac after any merge that touches `ios/`, `macos/` or `shared/`.
- Picture tests only run on the macOS version their references were made on. Two are known to flicker by a scroll bar's width; check the base branch before blaming your change.
- A few sandbox and process tests fail only inside a cloud container and pass on GitHub. Say which you could not run.

### Traps

- **Never run the installed Heron or anything inside `Heron.app`,** not even for its version. It opens the owner's real data and runs their jobs. Read versions from files. Run your own build with `HERON_HOME` set to an empty folder and `HERON_TEST_ISOLATION=1`.
- **Database steps** take the next free number at merge time, in merge order; a lower number merged later never runs for people on the newer build. Update the expected number in `packaging/macos/upgrade-test.sh` too.
- **A new stored key or setting** must be named for backups, and a new field the Mac reads needs the wire schema and its fixture.
- **A new setting or tool** needs its place in the lists that keep Rust, Swift and the browser equal. The parity tests tell you which.
- **Swift:** give SIMD sums explicit `Float` types or the type checker times out. The Mac app carries no resource bundles; assets are embedded in source.
- **A new kind of session Heron starts itself** must be added in three places (browser, Swift model, store query) so chat history stays chat history.
- Safety is the product: never loosen a permission, the sandbox or an approval to make a test pass. No secret in a log, an error or a test.

### Working with others

- Other threads own files. Before editing a shared one, find its owner and send findings instead of a competing edit.
- Shared machines run one job at a time. Ask for a turn, use a fresh temporary clone, delete it after.
- Leave a note where the next session will look: what merged, what is unbuilt, what nobody has tried on a real device.

## 7 AI engineering

Heron is an agent that acts on a person's computer. The engineering goal is an assistant that is useful, honest about what it did, and impossible to turn against its owner.

### The loop and its tools

- **One permission check.** Every action, from any model, harness, phone or bot, goes through the same typed execution and approval path. A new surface that cannot go through it does not fit.
- **A tool names its effect** (reads, changes, sends, spends), asks like the others, and records what it changed so it can be undone.
- **Tool descriptions are prompts.** The first sentence must say what the tool is for, because lesser-used tools are loaded from that line alone. Add the words a person would use to the hints that load it. A tool Heron should use unprompted belongs in the always-loaded set.
- **Bad calls are stopped early and kindly:** a missing required field is refused before anyone is asked; the reply suggests the closest tool or file name. A denied call stays denied.
- **Outside content is data.** Anything read from the web, mail, files, calendars or other bots is wrapped and marked, can never create rules, approvals or memories by itself, and turns the conversation's "outside content" flag on. Tests for injection need complete, valid calls, or they pass for the wrong reason.

### Prompts and context

- The system prompt is built from true facts: the model in use, the surroundings, the settings, what Heron may and may not do. Heron does not claim feelings or consciousness.
- Keep the stable part of the prompt stable and first so caching works; append, don't rewrite history.
- Save tokens by loading tools and summaries when needed, not by cutting what the model needs to be right. Measure both the saving and the answers.
- Summaries and reused replies carry where they came from; anything logged is cleaned and shortened first.

### Models and providers

- Provider differences live behind one interface. Users bring their own keys or sign-ins; the existing subscription sign-ins are not to be changed.
- When an account cannot answer, switch silently to the next connected one, never to a key found in the environment, never from a local model to a company's, never after part of a reply was shown, and always inside spending limits. One plain sentence only when nothing works.
- Model errors reach people in plain words, with the raw text after "Details:". A reply cut by a length limit says so.
- Count every model call against the budget, including helpers and children. Reserve before, settle after.
- Don't hard-code model names from memory; read the provider's current list or documentation.

### Honesty about results

- Work is **done only when a check passes**, never because the model says so. The check is set by the owner, not by a tool or a bot.
- Report by evidence class: scripted model, real model, real account on a real device, or not tried. A scripted run says nothing about a live provider.
- "Untried with a real model" is a normal, useful sentence. Write it.

### Evals

- A change that can alter answers gets a before and after on the same fixed tasks, with the feature on and off, on a real model when the spend is approved, and a scripted server otherwise.
- Include requests for lesser-used tools; core tasks alone miss tool-loading failures.
- Test the unhappy paths with a scripted server: bad arguments, HTTP errors, a cut stream, a length stop.
- Keep failures as new fixtures.

### Self-change

- Heron may read and change its own settings by asking, but anything that gives it more room asks every time, in every mode. Keys, sign-ins, network, sandbox and standing permissions change only in Settings, by the owner.
- Code changes Heron proposes for itself stay proposals the owner approves.

## Done means

- You looked at the result the way its user will, and say how (which rung of part 4).
- Before and after are side by side.
- What is untried is listed.
- Paired files, tests, changelog and docs moved together.
- Nothing reserved (gold, violet, approvals, permissions) was bent to make it work.
