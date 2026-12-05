# Heron on the phone

The Mac stays the brain. This phone surface asks it questions and allows or dismisses actions that are waiting.

Heron prints an address, a port and a token when it starts. Type those into the phone. The token is not part of this repository, and the phone does not put it in the address.

On the Mac, Heron answers only on this computer until you set `bind` under `[server]` to the Mac's address on your network. Keep that token private.

Allow and Dismiss ask the phone to confirm it is you (Face ID, Touch ID or the device passcode) before anything is sent.

This package has no Apple signing team. Opening it in Xcode on a Mac and choosing your team is what installs it on a phone. The macOS CI job compiles the package and runs its tests; it does not sign an app.
