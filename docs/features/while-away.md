# While you were away, and your year

## While you were away

Behind the recap and on the year's picture is the 3D lake, the recap's at the hour it is and the picture's by night, with the characters lit by it; a Mac that can't draw in 3D keeps the flat lake.

When you come back to the Mac app after at least half an hour and something ended meanwhile, Heron opens a recap. Heron flies in over the lake, each agent shows its work in turn, and the list on the right fills in. **Skip** shows everything at once. With Reduce Motion or VoiceOver on, everything is there from the start.

Each entry says:

- which agent worked, on what, and whether it finished or didn't work out;
- how long it worked, without the time it waited for your answer;
- what the activity log counts, such as "2 files changed". Only steps that were allowed and worked count;
- how many steps were not done, because they were refused or still wait for you. A job can finish without them;
- the agent's own last message of that work, in quotation marks. That is the agent's word, not Heron's check of it.

**See what needs you** shows what waits for an answer, one at a time, with the same full card as in Inbox. A card stays until you press **Next**, and no key answers it. There is no way to allow several at once.

The recap goes back seven days at most and shows the twelve latest pieces of work. An answer that used no tools is not in it, unless it waits for you. An automation is in it when a
step used a tool or it failed. A conversation you deleted is not in it either.

To stop it from opening by itself, switch off **Open the recap when I come back** in Settings › General. It is then a line on Today. **Go › While You Were Away** opens it at any time. It also waits on Today while another app uses the microphone or the camera, because others may see your screen then. It can't tell when you only listen to a call in a browser, with your microphone and camera off.

Heron counts you as away when its window has not been in front, or the Mac has not been touched, for half an hour. A recap you have not closed stays unread.

## Your year with Heron

**Go › Your Year with Heron** makes a picture you can save or share. You choose what is on it: hours worked, jobs by month, your agents, and their names. Names are off at first. What the jobs were about, files and people are never on it: the numbers behind the picture don't hold them. Nothing leaves the Mac until you share the picture.

- **Jobs finished** are those Heron counts for the catch book on the iPhone: an agent used tools and the run ended well. Counting began with the version that brought the iPhone app, and the picture says from which month.
- **Hours worked** are measured, without waiting for you.
- **Hours saved** are not something Heron can know. Say how many minutes each agent's usual job took you before, and it multiplies that by the jobs that agent finished. The picture calls it your own estimate. Without one the number is not shown.

## API

| Route | What it does |
| --- | --- |
| `GET /api/recap` | What ended since you last used Heron. `show` is true after half an hour away |
| `POST /api/recap/seen` | `{"until": …}` marks a recap as read. `{}` says you are using Heron now |
| `GET /api/recap/year?year=2026` | The year's counts |
| `POST /api/recap/estimates` | `{"agent": "heron", "minutes": 15}`; 0 takes the answer back |

These answer only on the computer Heron runs on. What waits for an answer is in `GET /api/approvals`. The code is in `src/recap.rs`.
