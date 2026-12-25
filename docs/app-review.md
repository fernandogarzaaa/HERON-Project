# Before the iPhone app goes to Apple

Run `python3 packaging/ios/review_check.py --upload`. It reads the code, opens the privacy and help pages, and
stops while a box below is empty. Tick a box only for the build being sent, and empty them again after a release.
The rules are [Apple's guidelines](https://developer.apple.com/app-store/review/guidelines/), read as of
October 16, 2026. Read them again when that date on Apple's page changes.

## For people to check

- [ ] 2.1 The build ran on a real iPhone: pairing, a job, a call, a real notification, a yes with Face ID.
- [ ] 2.5.4 On a real iPhone a call went on with the phone locked, "Hang up" on the Lock Screen ended it, and swiping the card away ended it too.
- [ ] 2.4.1 The build ran on an iPad too. Reviewers often use one, also for iPhone apps.
- [ ] 2.1 A video of pairing with a Mac and of a yes with Face ID is linked in the notes for the reviewer. The demo can't show these two.
- [ ] 2.1 The notes for the reviewer below match the build, and the contact's phone number and email are right.
- [ ] 2.3 The description, pictures and keywords show only what this build does.
- [ ] 2.5.1 The description names the calendar, reminders, contacts and location, and says that each is optional.
- [ ] 5.1.1 On a real iPhone: each of the five under "What Heron can reach" was refused once and the app went on working, and a job at a place started with the app closed.
- [ ] 2.3 Heron is free on the Mac and the iPhone. The price is set to free, and no text, picture or linked page names a price.
- [ ] 2.3 The description says that AI use runs on the user's own account with a provider and that no AI credits are included.
- [ ] 2.3 A Mac version that can pair with the iPhone is public. Without it, nobody who gets the app can use more than the demo.
- [ ] 5.1.1 The privacy answers in App Store Connect match PrivacyInfo.xcprivacy and docs/privacy.html.
- [ ] 2.3.6 The age questions are answered as below, and the age is set to 16+ or higher.
- [ ] 5.2.1 A lawyer has looked at the name, also against sites and apps with a similar one, or its owner accepts the risk.
- [ ] 5.1.1(i) A lawyer has read "Who helps us run this" in docs/privacy.html. Apple wants us to confirm that others protect the data equally. Cloudflare's addendum (version 6.4, part of its self-serve agreement) supports that, though it doesn't mention the free plan. Apple's developer agreement promises nothing like it for notifications, so the page doesn't claim it.
- [ ] 2.3 The store text and the help page promise use away from home only if this build and the public Mac version both use the relay. The wording for that is at the end of this page.
- [ ] 1.5 There is a public support address that isn't a private one, and both pages show it. Until then the two pages stay offline.
- [ ] The owner has allowed the App Store Connect key to be used for this upload.
- [ ] The owner has approved the age, copyright, content rights and privacy answers, and chosen the countries.
- [ ] The owner has typed the reviewer's contact phone number into App Store Connect.
- [ ] The owner has finished the open release steps for the Mac version that pairs with this build.
- [ ] The trader question for the EU is answered. A trader's address, phone and email are shown in the store there.
- [ ] The relay was up all day, and stays up while Apple looks.

## Notes for the reviewer

> Heron Pro is a companion to the Heron assistant that runs on the user's own Mac. Both are free, and nothing is sold
> in the app or outside it. There is no account and no sign-in.
>
> AI use runs on the user's own account with an AI provider, connected in Heron on the Mac, or on a model on the Mac.
> The app includes no AI credits, sells none, and has no button or link to get any. Nothing in the app is locked.
>
> To review it without a Mac, tap "Look around first" on the first screen. This opens a built-in demo with made-up
> data. Nothing leaves the phone. In it you can tap a character to see its job, answer the question that waits
> ("Allow once" or "Don't allow"), give a new job, hold a voice call, change outfits and read past conversations.
>
> Two things need a paired Mac, so this video shows them: [link]. They are pairing by scanning a code, and approving
> a step on the Mac with Face ID.
>
> The app is not a remote desktop. It shows its own native screens and never the Mac's screen.
>
> AI (5.1.2): the Mac sends the user's words to the AI provider the user set up there. The app names the provider and
> asks before the first message. The user can take this back in Settings, under "Reads what you write".
>
> Network: NSAllowsArbitraryLoads is set because the user's Mac can be at any address and makes its own certificate.
> The app uses only HTTPS, and accepts only the certificate whose fingerprint was in the scanned code.
>
> Background audio (2.5.4, 2.5.14): the user starts a voice call by hand in the app, and it goes on when the phone
> locks, as a call should. While it does, a Live Activity with a "Hang up" button is on the Lock Screen beside iOS's own
> microphone sign. Without that card the call ends as soon as the app leaves the screen. It also ends after five quiet
> minutes. The sound is never sent to the computer or to us. To see it: start a call in the demo or on a paired Mac, then lock the phone.
>
> Permissions: the camera scans the pairing code. The microphone and speech recognition are used on calls, and
> speech is recognized on the phone. The Watch app has a microphone too: it records one phrase while the app is on
> screen, gives it to the iPhone to recognize, and both delete it. Face ID confirms approvals. Notifications are optional.
>
> Calendar, reminders, contacts and location are optional and off. Each is asked for when it is first needed. All can
> be tried in the demo, where what is read stays on the phone. Talk to Heron and write:
> "What is on my calendar?", "Show my reminders", "What is near me?", "Who is Anna?" (this opens the contact picker, and
> the app has no access to the rest), and "When I arrive at the office, tell me what is open".
> The last one makes a job that starts at a place. Only this uses location in the background, by region monitoring:
> the app is told on arriving or leaving, starts the user's own job, and keeps only when each job last
> started. The place's coordinates stay on the phone. A place the user names in a chat is part of that chat. The computer
> keeps the conversation each job starts, until the user deletes it. The demo has no computer, so after arriving, open
> the app: a card shows the job with "Start it now". Location has to be set to Always, with Precise Location on.
> Settings, "What Heron can reach", shows and switches off all five.

## Answers for App Store Connect

**Copyright:** `2026 Fernando Garza`, as in LICENSE. Apple adds the sign itself.

**Content rights:** Yes, the app shows third-party content, and we have the rights. It shows the owner their own
messages and mail from their own computer, and answers from the AI they chose.

**Age questions.** Apple asks to count what an AI assistant may say
([news](https://developer.apple.com/news/?id=ks775ehf), [definitions](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/)).

| Question | Answer | Why |
|---|---|---|
| Parental controls, age assurance | No | The app has neither |
| Unrestricted web access | No | A link in a reply opens in the browser, not in the app |
| User-generated content, social media, messaging, shared location, advertising | No | One person and their own agents |
| Profanity, horror, mature themes, alcohol or drugs, weapons, realistic violence | Infrequent | An AI's answer may touch them when asked |
| Medical information | Infrequent | The same |
| Health or wellness topics | Yes | The same |
| Sexual content or nudity | Infrequent | The same |
| Graphic sexual content, graphic violence, cartoon violence | None | Not offered |
| Dating and relationships | No | The agents are for work, not a romantic companion |
| Gambling, simulated gambling, loot boxes, contests | None | Hats are earned with finished jobs, and nothing is sold |

By Apple's table these answers give 13+. Set it to 16+ by hand: the owner chooses the AI, so its answers can't be
filtered by the app. The privacy page says Heron is not for children under 13.

## Wording for when the relay works

Use this only when the public Mac version and the build being sent both reach each other through the relay.

- Promotional text: "Give your computer a job from anywhere, watch your agents work, and answer when they need you."
- Description, second paragraph: "Give Heron a job while you are out, and it carries on after you close the app."
- Description, first list: "Start work on your computer while you are away."
- Description, "Private by design": "The connection between your phone and your computer is encrypted, at home and away."
- Description, "You need": "An internet connection on both."
- Beta description: "give it work while you are away". Beta test step: "Leave your Wi-Fi and try again."
- Help page, "My phone can't find my computer": "If you are away from home, open Heron on the phone once at home first, so it learns how to reach your computer from outside."
