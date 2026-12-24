# Before the iPhone app goes to Apple

Run `python3 packaging/ios/review_check.py --upload`. It reads the code, opens the privacy and help pages, and
stops while a box below is empty. Tick a box only for the build being sent, and empty them again after a release.
The rules are [Apple's guidelines](https://developer.apple.com/app-store/review/guidelines/), read as of
October 16, 2026. Read them again when that date on Apple's page changes.

## For people to check

- [ ] 2.1 The build ran on a real iPhone: pairing, a job, a call, a real notification, a yes with Face ID.
- [ ] 2.4.1 The build ran on an iPad too. Reviewers often use one, also for iPhone apps.
- [ ] 2.1 A video of pairing with a Mac and of a yes with Face ID is linked in the notes for the reviewer. The demo can't show these two.
- [ ] 2.1 The notes for the reviewer below match the build, and the contact's phone number and email are right.
- [ ] 2.3 The description, pictures and keywords show only what this build does, with no price in the pictures.
- [ ] 3.1.3(b) If Heron is on sale anywhere, the app offers the same purchase inside it. If it is not on sale yet, nothing in the app or its texts speaks of buying.
- [ ] 5.1.1 The privacy answers in App Store Connect match PrivacyInfo.xcprivacy and docs/privacy.html.
- [ ] 2.3.6 The age questions are answered, with No for social media, for chat between people and for free web browsing.
- [ ] 5.2.1 A lawyer has looked at the name, or its owner accepts the risk.
- [ ] 5.1.1(i) A lawyer has checked the sentence in docs/privacy.html that Cloudflare and Apple protect data as well as the policy does. Neither agreement has been checked for it, nor whether Cloudflare's covers the free plan.
- [ ] 2.3 The build reaches the Mac through the relay, as the description says. Without the relay, the description has to change back.
- [ ] The trader question for the EU is answered. A trader's address, phone and email are shown in the store there.
- [ ] The relay was up all day, and stays up while Apple looks.

## Notes for the reviewer

> Heron Pro is a companion to the Heron assistant that runs on the user's own Mac. There is no account and no sign-in.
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
> Permissions: the camera scans the pairing code. The microphone and speech recognition are used on calls, and
> speech is recognized on the phone. Face ID confirms approvals. Notifications are optional.
