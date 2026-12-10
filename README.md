# لمّة (Lamma)

A WhatsApp-style chat app for a class of friends, with eight games played inside the conversation. Arabic first with full right-to-left layout, English second. One Flutter codebase builds the Android app and the web app. Messages travel between different phones through a hosted Supabase project (free plan).

Live web app: https://getlamma.netlify.app (the same build also answers at https://lamma-chat-3ny.pages.dev)
There are no published demo accounts: create your own on the sign-up screen with any phone number and a password of six characters or more.

## Important: numbers are typed, not verified

Sign-up uses a phone number plus a display name. The number is stored in international (E.164) form but it is **not checked by SMS**. Anyone can sign up with any number. SMS verification costs money and this project runs on free tiers only. The same sentence is on the app's About screen.

## Status (honest)

| Stage | What | State |
| --- | --- | --- |
| 1 | Accounts, direct chats, groups, realtime send/receive, read receipts, typing, last seen, in-chat search, pin/mute/archive, offline queue | Working and tested between separate sessions (see Tests). Not yet tested on a real Android device. |
| 2 | Voice notes, photos, videos, files, stickers, emoji, reply, reactions, forward, delete, profile picture, status | Working and checked between two clients: text, photos, videos and files up to 25 MB, voice notes, stickers and emoji, reply, reactions, forward, delete for me and for everyone, profile picture, status |
| 3 | Eight games inside chats: rock-paper-scissors, memory match, X-O, word guess, would you rather, trivia, draw and guess, forbidden word | Working. Each of the eight was played to a finish between two real clients on the live web build. The Android build in Drive predates them |
| 4 | Audio and video calls | Only an empty `calls` table. **Not started.** |

Known limits: the offline queue holds unsent text only while the app stays open (nothing survives closing the app); the web build is hosted on Cloudflare Pages, which adds no badge; the APK is arm64 only and signed with a fixed release key that stays the same between releases.

## How it works

![architecture](docs/architecture.png)

- Supabase Auth signs people in. The login email is derived from the number (`201111111111@phone.lamma.app`).
- Postgres holds everything. Row-level security means you only read and write conversations you belong to, and you can only send as yourself.
- Realtime streams new rows to open chats; typing and last seen are small rows refreshed every 5 seconds.
- Attachments go to a private storage bucket `media`, capped at 25 MB per file. Free plan storage is about 1 GB in total (Supabase's published figure, not yet measured here).

![database](docs/erd.png)

![message flow](docs/flow.png)

## Games

Eight games sit inside any chat. Open the games button next to the message box, pick a game, and both people play in the same conversation.

| Game | How a round goes |
| --- | --- |
| حجرة ورقة مقص | both pick at the same time; the round line names who won it |
| لعبة الذاكرة | sixteen face-down cards, two flips a turn, a matching pair scores and stays open |
| إكس أو | three by three, three in a row wins |
| خمن الكلمة | one person picks a word, the other guesses letter by letter on an Arabic keyboard; six wrong letters loses |
| تفضل إيه | both answer privately, then the card says whether you agreed |
| أسئلة وأجوبة | three questions, a point for each right answer, the right answer shown at the end of each |
| ارسم وخمن | one draws on a grid, the other guesses what it is |
| الكلمة الممنوعة | one picks three clue words out of eight, the other guesses the secret word from six; picking the trap word loses |

Every move is a row in `game_moves` with a small jsonb payload, and the shared game state sits in the `games` row, so a game does not need both phones awake at the same moment and the same code serves the Android app and the web build.

The three guessing games (خمن الكلمة, ارسم وخمن, الكلمة الممنوعة) keep their answer out of that shared row. The answer lives in `game_secrets`, a table only the player who set it can read, and a guess is sent to the `game_guess` function on the server, which compares it and writes the new public state. So the person guessing never receives the answer in their phone's data, only the result.

Drawing and the forbidden word are tap-only: the drawing board takes taps on a grid rather than free strokes, and the clue words are tapped rather than typed. Typing free text on a phone was slow and messy in testing. Changing either to typed input is a small change.

![games](docs/games.png)

## Run it

```
flutter pub get
flutter run -d chrome \
  --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<that project's anon key>
flutter build web --release \
  --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<that project's anon key>
flutter build apk --release --target-platform android-arm64 \
  --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<that project's anon key>
```

There is no default environment: a build without both defines does not compile, so
nobody ends up on a database they did not choose. The live values are the ones in
`.github/workflows/android-release.yml`; a test build passes the test project's pair.

Sign-in is the form on the first screen: phone number and password. The web build no longer accepts a phone and password in the address bar; that shortcut existed for the screenshot tests and was removed because a password in a URL can end up in logs.

To use your own backend: create a free Supabase project, run `supabase/schema.sql` in its SQL editor, turn off email confirmation (Auth settings), and pass its URL and anon key as the two `--dart-define` values above. The anon key is a public client key by design; the service key is never in this repository.

## Tests

- `flutter test` runs 140 unit tests: phone-number normalisation, login email, the rules of all eight games (including that every word in the word bank can be typed on the letter board), and the Arabic/English strings.
- `SUPABASE_URL=... SUPABASE_ANON_KEY=... python3 test/server_e2e.py` signs up three throw-away accounts and checks 25 rules against the real server: direct chat send and read, non-members cannot read or send, nobody can send as someone else, a 3-member group where everyone sees everyone's messages, nobody can rewrite or move someone else's message, and storage folders that only members can use.
- `flutter analyze` reports no errors or warnings (some deprecation notes from newer Flutter versions remain).

## Layout

```
lib/        app code (main.dart screens, api.dart server calls, game.dart, i18n.dart, theme.dart)
supabase/   schema.sql, the whole database with security rules
test/       unit tests and the server end-to-end check
docs/       diagrams (.dot sources and .png), and the peer stress-test note
assets/     photo and Noto Sans Arabic font
```

Palette: berry and apricot ("توت") is the default; two other palettes are in Settings. Dark mode toggle is in the top corner.

## Credits

Stickers are Google Noto Animated Emoji, licensed CC BY 4.0 (https://googlefonts.github.io/noto-emoji-animation/). They are resized to 160 px in `assets/stickers/`.
