# Practice room

Rehearse a job interview, pitch or hard conversation with an invented character. You can type or speak.
AI use runs on your own provider account. No credits are included.

## Start on Mac or iPhone

1. On the Mac open **Office** and choose **Practice room**. On a paired iPhone open **Practice** from the lake.
2. Choose **Interview**, **Pitch** or **Hard talk**. Give the character something specific to respond
   to, such as the job you want or the decision you want your audience to make.
3. Choose a partner. Maple is patient. Iris stays calm. Quill wants numbers. Basil is in a hurry.
   Vesper questions your assumptions. Ember is hard to please. The preview shows who you picked.
4. Choose 3 to 30 minutes. Choose **Use text** to type or **Use voice** to open the microphone.
   You can use text if you don’t grant microphone or speech recognition access.

All six partners appear in the same study on Mac and iPhone. Their eyes move and blink, and
they nod and move their mouths as they speak. Turn on **Reduce Motion** to keep your partner
still. If a model or the study can’t load, practice continues on the standard stage.

In voice mode, a short pause gives you time to think. If you keep talking before the character
answers, the app joins the phrases. You can interrupt, mute the microphone, or say “goodbye.”
Choose **Continue in text** to close the microphone and keep the same partner, conversation and
time limit. Edit any unsent words before you send them. An answer already on its way can finish.
If the app can’t confirm it was saved, use **Try saving again**.

Choose **End and get feedback** in either mode. When the time is up, finish your answer and the
character wraps up. Five minutes of silence ends a voice session.

The iPhone screen stays awake during voice practice unless you’re using CarPlay. Leaving the phone
app or locking the Mac ends voice practice. If the microphone disconnects and can’t reconnect,
the app tries to save your last words and end the session. Open **Past practices** to check the
transcript. If the Mac can’t provide the selected character’s voice, the iPhone tells you when
it switches to its own voice.

If a spoken answer is longer than 6,000 characters, the conversation switches to text.
Shorten the answer and send it without repeating it aloud.

## Read the score and coaching

Each answer updates four goals. For an interview the checks look for an example, your role, a result
and a number. For a pitch they look for the problem, the offer, a number and a next step. For a hard
talk they look for your perspective, a need, recognition of the other person’s perspective and a
question that invites a response.

The checks match English words and phrases in your answers. Choose your own words. Meeting all four
goals doesn’t guarantee a good answer and the checks can miss other ways of making the same point.
Each match shows your words. The topic, the character and the model’s feedback score no points.

Afterward, read **What worked**, **What to change** and **Next time**. The core checks quotes against
your answers and drops points it can’t verify. Coaching comes from the transcript. The model can’t
judge your tone or facial expression. You can also see your share of the words, longest answer,
questions, hedges and interruptions.

## Return to a conversation

Open **Past practices** on either device. Refresh to see changes from the other one. Resume a practice
that hasn’t ended, retry missing feedback, read the transcript, or use the same setup again. If another
device answered first, you can copy your unsaved words before reloading. **Delete practice** asks
before it removes the conversation and its feedback from your Mac. A complete refresh on
the other device closes a deleted transcript. An incomplete refresh keeps it open.

Your provider receives the topic and conversation. Speech recognition runs on the device. The app
doesn’t save audio. The Mac keeps up to 100 conversations in encrypted storage. It keeps up to
100 empty practices separately so starting and cancelling won’t displace a conversation.
Closing an empty practice removes it. The characters have no tools and can’t send your words to an agent or approve
an action.

## Local and paired API

| Request | Result |
| --- | --- |
| `GET /api/practice` | Scenarios, characters and recent practice summaries |
| `POST /api/practice` | A greeting for `kind`, `person`, `about` and `minutes` |
| `GET /api/practice/{id}` | Transcript, counts, scored criteria and available feedback |
| `POST /api/practice/{id}/say` | The reply to `text`, with `after`, `cut_in` and a UUID `turn_id` |
| `POST /api/practice/{id}/finish` | Close the conversation and request coaching, or retry missing coaching |
| `POST /api/practice/{id}/discard-empty` | Remove an empty practice if nobody has begun an answer |
| `DELETE /api/practice/{id}` | Remove a saved practice |

Send a new UUID in `start_id` for each new practice. Reuse it if the opening reply is lost.
Use the current line count for `after`. Send the transcript’s `revision` with an answer or finish
request so you can detect an edit that didn’t change the line count. Keep the same turn ID, line
count and revision when retrying or extending the same answer on one device. Start the next answer
with a new ID. On HTTP 409, reload before continuing. These routes require the same authentication
as other conversations.
