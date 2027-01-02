# The living lake

The lake at the top of the home page shows what your day is like. It is there in
the Mac app and the browser. The iPhone has [places of its own](phone.md), which
do not follow your day. Open the line under it to read why it looks the way
it does. In the Mac app it is a 3D place, the same as on iPhone, where your own
Heron wades; the browser, and a Mac that cannot draw in 3D, show it painted.

## What you see

| On the lake | Because |
| --- | --- |
| clear, clouds or rain | the day is light, busy or very full. Snow falls instead of rain in winter |
| a rainbow | everything for today is done |
| fog | Heron can't read your calendar |
| a duck with ducklings | one duckling for each meeting left today, eight at most. Its card says how many meetings are left |
| a turtle | a job has been running for over an hour |
| an otter | five jobs were finished today |
| a deer | nothing is planned today |
| an owl | a job is set for tonight |

It clears up as you get through the day. Rain says that a day is full, not that
you did something wrong, and a day off never makes the lake worse. Things that
wait for your OK change nothing here.

The seasons come from your computer's time zone. Heron does not ask where you
are. Near the equator there is a dry and a rainy season instead of four.

## Your choices

- **Seasons**: north, south, or one of two tropical ones.
- **Always cheerful**: no rain, clouds or fog, however busy the day is. The
  reasons are still there to read.
- **Free agents chat**: small talk in the [office](office.md).

## Focus together

Press **Focus with Heron** and choose how long. Heron sits by the water and
fishes while you work, and catches one when the time is over. It does not block
apps or change your notifications.

Focus on days in a row and the lake grows: water lilies after 2 days, a lantern
after 3, a boat after 5, a hut after 10 and a balloon after 20. A weekend off
does not end a streak, and what has grown stays. Stopping early costs nothing.

## Cost and privacy

Everything is worked out on your computer from counts. No model is asked, and
nothing is sent anywhere. The picture moves only while you look at it, not under a
call or the recap, and stands still with **Reduce motion** on. In Low Power Mode, or
when the Mac is hot, it takes half as many steps.

## For developers

- `GET /api/lake` answers with the season, the weather and the visitors, each
  with its reason, the owner's `choices` and `focus`. `POST /api/lake` changes
  `place`, `cheerful` or `small_talk`. `POST /api/lake/focus` with `minutes`
  starts a focus and `DELETE` stops it. The rules are in `src/lake.rs` and
  `src/focus.rs`. Everything is kept under two keys, `lake_choices` and `focus`.
- The pictures and numbers are in `shared/HeronLake/Lake/lake.json`, for every
  app. After a change run `scripts/embed-lake.sh`; a test notices when it was
  forgotten.
- `shared/HeronLake` is a Swift package for macOS, iOS and watchOS, with SwiftUI
  only. `LakePainter` draws a lake that fills a view, `LakeAir` what falls in
  front of it, and `LakeLife` the parts, for the Mac's wide scene in
  `Views/LakeView.swift`. All of it is a function of the time, so a still
  picture needs no clock.
- The browser draws the same in `liveLake` in `assets/index.html`. The colour
  sums there and in `LakeColors.swift` are the same, so change both together.
- Set `HERON_PROOF_DIR` to a folder and run the lake tests to get pictures.
