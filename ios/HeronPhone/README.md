# Heron on the phone

The Mac stays the brain. This phone surface asks it questions and allows or dismisses actions that are waiting.

Heron prints an address, a port and a token when it starts. Type those into the phone. The token is not part of this repository, and the phone does not put it in the address.

On the Mac, Heron answers only on this computer until you set `bind` under `[server]` to the Mac's address on your network. Keep that token private.

Beyond the Mac, Heron serves HTTPS. It makes a certificate the first time, keeps it in `~/.heron/tls/`, and prints its fingerprint when it starts (`HTTPS is on. To pair your phone, enter this certificate fingerprint …`). Type that fingerprint into "Certificate fingerprint" with the address, port and token. The phone then accepts only that certificate, so another device on the network can't stand in for the Mac. Copy the fingerprint from the Mac's own screen. It stays the same until you delete `~/.heron/tls/`.

On a network that encrypts by itself, such as your Mac's Tailscale address, you can set `allow_plain_http = true` under `[server]`, leave the fingerprint empty and turn on "Connect without a fingerprint" on the phone. Without that, the phone sends nothing until it has a fingerprint. Don't use `tailscale serve` to forward to a loopback-only Heron: Heron would then see every request as coming from the Mac itself, and give the phone the Mac's full access.

The app that hosts this package needs `NSAllowsLocalNetworking` under App Transport Security in its Info.plist, because no authority vouches for the certificate.

Allow and Dismiss ask the phone to confirm it is you (Face ID, Touch ID or the device passcode) before anything is sent.

This package has no Apple signing team. Opening it in Xcode on a Mac and choosing your team is what installs it on a phone. The macOS CI job compiles the package and runs its tests; it does not sign an app.
