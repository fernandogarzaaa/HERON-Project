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
- **When the owner should choose a look, show options that truly differ.** Name each direction in one phrase before making it, and make the set differ on three or four things at once (layout, density, type, hierarchy, motion), never one design in five colours. Same content and same data in every option, so the comparison is about design. Three strong options beat five with filler. After a pick, hold its language fixed and vary only the smaller things.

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

How objects and characters move (doors, lids, drawers, props, tails): before animating, answer in one line each what these mean for this thing.

- **Weight:** hard parts keep their size and show weight through speed; only soft parts squash, and by little. Light things are quick, heavy things take longer.
- **Wind-up:** a small move the other way first, unless the part rests against something.
- **One idea at a time, facing the viewer,** with the important part in view even where the real thing would hide it.
- **The two end poses first,** then what lies between.
- **Overlap:** parts neither start nor stop together. Start the next move while the last is slowing; lighter parts arrive a little later; loose ones go slightly past and settle. A row opens one after another, a matching pair together.
- **Arcs** for anything hinged, hanging or flying; straight lines only for drawers and lifts.
- **One small supporting action,** a little exaggeration, and it must hold from every side: nothing floats or passes through anything.
- **The curve:** a quick start and a long, soft arrival, `1 - (1 + w*t) * exp(-w*t)`, with `w` near 4.6 for about a second and 3 to 3.6 for doors, drawers and things to show off. Give every move the whole curve. Never squeeze a move into a slice of a shared curve: it reaches its end at full speed and stops dead. The slowing is the longest part, opening and closing. Windows keep the one shared spring above.
- **Loops end exactly where they began,** and neighbours turn opposite ways.
- **Keep only the one to three moves that tell the story,** including the one people know the thing by. If a move looks rushed, give it more time or drop it.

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

Props and furniture modelled on real things: first know exactly which thing (the same name covers many sizes and makes). Collect photos from front, side, back, above and close up, and the real dimensions, from the maker where possible. Build at real size in metres. Then compare render and photo from the same angle and camera distance, outline first, proportions second, then the details that show how it is made (layers, seams, joints). It is done when the outline alone is recognisable and nothing floats, gaps or flickers. Say where each dimension came from and what was guessed. Reference photos are for looking only and never ship.

Judge an environment with this test: cover the character with your hand. Is what remains a place you could photograph? Then cover the world: does the character's lighting tell you what kind of place it stands in? Both must be yes.

### Apple's 3D engines: SceneKit and RealityKit

Heron draws with both: the lake, calls and the Mac office in SceneKit, the visit places in RealityKit.

- **SceneKit gets no new features.** Apple marked it as legacy with iOS 26: it still works and still gets critical fixes, and the compiler gives no warning. RealityKit is where new rendering features arrive (level of detail, baked lightmaps, soft spot shadows, decals, bloom and tone mapping came with the 27 releases). So: do not rewrite a working SceneKit scene before a release, keep new SceneKit code thin, and when a place needs something SceneKit lacks, build that place in RealityKit instead of emulating it.
- **Keep what ports.** Models and scenes as `.usdz`, never `.scn`. Place, light and material values as data. Anything written as a SceneKit shader modifier or around `SCNRenderer` has to be written again in RealityKit, so keep those few, small and listed.
- **Both engines are right-handed with Y up and metres.** A model that arrives a hundred times too big or small was authored in centimetres: fix the asset's units, not the node's scale.
- **SceneKit habits.** Physically based lighting model on every material of a realistic place. Only directional and spot lights cast shadows. At most eight lights reach one node, and point and spot lights need an end distance. More than about fifty separate static pieces: flatten them into one node, or the draw calls eat the frame. Turn on the statistics overlay while developing and read draw calls before guessing.
- **RealityKit habits.** A character or prop is an entity with components, and behaviour lives in systems, not subclasses. Components are values: read, change, write back, or the change is lost. Register custom components and systems before any scene loads; an unregistered system is silently never called. Never keep entity references inside a system between frames; query each frame. Sharing one mesh and material across entities saves memory, not draw calls: for many copies use instancing, and merge neighbours that share a material. Do not replace components every frame.
- **When something is wrong in RealityKit, check in this order.** Not visible: does it have a model, a scale above zero, and was the async load finished before it was added? Solid black: that is a material fault (base colour, textures, the changed model not written back), not a missing light, because a plain view already has image-based light. Tap ignored: show the collision shapes; no shape, no touch. Slow: read the statistics first and find out whether the CPU or the GPU is the limit. Fine in the Simulator and crashing on a phone: suspect a Metal feature or texture format the phone lacks before blaming the model.
- **Heat is part of the budget.** Watch the thermal state and Low Power Mode and step quality down in a planned order (shadow quality, then detail distances, then effects), so a warm phone gets the same place, lighter.

### Frame rate and pacing

- **A budget in milliseconds, not a frame counter.** 60 a second is 16.7 ms a frame, 120 is 8.3 ms. Two scenes can both show 60 while one uses 4 ms and the other 15.
- **An even lower rate beats an uneven higher one.** If a scene cannot hold 8.3 ms, ask for 60 and hold it. Uneven frame times are seen as stutter even when the average is good.
- **120 Hz on iPhone is opt-in** (`CADisableMinimumFrameDurationOnPhone` in the Info.plist, and a frame rate range on the display link). Low Power Mode, the accessibility setting that limits frame rate, and heat all cap it at 60, and the screen's reported maximum does not tell you: measure when frames were really shown.
- **Drive drawing from a display link,** never a timer.
- **Two kinds of hitch.** The app missed its deadline (main thread work: move it off, simplify the view), or the renderer missed its own (too much blur, shadow, overdraw: simplify the effect). Find out which before fixing either.
- **The method, every time:** a repeatable worst case (same place, same camera path, same state); a release build on the oldest supported phone; find out whether CPU or GPU is the limit; fix the one biggest cost, preferring to do less over doing it faster; run the same path again at least three times; keep the change only if the gain is larger than the spread between runs. Report device, build, scene, typical and slow frames (95th percentile) before and after, and what could not be measured.
- **First-use hitches** (a shader or effect compiling when it first appears) disappear on the second run and so hide in testing: load a place's effects before it is shown.
- **A phone that starts smooth and gets worse** is heat or memory: compare minute ten with minute one on the real device. No simulator shows this.

### three.js (the browser office)

Check the version in `assets/office/three.min.js` before following any example: the library changes its lighting and its add-ons between releases.

- Lighting is physically based in current versions, so light strengths from old examples come out far too dark.
- A mesh that stays black: swap in a normal-colour material first. Still missing means camera, scale or loading, not light.
- Shadows need three switches (renderer, light, and each mesh's cast and receive), and the light's shadow box must be fitted to the room: too small cuts shadows off, too large makes them blocky. In a room that does not move, render the shadow once and update it only when something moves.
- Colour textures are tagged sRGB; normal, roughness and metal maps stay linear. Washed-out or over-bright colour is nearly always this.
- With a post-processing chain, tone mapping and the screen colour conversion happen only in the final output pass; without one the picture goes dark and flat.
- Environment light is scaled for the whole scene, not per material. One environment map per place, and a soft blob texture under feet is the cheap contact shadow.
- Newer releases removed the screen-space ambient occlusion passes from the classic pipeline: bake occlusion into a texture instead.
- Adding or removing a light recompiles every lit material. Dim a light to zero instead of removing it.

### From words about a look to a technique

The owner describes a feeling; choosing the technique is your job, and the check is always in motion at real size.

- "Realistic", "high fidelity": find which cue is missing with the ten-point list above, usually contact, one light, or materials. Never answer with more effects.
- "Looks like plastic": roughness that does not vary, no environment reflection, a colour texture in the wrong colour space, or a light that is too small.
- "Flat": no bounce and no depth layers. Add indirect light and near, middle and far before raising exposure.
- "Make it sparkle", "make it glow": decide whether it belongs to a surface, floats in the air, or marks an event, and keep the brightest accents to a few places. Turn the glow off: the thing must still light its surroundings.
- "It shimmers when it moves": aliasing. Look at fine normal maps, texture filtering and thin bright edges during a slow pan.
- "Cinematic": composition, a light with a reason, depth layers, controlled brightness and one clear silhouette, before any lens effect.
- Anything that looks right until the camera turns is a screen-space effect losing what is off screen: use a probe or a baked map.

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

### The logic of the world

People don't see the code, only the picture of the world it puts in their heads. Something that is true in the data and not readable on screen does nothing, and something on screen that breaks the picture makes the whole world feel false. Settle these before drawing anything. Where a rule answers the question, decide alone.

1. **Start from what the thing is in real life.** Write one line: "a person who sees this expects…". A desk belongs to one agent. Food gets eaten. A mug is for a break, a lamp gives light. Depart from that only for a reason you can say out loud.
2. **One pose, one meaning,** in every place, on every device, in widgets too. Before giving a pose a new meaning, search for where it is used already.
3. **The true state decides where someone is.** Working: at their own desk or spot. Waiting for the owner: comes forward and stays noticeable. Free: somewhere restful. Failed: still at the work, visibly stuck. Computer not reachable: asleep or away, never busy.
4. **Everyone has one home and is in one place at a time.** Nobody vanishes because the view changed. If not everyone fits, those who wait come first, then those at work, and the rest are counted and one tap away.
5. **One world on all devices.** The same people, states, clothes, rules and rewards on the Mac, the phone and the browser. What only changes the view stays on the device where it was chosen; it never rearranges the other one.
6. **Cause, action, effect, all visible.** A tap is answered at once, then the thing happens from start to end, then the reaction. A number going up is not an effect. If a place can't show an action, don't offer it there.
7. **Words match the picture.** Never write that someone sits at the desk while the figure stands. "Favourite" means most often, not last.
8. **One feature, one rule.** Two timers, two counters or two ways to earn the same thing get joined into one.
9. **Play never covers the truth.** A treat, a greeting or small talk is short, gives way to work, and returns to the true state as it is then.
10. **Rewards follow finished work and add up.** Count totals, never days in a row. What was earned stays. Something that is free on one device isn't locked on another. Count what a person would call a job, not every step.
11. **A symbol explains itself on tap.** Rain that stands for a full day looks like real rain, so one tap says why.
12. **Test with the awkward cast:** nobody else, two, twelve and thirty agents; one waiting while all others work; a state that changes halfway through a move; the computer going out of reach.

Ask the owner only when a choice removes something people already have or earned, changes what earns a reward, gives the world a new feeling or theme, costs money, or touches permissions and approvals. Everything else: choose by these rules, build it, and say in one line what you chose.

### Feel, camera, pacing and sound in practice

- **Three sizes of feedback, used in proportion.** Small (a tap, a step, a hover): a tick of sound or a tiny pose change, nothing else. Medium (a job step done, a landing, a pickup): a short squash or pop, a few particles, a sound. Large (a finished job, a level): the full bundle, rarely. Route every effect through one place so the whole app stays in proportion, and start each event with two or three channels, adding one at a time until it reads.
- **Try the interaction with all effects off first.** If the tap does not register on time or the outcome is unclear, fix that; juice on top of a late response reads as lag.
- **Everything returns to rest.** Every scale, offset and shake ends exactly at its rest value, also when it is interrupted or the screen changes mid-effect. Fire an event twice in quick succession as a test.
- **Ease by purpose:** a small overshoot for things that pop in, ease-out for settling, ease-in only for anticipation.
- **Shake the camera or a visual child, never the thing that is hit-tested,** and shake with smooth noise under a value that decays, not a random offset each frame. Keep freezes under about 0.15 s and never let feedback swallow an input.
- **Safe for eyes and stomachs.** No more than three bright flashes a second; Reduce Motion replaces shake and zoom with a tint or a still; with sound off and motion reduced the outcome must still be readable.
- **Cameras follow smoothly at any frame rate:** move by `1 - exp(-rate * dt)` or a critically damped spring, never by a fixed fraction each frame (that is floaty at 30 and snappy at 120). Update the camera after its target has moved. After a jump to a new place, cut and reset the smoothing instead of sweeping across. Keep the face and whatever comes next in view, and clamp what the camera sees, not its centre, so it never shows outside the place.
- **Pacing rises and rests.** Calm before a highlight; wall-to-wall celebration numbs. A new thing is met first where nothing can go wrong, then used for real.
- **Guide with light and landmarks,** not walls or arrows: the eye goes to the brightest, sharpest, most contrasted place, so put that where the next action is.
- **Block out before dressing.** Decide a place with grey shapes at true size, measured against the character, and dress it only after it works. Art on an untested layout is the most expensive work on the part most likely to change.
- **Sound is a mix, not a pile.** Every sound belongs to a group (voice, effects, ambience, interface, music) with its own volume; nothing plays outside them. Voice always wins: ambience and music dip under speech and come back gently (about a third to half a second). Repeated sounds vary: a few takes, small pitch and level changes, never the same sample twice in a row. Sliders feel even when the 0 to 1 value is squared before it becomes gain. On phones aim near -18 LUFS with peaks under -1 dB, and listen to the busiest moment and the quietest transition on the real speaker.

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

### Swift on Mac and iPhone

- **Concurrency.** Prefer structured tasks (`async let`, task groups) over loose `Task {}`; a loose task needs an owner that cancels it. After every `await` inside an actor or a main-actor type, state may have changed: check again before acting on what you read earlier. Never quiet the compiler with `@unchecked Sendable` or `nonisolated(unsafe)`; use a value type, an actor, or a `sending` parameter. Long loops check for cancellation. Prefer the `async` form of an API over its callback form.
- **SwiftUI speed.** A view should read only the state it shows: one broad observed object read at the top redraws everything under it. Keep identity stable in lists (real ids, never the index or a fresh UUID). No heavy work in `body`: no sorting, formatting or image decoding there. Decode and resize images off the main thread at the size they appear. `GeometryReader` and preference chains inside scrolling content cause layout storms. Apply an animation to the smallest view that moves.
- **SwiftUI care.** Every control has a label VoiceOver can read, text scales with Dynamic Type, and layouts survive a resized window. Use current API names, but modernise only what the change touches; suggest the rest separately.
- **Tests.** New unit tests use Swift Testing where the package already does (`#expect`, and `#require` for preconditions so a test stops instead of crashing); UI tests stay in XCTest. Tests run in parallel, so no shared state between them. Test time-based behaviour with an injected clock, not a sleep.
- **Profile before judging speed:** a Release build on a real device, with the symptom named first (slow drawing, stutter while scrolling, memory growth, a hang).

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

## Where parts of this came from

Most of this skill was learned on Heron itself. The main files of these open skills were read in January 2027 (not every reference file they point to), and their ideas were checked against Heron and rewritten here in our own words; no text, code or script was copied from them, and nothing in them is installed or run.

- Axiom by Charles Wiltgen (MIT), `github.com/CharlesWiltgen/Axiom`: SceneKit's status and upkeep, RealityKit structure and fault-finding, display performance and frame pacing.
- Awesome Gamedev Agent Skills (Apache 2.0), `github.com/gamedev-skills/awesome-gamedev-agent-skills`: game feel tiers, camera follow, turning words about a look into a technique, the performance method, level pacing and block-outs, the sound mix, three.js materials and lighting.
- threejs-skills by CloudAI-X (MIT), `github.com/cloudai-x/threejs-skills`: three.js lighting, materials and post-processing.
- Swift agent skills by Paul Hudson (MIT), `github.com/twostraws/Swift-Concurrency-Agent-Skill`, `SwiftUI-Agent-Skill` and `Swift-Testing-Agent-Skill`: Swift concurrency, SwiftUI and Swift Testing review points.
- Skills by Thomas Ricouard (MIT), `github.com/Dimillian/Skills`: the SwiftUI performance audit.
- powerups by Jacky Liang (MIT per its README), `github.com/jackyliang/powerups`: how objects move and the arrival curve, modelling props from photos and real sizes, and showing options that truly differ.

"The logic of the world" also rests on published work: Tynan Sylvester, "The Simulation Dream" (only what players perceive counts); Chris Butcher and Jaime Griesemer, "The Illusion of Intelligence" (characters must show what they are thinking); Steve Swink, "Principles of Virtual Sensation" (predictable results, immediate feedback); Deci, Koestner and Ryan, 1999 (expected rewards can weaken interest, honest feedback strengthens it).

Looked at and left out because its license does not allow reuse here: `dpearson2699/swift-ios-skills` (PolyForm Perimeter).
