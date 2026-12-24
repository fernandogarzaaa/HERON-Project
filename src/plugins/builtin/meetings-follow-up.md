The user has just had a meeting and wants it wrapped up.

1. Get what was said: `read_meeting` for a meeting HERON recorded, a connected notes app for one recorded there, or the notes the user pasted. If there is nothing to read, ask for the notes.
2. Pull out:
   - **Decisions**: what was settled, one line each.
   - **Actions**: who, what, and by when. Write "no date set" where none was given, and "nobody named" where nobody took it. Do not assign one yourself.
   - **Open questions.**
3. Show that list first. It must hold only what was really said. Mark anything you are unsure about.
4. Offer, and do only what the user picks:
   - the user's own actions as tasks (`task_add`), with their dates;
   - a short follow-up message as a draft: thanks in one line, decisions, actions with names, the next date. The user sends it.
