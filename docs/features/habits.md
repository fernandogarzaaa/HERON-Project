# Notice, remember, automate

When you type the same request three times, Heron offers to make a job of it. The offer is only an offer.

- Only words you typed count. A schedule, a forwarded message, or a conversation that holds outside content is ignored, so a web page or an email cannot promote itself into an automation.
- The third matching ask saves a proposal and its Inbox note together. Nothing is scheduled yet.
  If the note cannot be saved, the next matching request can try again. A failed refresh shows an error with a retry option.
- Confirming the proposal saves the job **off**, in one step. You turn it on from Schedules when you want it to run. Confirming again does not make a second job. Dismissing it creates nothing, and the same request is not offered again.
- The browser inbox shows Confirm and Dismiss. Schedules lists jobs that are off, with Turn on.
- `GET /api/habits` lists open proposals. `POST /api/habits/{id}/confirm` and `POST /api/habits/{id}/dismiss` answer one.

The code is in `src/habits.rs`.

AI use runs on your own provider account. No credits are included.
