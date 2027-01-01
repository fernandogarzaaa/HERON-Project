# Heron in the car

**Not switched on yet.** Apple lets an app onto CarPlay only after it has granted that app a right for it. The screens
are built, and stay asleep until then. They need iOS 26.4.

## How it works

Open Heron on the car's screen and it calls Heron. Choose a bot from the list to talk to that one instead. The screen
says only whether the agent listens, thinks or speaks, with **Mute** and **End**.

- **Nothing to read.** No answer, card or question appears in the car. What an agent shows waits in the conversation on
  your iPhone.
- **Nothing is approved.** When something needs your yes, the agent says that it waits on the iPhone. A spoken yes counts
  for nothing, as on every call.
- **The microphone is open only behind that screen.** Going to the map or the music ends the call, as does a minute in
  which nobody speaks.
- **A locked iPhone starts no call**, because anyone in the car could then ask about your mail. You can allow it in the
  app's Settings, under "In the car", which appears after the first drive.
- Pairing, the microphone and the question about whose AI reads along are set up on the iPhone. In the car Heron only
  says which of them is missing.

## Switching it on, once Apple has granted it

1. In the developer account, open Identifiers, then `app.heron.phone`, then Additional Capabilities, and turn on the
   CarPlay voice-based conversational right. Then make new provisioning profiles.
2. Set `HERON_ENTITLEMENTS = HeronCar.entitlements` in `ios/Heron/Signing.xcconfig`. A signed build fails with it before
   step 1. For a try in the simulator, give it on the command line of `xcodebuild` instead.
3. Change "Not switched on yet" above, add CarPlay to the notes for Apple's reviewer in [app-review.md](../app-review.md),
   and try it in a car or in the CarPlay Simulator with an iPhone on a cable: start locked and unlocked, mute, end, go to
   the map during a call, unplug during a call, a question that needs a yes, and no internet.

## For developers

- Apple's rules: [CarPlay Developer Guide](https://developer.apple.com/carplay/documentation/CarPlay-App-Programming-Guide.pdf),
  "voice-based conversational apps", read as of October 2026. Voice first after launch, sound held only while it is used,
  and no text or pictures in answers. The voice screen has to show for as long as the microphone is open.
- `Stage` holds the one call that the phone's screens and the car share. `CarScene` is the scene's delegate, `CarScreen`
  what it shows, and `CarRules` what has to be in place first.
- A car call sends `screen: "car"`, and the agent is told that the owner is driving.
