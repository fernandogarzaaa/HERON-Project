# Quick Heron

Press **⌃⌥H** in any Mac app and a small panel opens over it, with the text you had selected. Pick Explain, Improve, Shorten, Draft a reply, Make a task or Translate, or type your own question. Press the keys again, or Esc, to close it. Change the keys, or turn them off, in **Settings › General**.

## What Heron sees

- Only the text you had selected, only at the moment you press the keys. Never the rest of the window.
- Nothing from password fields, password apps, or apps you excluded under watching. A password shown as plain text in any other app can't be told from other text.
- The panel shows the text before anything is sent. Take it off with ✕. Nothing leaves the Mac until you press a button or Return.
- At most the first 20,000 characters.

macOS asks for **Accessibility** access before Heron can read a selection. Without it, or in an app that does not say what is selected, copy the text and press **Use what I copied**. Heron reads the clipboard only when you press that, and leaves out what a password app marked as secret.

## What Heron does with it

The question starts a conversation of its own, which you find later in the main window. The selected text goes along as a shared document, so it counts as outside content: Heron asks before it changes anything, whatever the text says. A request for your OK shows in the panel, and you answer it in the main window, where the whole request is.

After Improve, Shorten or Translate, **Replace the text** puts the answer where your selection was, if the app allows it and the selection is still the same. **Put my text back** undoes that. Only your click does this, never Heron by itself. It is not offered in Terminal and similar apps, or in code editors with a terminal inside, where new text could run as a command. Nor is it offered when the answer has several lines and your text had one.

## In the code

| What | Where |
|---|---|
| Reading and replacing the selection | `macos/HeronMac/Sources/Heron/SystemDesktop/SystemQuickSource.swift` |
| The rules and the types | `macos/HeronMac/Sources/HeronCore/QuickSelection.swift` |
| What the panel does | `macos/HeronMac/Sources/HeronUI/Stores/QuickStore.swift` |
| How it looks | `macos/HeronMac/Sources/HeronUI/Views/QuickView.swift` |
| The window and the keys | `macos/HeronMac/Sources/Heron/QuickPanel.swift`, `GlobalHotKeys.swift` |
