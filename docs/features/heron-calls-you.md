# Heron calls you

Heron can ring you: in the morning with your day, or when something can't wait. It rings in the Mac app and
on your paired iPhones. The first device to pick up gets the call.

All of it is off until you turn it on, in the Mac app under Settings, Voice, "Calls from Heron".

## What it calls about

- **Your morning.** At the time you choose, on weekdays unless you add the weekend. Heron says which meetings
  are left today, what is due, what waits for your answer and how much mail came in. If you miss it, it rings
  once more ten minutes later, and at most 90 minutes after the time you chose. It says "an invite to" before a
  meeting that someone else set up and that you haven't said yes to, and leaves out what you declined.
- **Something waits for your answer.** A question has waited ten minutes, after its notification.
- **An urgent email** from someone you know. Your model decides what is urgent, as it does for urgent notifications,
  and a stranger's mail never makes it ring, whatever it says.

Urgent calls come at most three times a day, half an hour apart. Turning them on does not bring up what came
in before.

Press **Call me now** to hear what a call is like.

## When it rings

You can answer, put it off with **In 10 minutes**, or decline. It rings for 30 seconds. A missed call can be
called back, and for ten minutes Heron still begins with what it was about.

It does not ring:

- in quiet hours (`quiet_hours`), while Heron is paused, or for the hour after "not now",
- during a meeting in your calendar, or while you talk with Heron. An invite counts once you say yes or maybe,
  so that a stranger can't keep Heron quiet by sending some. If a calendar doesn't say what you answered, it counts,
- while another app on the Mac uses the microphone or the camera, or a call app is playing sound.

What was held back rings afterwards, if it still matters. A morning call set inside your quiet hours comes when
they end. If the Mac is playing something, the call shows
without a sound, and on a locked Mac only the iPhone rings. On a Mac that can't tell whether you are on a call, Heron
doesn't call by itself, and Settings says so.

Heron does not know whether you are on a phone call. The iPhone handles that as it does with any notification.

## On the iPhone

The call is a notification with a ringing sound. Hold it for the two buttons, or tap it to answer.
It shows who calls and one of a few fixed reasons, never a name or a subject. It rings through Focus only if you
let Heron's time sensitive notifications do so, and never through the silent switch.

It doesn't use Apple's own call screen. Apple keeps the technology behind that for people who call other people.

## What it may do

A call you pick up is a call like any other ([voice-calls.md](voice-calls.md)): what you say counts as outside
content, and a spoken "yes" approves nothing. The opening words are put together on your computer without
a model. They go to your agent's model with your first answer, so that it knows what it just told you. Titles and names in
them are marked as outside content, apart from Heron's own words.

## For developers

- `src/owner_call.rs` decides, and `src/server/owner_call.rs` has the routes. Settings: `call_morning`,
  `call_morning_at`, `call_weekends`, `call_waiting` and `call_mail` under `[agent]`.
- Before it rings, the core sends `ring_ask`. The Mac app has 1.5 seconds to answer
  `POST /api/ring/{id}/busy`. Then come `ring`, and `ring_end` with `answered`, `declined`, `later` or `missed`.
- `POST /api/ring/{id}` with `{"how": "answered"}` ends the ringing everywhere and returns `{agent, text}`:
  who speaks, and what to say first. The second device gets a 409. `GET /api/ring` is the call that rings, or `null`.
- The ringing sound is made by `packaging/sounds/ring.py`.
