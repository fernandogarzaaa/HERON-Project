# Idle background loops

The scheduler, the observer and the page-watch loop keep their short ticks while there is work. When Heron is paused, another copy already owns background work, or there are no page watches, those loops sleep longer so an idle computer wakes less often.

| Loop | While working | While idle |
|---|---|---|
| Scheduler | 20 seconds | 60 seconds |
| Observer | 60 seconds | 3 minutes |
| Page watches | 30 seconds | 5 minutes |

A reminder that is due still runs on the next active tick. The waits are in `src/idle.rs`.
