# HeronPhone

The code of Heron's iPhone app, as a Swift package. The app itself is `ios/Heron`. What it does and how it
connects: [docs/features/phone.md](../../docs/features/phone.md).

- `Link/`: the pairing code, the paired computers, the pinned HTTPS connection, and the demo.
- `HeronPush` (a second target): opens sealed notifications, also beside the app.
- `PhoneModel.swift`: what the screens show.
- `Views/` and `Notifier.swift`: the screens and notifications. They are compiled only for iOS, so `swift test` on a Mac covers the rest.
