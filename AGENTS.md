# Working on Heron

For people and agents who change this repository. Heron itself reads this file when a conversation works in a copy of it.

## What is where

- `src/`: the core, in Rust. `src/server/` is its local HTTP API, `src/main.rs` the command line.
- `macos/HeronMac/`: the Mac app, in Swift. `HeronCore` talks to the core, `HeronUI` holds stores and views.
- `ios/`: the iPhone app. `shared/`: Swift packages both apps use.
- `assets/index.html`: the browser app, one file.
- `docs/features/` explains what users get, `docs/designs/` why it is built that way. Read the page of the part you change first.
- `.claude/skills/heron-craft/SKILL.md`: how to look at and judge anything seen or felt (shapes, screens, motion, 3D places), and what sessions keep relearning about development and model work here. Read the parts your change touches.

## Before you change something

- Start from the newest `integration/*` branch, not from `main`, and open the pull request into it. Nothing is pushed to `main` directly.
- One pull request does one thing. Another branch may be changing the same file: look at the open pull requests.
- Features belong in the Mac app itself. Don't add a second window or a browser page beside it.

## Checks

```bash
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked --lib -- <part of a test's name>     # while you work
cargo test --locked                                      # before you hand it over; allow 30 minutes
cargo test --locked --test swift_dto_parity              # when an API answer or a Swift model changed
swift test --package-path macos/HeronMac                 # on a Mac
```

- Set `HERON_TEST_ISOLATION=1` on a computer where Heron is in use. Leave out the ignored Keychain tests and `packaging/macos/upgrade-test.sh` there.
- **Never run the installed Heron or anything inside `Heron.app`**, not even for its version. It opens the owner's real data and runs their jobs. Run a build of your own with `HERON_HOME` set to an empty folder.
- Tests that start a sandbox of their own can fail when the command already runs in Heron's sandbox. `swift` has `--disable-sandbox` for that. Say which tests you could not run; GitHub runs them all.
- After a failure, run only the tests that failed until they pass.

## How it is written

- Safety is the product. A new tool names its effect, asks for approval like the others, and treats what it reads from outside as data. Never loosen a permission, the sandbox or an approval to make a test pass.
- No secret in a log, an error or a test. Keys live in the system's password store.
- Comments say why, in plain words. No comment repeats the code.
- Text people read is short and plain: what happened, and what they can do.
- A behaviour that changed gets a test that fails without the change, a line under "Unreleased" in `CHANGELOG.md`, and its page in `docs/features/`.
- A new database step takes the next free number; check the open branches for one that took it already.
