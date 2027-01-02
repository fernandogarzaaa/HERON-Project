# Telegram, models on your Mac, and heads-ups

Three things you can turn on in the Mac app's Settings. All of them are off until you do.

## Write to Heron from any phone

Settings › iPhone, under **Telegram**, press **Connect…**:

1. Open BotFather in Telegram and send it `/newbot`. It gives you a token. Paste it into Heron.
2. Scan the code on your Mac with your phone's camera and press **Start** in Telegram.

Your bot answers only the phone that did this. The code works for five minutes. If a phone was connected before,
Heron asks on the Mac whether the new one is yours.

The token stays in your Mac's Keychain. Messages pass through Telegram's servers, and Heron answers only while
your Mac is on. High-risk actions are still approved on the Mac. This part was tested against a stand-in for
Telegram, not the real service.

## Use a model that runs on your Mac

Open [Ollama](https://ollama.com) or [LM Studio](https://lmstudio.ai) (with its local server on). Heron finds it by
itself: in Settings › AI accounts, and when you first set Heron up. Choose a model and press **Use**. It costs nothing, and
what you write is not sent to an AI company.

- Only models that can use tools are listed, because Heron needs them to do things for you. Ollama's cloud models are
  left out: they don't run on your Mac.
- Ollama gives a model little room for text on most Macs, too little for Heron's instructions. So Heron makes its own
  entry in Ollama, named `heron-` and the model's name, with more room. It holds settings only, not a second copy
  of the model. You can delete it in Ollama at any time.
- In LM Studio you set that room yourself. Heron tells you when it is too small.
- A model on a Mac is slower and makes more mistakes than the large ones. With little memory, choose a small one.

## Heads-ups and quiet hours

Settings › General, under **Heads-ups**:

- **Morning brief**, at the time you choose.
- **Meetings**, before they start and when two overlap.
- **Email marked urgent.**
- **Quiet hours.** Heron doesn't call or speak up then. News arrives without a sound, unless it's urgent.

They use the calendar and mail you connected, arrive as notifications and stay in your Inbox. Turning on
[Agent Link](agent-link.md) for the first time turns the first three on, because then Heron also says them out loud.
One you turn off stays off.
