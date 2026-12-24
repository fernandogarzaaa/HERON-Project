# Practice room

Rehearse an interview, a pitch or a hard talk out loud before the real one. You talk with an invented
character on a call, then read what worked and what to change.

## In the Mac app

1. Open **Practice** in the sidebar and choose Interview, Pitch or Hard talk.
2. Write what it is about: the job, who you are pitching to, or what you need to say and to whom. The
   more you write, the closer the questions.
3. Choose who to face. Maple is kind and patient, Iris calm, Quill wants numbers, Basil is short of
   time, Vesper doubts you, and Ember is hard to please.
4. Choose a length and press **Call**.

Talk as on [a call with an agent](voice-calls.md). You can pause to think: the character waits a moment
before it answers, and if you go on talking it takes its answer back. You can also cut in. When the time
is up, the character closes the conversation. "Goodbye" or **End and get feedback** ends it sooner.

## The feedback

- **What worked** and **What to change** each start from a sentence you said. Heron checks every quote
  against what it heard and drops a point when the quote is not there.
- **Next time** is the one thing to try first.
- **Counted** is counted, not judged: your share of the words, your longest answer, how many questions
  you asked, how often you softened what you said ("maybe", "I think"), and how often you cut in.

A model writes the feedback, so take it as one listener's opinion. It works from the words only: it
can't hear your tone or see your face.

## What is kept

Your voice is not recorded, and words are recognized on this Mac. What you write and say goes to your AI
model, which plays the character and writes the feedback. The words are saved encrypted on this Mac, the
last 100 practices, until you delete them. A practice in which you said nothing is not kept.

The characters have no tools: nothing said in a practice changes a file, sends a message or reaches your
agents. They are invented and don't imitate real people.

A practice ends when the screen locks or sleeps, and after five minutes in which nobody speaks.

## API

| Route | What it does |
| --- | --- |
| `GET /api/practice` | The kinds, the characters and past practices |
| `POST /api/practice` | Starts one: `kind`, `person`, `about`, `minutes` (3 to 30) |
| `GET`, `DELETE /api/practice/{id}` | One practice with its lines, feedback and counts |
| `POST /api/practice/{id}/say` | `text`, `after` (how many lines you have) and `cut_in`; returns the practice with the answer |
| `POST /api/practice/{id}/finish` | Ends it and writes the feedback |
