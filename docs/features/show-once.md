# Show Heron a task once

Do a task yourself while Heron follows along. Heron writes down the steps, you check them, and after one practice run you can ask for the task again. It is in the Mac app, on the **Show Heron** page and in the menu bar panel.

## How it goes

1. Give the task a name and press **Start showing**. A black bar with a red dot stays on top of the screen, with the time, **Pause** and **Stop**. The menu bar icon changes too.
2. Do the task in your own apps, then press **Stop**. A showing stops by itself after 10 minutes.
3. **Here's what I saw** lists what was recorded. Take out any line you don't want used. So far everything has stayed on your Mac.
4. Press **Write the steps**. The lines you took out are deleted, and the rest goes to your AI model, which answers with a short list of steps.
5. Change the steps in your own words, say who does each one, and mark each value as **Changes each time** or **Stays the same**.
6. Press **Try it while I watch**. Heron does the task for real, in its own conversation, and asks before every change (unless unrestricted mode is on).
7. Press **It worked, save it**. If you change a step after the practice run, you practise again before you can save.

From then on, press **Do it again** on the page or ask for the task by name in any conversation. **Forget…** deletes it.

## What is recorded

| Recorded | Never recorded |
|---|---|
| The names of the apps, windows, buttons and fields you use | Video, pictures of the screen, sound |
| What you type in ordinary fields, and shortcuts | What you type in password fields, or in a field Heron can't identify |
| What you drag, and where to | What you type in a terminal, a virtual machine or a remote screen, because a password there has no password field |
| | Anything in the password managers Heron knows, Keychain Access or System Settings, and apps on your own leave-out list |

**Left out when Heron recognises it:** bank, health, sign-in and private browser windows. Heron goes by the window's title and the site's address, so it can miss one. Some browsers don't say which windows are private. If you use one, tick **Leave out my web browsers this time** before you start.

If you type fast in an app that answers slowly, Heron can't be sure which field a key was meant for, and leaves it out. A showing also stops when the screen locks. Card numbers, codes and passwords that Heron recognises elsewhere are taken out as well, but it can miss some, which is why you check the lines first.

The recording is encrypted on your Mac. It is deleted when you save the task, when you discard it, or after 24 hours. The practice run is an ordinary conversation and stays in your chat history until you delete it.

## What a learned task may do

Saving a task gives Heron no permission. A repeat asks each time before it runs a command, sends or submits something, sets up work for later, or does anything hard to undo, whatever your permission mode and standing rules say. The one exception is [unrestricted mode](unrestricted.md): while it is on, repeats and practice runs ask only before paying and before using a saved login, and where your own “ask me first” rules say so. Changes to files in the working folder follow your usual settings and can be undone. A practice run asks before every change. You sign in yourself. If something looks different from what the steps expect, Heron is told to stop and ask.

A learned task is a skill in `~/.heron/skills`. Values that change each time are not kept in it. If you delete the skill, the task goes with it. A new skill of the same name is a skill of its own.

## Limits

- Heron repeats a task through connected apps, your files and its own browser. A step that needs another Mac app is left to you: Heron says what to do and waits.
- It needs Accessibility and Input Monitoring in System Settings. macOS may ask you to reopen Heron after you allow the second one.
- Some apps don't tell macOS which field is in use. Typing there is treated as private and left out.
- You can't talk while you show a task, or put a learned task on a schedule from this page.
