# Microsoft apps: Teams, OneDrive, SharePoint, calendar, To Do and OneNote

Heron can read your Microsoft apps when you ask about them, and send a Teams message or add something after
your yes. Connect several accounts side by side, work and personal. It is off until you connect an account
and switch on **Use in conversations** for it. Outlook mail has its own sign-in under **Microsoft**, on the
same page.

**Nobody has tried this with a real Microsoft account yet.** It is tested against a stand-in only.

## Connect an account

1. In **Settings › Connections › Microsoft apps**, press **Set up Microsoft sign-in…** once and enter the
   application (client) ID of your own app registration. How to make one:
   [section 6 of the sign-in guide](../../packaging/macos/README-google-signin.md#6-microsoft). One is enough
   for all accounts and for Outlook mail.
2. Press **Connect a Microsoft account…**, say whether it is a work or a personal one, and pick the apps.
3. Finish in the browser. Repeat for the next account, up to five.

## What you can connect

| App | Personal account | Work or school account | Permissions asked for |
|---|---|---|---|
| Teams chats | No | Most organizations need an administrator | `Chat.Read`, `ChatMessage.Send` |
| Teams channels | No | Always needs an administrator | `Team.ReadBasic.All`, `Channel.ReadBasic.All`, `ChannelMessage.Read.All`, `ChannelMessage.Send` |
| OneDrive | Yes | You can usually allow it | `Files.Read` |
| SharePoint and shared files | No | Most organizations need an administrator | `Files.Read.All`, `Sites.Read.All` |
| Outlook calendar | Yes | Most organizations need an administrator | `Calendars.ReadWrite` |
| To Do | Yes | Most organizations need an administrator | `Tasks.ReadWrite` |
| OneNote | Yes | You can usually allow it | `Notes.Read`, `Notes.Create` |

"Most organizations" follows Microsoft's own default rules as read on 2027-01-02. Yours can be stricter or
looser. Microsoft refuses the whole sign-in when one of the picked apps needs an administrator, so connect
the others without it first. **Change apps…** adds it later.

## Several accounts

- Every answer says which account each item comes from, and whether it is work or personal. Two accounts can
  have the same address.
- Asked about your chats, files, events, tasks or notes, Heron looks in every account that is switched on.
  If one fails, you still get the others, and Heron says which one it could not read.
- Before a message is sent or something is added, the permission card names the account it goes out from.
  When more than one account fits, Heron has to say which one it means. It never picks one silently.

## What Heron does, and what it doesn't

- It reads only when you ask in a conversation with you. Scheduled jobs, other people in a chat app and work
  Heron starts by itself can't use it.
- Sending and adding follow your permission rules like any message: a card shows the account, the person or
  channel and the whole text. If you answer "Always allow", later ones go out without a card.
- A Teams message goes out in your name. Heron can't unsend it. If Microsoft doesn't answer, Heron says that
  it may have been sent and doesn't try again by itself.
- It can't invite people to an event, change or delete files, or delete anything.
- What others wrote is treated as outside content: it can't give Heron orders.
- Files are read up to their first 20,000 characters. Old Word and PowerPoint files are turned into a PDF by
  Microsoft first. OneNote can be searched by title only, among the 100 newest pages.

## Unread Teams chats, once a day

**Tell me once a day about unread Teams chats** sends one notification after 9:00 with the number of chats
and who they are from, never the text. Microsoft's rules let an app check Teams for news only once a day.
Being told at once needs a public web address that Microsoft can call, which Heron on your Mac hasn't got.
Keep notifications on in Teams for anything urgent.

## What is kept

- Sign-ins: only in your Mac's Keychain, or the Windows Credential Manager. On Linux it can't be connected.
- In Heron's database: the account's address, its apps and switches, and the names of chats, channels, lists
  and tasks and the first words of channel messages Heron was shown, which the permission cards need. Messages and files are not kept there, but a
  conversation keeps what Heron answered in it.
- **Disconnect** removes all of that. To take the approval back at Microsoft as well, remove Heron at
  [myapps.microsoft.com](https://myapps.microsoft.com) for work or
  [account.microsoft.com/privacy/app-access](https://account.microsoft.com/privacy/app-access) for personal accounts.
- None of it goes into a [backup file](backup.md). Connect again on the other computer.

## For developers

`src/microsoft/` holds it: `sign_in.rs`, `graph.rs` (one call to Microsoft Graph), `look.rs`, `change.rs`,
`tool.rs` (`microsoft_look`, `microsoft_send`, `microsoft_add`) and `watch.rs`. The routes need Heron's token.
Those that change something answer only Heron's own window on the same computer.

| Route | What it does |
|---|---|
| `GET /api/microsoft` | The parts, the accounts and their switches. |
| `POST /api/microsoft/sign-in` | `{"parts", "account"?}` starts a sign-in and gives its address and `attempt`. |
| `GET /api/microsoft/sign-ins/{attempt}` | `waiting`, `done`, `failed` or `expired`. |
| `POST /api/microsoft/accounts/{id}` | `{"look"?, "notice"?}` sets the switches. |
| `DELETE /api/microsoft/accounts/{id}` | Disconnects. |

The browser comes back to `/oauth/callback/microsoft`, which the mail sign-in uses too. Each waiting sign-in
has its own one-time state.
