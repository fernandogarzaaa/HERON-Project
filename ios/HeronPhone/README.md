# HeronPhone

The code of Heron's iPhone app, as a Swift package. The app itself is `ios/Heron`. What it does and how it
connects: [docs/features/phone.md](../../docs/features/phone.md).

- `Link/`: the pairing code, the paired computers, the pinned HTTPS connection, and the demo.
- `HeronPush` (a second target): opens sealed notifications, also beside the app.
- `PhoneModel.swift`: what the screens show.
- `Lake/`: the lake and who stands in it, drawn with `shared/HeronAvatar`.
- `Call/`: the voice call. `CallWords`, `CallEars`, `ReplyStream`, `SpokenText`, `SpeechCollector` and `HostClock` are links to the Mac app's files, so change them there.
- `Sharing/`: what the share sheet and the camera send, and what waits for the computer. The share sheet itself is the target `HeronShare` in `ios/Heron`, which links this package, so nothing here may use `UIApplication.shared`.
- `Views/` and `Notifier.swift`: the screens and notifications. They are compiled only for iOS, so `swift test` on a Mac covers the rest.
