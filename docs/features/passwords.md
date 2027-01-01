# Passwords

Heron can sign in to websites for you. Give it your logins on the **Passwords** page
of the Mac app, by dropping an export from your browser or password manager, or by
adding a login by hand.

## Import your passwords

1. Export your passwords from the app you use now, as an unencrypted CSV file.
   Bitwarden's JSON and 1Password's 1PUX also work.
2. Drop the file on the Passwords page.
3. Look at what Heron found and tick what to save. Passwords are not shown. A login
   that has another password than the one already saved is not ticked.
   If a login changes in Heron after this preview, the import leaves it as it is.
4. Let Heron delete the file. An export holds every password as plain text. Heron
   deletes it for good, but backups and synced folders may still have a copy.

Heron reads exports from Safari and Apple Passwords, Chrome, Edge, Brave, Firefox,
1Password, Bitwarden, LastPass, Dashlane, Proton Pass, NordPass and KeePassXC. It
leaves passkeys, one-time codes, notes, cards and logins for apps alone.

## Signing in

Ask for something that needs an account, such as "download my last invoice from
shop.example". When Heron reaches the sign-in page, it asks you. The question names
the site and the account. One yes covers one sign-in, and no mode skips the question.

- A login is used only on the site it was saved for, over https. The site with and
  without `www.` counts as the same one.
- Heron fills in only plain sign-in forms. For a code, a passkey, a CAPTCHA or any
  other form, it gives you the browser window. The same goes for a page that asks for
  your password again, to confirm a change to your account.
- Being signed in approves nothing. Heron still asks before it changes, sends or
  buys something.

## How they are kept

Each login is encrypted in `~/.heron/passwords.json`. The key is only in the macOS
Keychain. Heron gives the AI model the name of a login and the site, not the username
or the password, and passwords are not written to chats or logs.

If the Keychain key is lost, the saved logins can't be opened. That happens when you
restore a backup of Heron without the Keychain or move to another Mac. Keep your
password manager.

A login that stays in the Keychain or 1Password can be linked instead, in
**Settings › Permissions › Saved logins**.
