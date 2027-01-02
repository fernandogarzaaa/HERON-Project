# Lessons from finished jobs

Heron remembers facts about you. It also keeps short lessons about how a job went, so a similar job goes better next time: a step that failed and what worked instead, a detour it can skip, a trap of your project.

- After a job of three or more steps, Heron asks its fast model once what the job taught. Most jobs teach nothing and leave nothing.
- A lesson is one sentence, such as "When building this project, run the tests with `--locked`." At most two come from one job.
- **A new lesson waits for you.** Open **Memories** and look under **To check**. Confirm the ones that are right. Only a confirmed lesson is used: Heron reads it before a job that looks similar.
- You can edit or delete a lesson like any other memory.
- If you set a check for the work, the lesson says when that check still failed. Whether the work passed comes from the check, never from the model's own word.

## What does not become a lesson

- Anything from a conversation that holds outside content, such as a web page, an email or a message from someone else. Those words cannot teach Heron how to work.
- Jobs that a schedule or another bot started, and spoken turns.
- A sentence that would let Heron skip asking you, or loosen a rule. It is dropped.
- Passwords and keys. The steps are cleaned before the model sees them.

Lessons follow the **Learn about me from conversations** switch in Settings. With it off, none are made. The extra model call counts toward your usage and stops when your allowance runs low.

The code is in `src/lessons.rs`.

AI use runs on your own provider account. No credits are included.
