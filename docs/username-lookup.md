# Username lookup: how "Add friend" and "New chat" find an account

Written after a web test reported that typing an existing username in **New chat**
answered "No account with that username", while the same username worked through the
**Add friend** dialog. Nothing in the app was changed for this; the note records what
the code does so the next investigation does not start from zero.

## Both paths run the same lookup

- New chat (`lib/group_ui.dart`, `NewChatPage`): the typed text is trimmed and
  lowercased into `q`. When `q` matches `^[a-z0-9_.]{3,20}$` **and no contact matches
  the text**, a "start chat with ..." tile appears. Tapping it returns
  `NewChatResult('person', username: q)`, which `_chatActions()` in `lib/main.dart`
  hands to `_startWithUsername(q)`.
- Add friend (`_startByNumber()` in `lib/main.dart`) shows a dialog, trims the input
  and calls `findByUsername(phone)` directly.

Both end in `api.findByUsername` (`lib/api.dart`), which trims, lowercases, strips one
leading `@`, checks the same username pattern and then calls:

```
rpc find_by_username  params: { name: <that string> }
```

The netlify and pages.dev bundles contain the identical call (`find_by_username",
J(["name",l],k,o)`), so this is not a case of the two deployments sending different
payloads.

## The lookup itself is server-side

`find_by_username` lives in the friend's Supabase project (`ihrpcuwryvsozqrgzvsf`).
As far as its behaviour is visible from the app, it matches one profile where
`username = lower(trim(name))` and **excludes the caller's own id**
(`id <> auth.uid()`), returning at most one row. Consequence: typing *your own*
username fails in both paths, and both paths would show the invite dialog for it.

Nobody on our side may change that function. If it ever needs a fix, it goes to the
friend with the request and response captured.

## What to capture if it is reported again

1. The exact string typed, character for character (a leading `@`, a trailing space,
   a Cyrillic or Arabic-script character that looks Latin, or a different case than
   the stored username all change the result).
2. Whether the typed text matched any existing contact: if a contact matched, the
   New chat tile never appears, so a different row was tapped.
3. The request body (`{"name": "..."}`) and the RPC response (`[]` or one row), from
   the browser's network tab or a Supabase log, so the question becomes "what did the
   server answer" rather than "what did the screen say".

The earlier report could not be reproduced after the fact, so it is still open.
