# Living 3D world

The Mac Office page and the iPhone visit stage share one sunlit lakeside loft. The sky, the lamps and the air follow the local clock and the day's weather. Location is never asked: with no weather reading the loft stays golden and clear.

## Time of day and weather

Dawn, sunlit morning, golden hour, dusk and cozy night each set the key, fill and rim light, the window sky, and how warm the room feels. Clear weather keeps golden dust in the air. Rain turns those motes into soft rain and cools the light. Overcast and partly cloudy sit in between.

The mapping lives in `shared/HeronPlaces` (`PlaceAtmosphere`). Both apps read it. If the clock cannot be read, golden hour is used.

The RealityKit visit stage uses one shared rig from that atmosphere: a warm key with contact shadows, a cooler sky fill, a golden rim, and a soft bounce. The daylight HDRI lights PBR materials; the backdrop stays the hour's sky colour. Camera presets keep the figure clear of sheets, typing, and the toolbar.

## Focus together

A 25-minute focus session, or a custom length, can start on the Office page or from the iPhone lake. Pause, resume and reset stay on the device when the computer is away. The companion sits at the desk while the timer runs, and takes the lounge on a break.

## Office props

On the RealityKit office, the walnut desk and MacBook open a new chat, the coffee mug starts or pauses focus, the golden paper plane opens the inbox, and the task cards open schedules. The desk lamp speaks the morning briefing. On the Mac SceneKit office, furniture kinds map the same way. Every mapped prop does something.

## Voice

While Heron speaks, playback amplitude opens the beak and adds a small head and crest motion. **Voice Morning Briefing** on the Office page and the iPhone lake reads today's calendar, tasks and inbox. If the voice cannot play, the words stay on screen.

## Apple shortcuts

On the Mac, Settings › General turns the Quick Ask hotkey on or off. Siri and Shortcuts can Ask Heron, start a focus session, speak the morning briefing, or check the inbox. The iPhone has the same Shortcuts. A Home Screen widget and a Lock Screen card can show the focus clock from an App Group snapshot. They do not add a new signed extension target.
