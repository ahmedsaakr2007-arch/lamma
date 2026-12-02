# لمّة (Lamma)

A WhatsApp-style chat app for a class of friends, with games that will be played inside the conversation. Arabic first with full right-to-left layout, English second. One Flutter codebase builds the Android app and the web app. Messages travel between different phones through a hosted Supabase project (free plan).

Live web app: https://lamma-ahmed-chat.netlify.app
Demo accounts (phone number, password `lamma1234`): +201111111111 سارة, +201222222222 يوسف, +201333333333 منى.

## Important: numbers are typed, not verified

Sign-up uses a phone number plus a display name. The number is stored in international (E.164) form but it is **not checked by SMS**. Anyone can sign up with any number. SMS verification costs money and this project runs on free tiers only. The same sentence is on the app's About screen.

## Status (honest)

| Stage | What | State |
| --- | --- | --- |
| 1 | Accounts, direct chats, groups, realtime send/receive, read receipts, typing, last seen, in-chat search, pin/mute/archive, offline queue | Working and tested between separate sessions (see Tests). Not yet tested on a real Android device. |
| 2 | Voice notes, photos, videos, files, stickers, reply, reactions, forward, delete, profile picture, status | Database and client code partly written, **not working or tested yet** |
| 3 | Eight games inside chats (word guess, trivia, X-O, rock-paper-scissors, draw and guess, memory match, would-you-rather, forbidden word) | Tables and an X-O board only. **Not working yet.** |
| 4 | Audio and video calls | Only an empty `calls` table. **Not started.** |

Known limits: the offline queue holds unsent text only while the app stays open (nothing survives closing the app); the free Netlify host shows a small "Powered by Netlify" badge on the web build; the APK is arm64 only and signed with the Android debug key (fine for sideloading, not for a store).

## How it works

![architecture](docs/architecture.png)

- Supabase Auth signs people in. The login email is derived from the number (`201111111111@phone.lamma.app`).
- Postgres holds everything. Row-level security means you only read and write conversations you belong to, and you can only send as yourself.
- Realtime streams new rows to open chats; typing and last seen are small rows refreshed every 5 seconds.
- Attachments go to a private storage bucket `media`, capped at 25 MB per file. Free plan storage is about 1 GB in total (Supabase's published figure, not yet measured here).

![database](docs/erd.png)

![message flow](docs/flow.png)

## Run it

```
flutter pub get
flutter run -d chrome          # or an Android device
flutter build web --release
flutter build apk --release --target-platform android-arm64
```

On the web build, `?phone=%2B201111111111&password=lamma1234` signs in directly and `&open=1` opens the first chat (used by the screenshot tests; the phone build ignores them).

To use your own backend: create a free Supabase project, run `supabase/schema.sql` in its SQL editor, turn off email confirmation (Auth settings), and put your project URL and anon key in `lib/api.dart`. The anon key is a public client key by design; the service key is never in this repository.

## Tests

- `flutter test` runs 14 unit tests: phone-number normalisation, login email, X-O rules and bot, Arabic/English strings.
- `python3 test/server_e2e.py` signs up three throw-away accounts on the real server and checks 13 rules: direct chat send/read, non-members cannot read or send, nobody can send as someone else, a 3-member group where everyone sees everyone's messages.
- `flutter analyze` reports no errors or warnings (some deprecation notes from newer Flutter versions remain).

## Layout

```
lib/        app code (main.dart screens, api.dart server calls, game.dart, i18n.dart, theme.dart)
supabase/   schema.sql, the whole database with security rules
test/       unit tests and the server end-to-end check
docs/       diagrams (.dot sources and .png)
assets/     photo and Noto Sans Arabic font
```

Palette: berry and apricot ("توت") is the default; two other palettes are in Settings. Dark mode toggle is in the top corner.
