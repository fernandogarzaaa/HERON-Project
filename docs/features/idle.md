# Idle background loops

The scheduler, the observer and the page-watch loop keep their short ticks while there is work. A standby copy looks again every 5 seconds so it can take over within a few seconds. When Heron is paused, those loops sleep longer, and adding a watch, saving a job, or unpausing wakes them at once.

| Loop | While working | While paused or standing by |
|---|---|---|
| Scheduler | 20 seconds | 5 seconds on standby, 60 seconds while paused |
| Observer | 60 seconds | 3 minutes |
| Page watches | 30 seconds | 5 minutes while paused |

A reminder that is due still runs on the next active tick. The waits are in `src/idle.rs`.
