# Lamma - peer stress and security test pack

Prepared for an independent multi-account test of https://lamma-chat-3ny.pages.dev

## Accounts

Every account signs in with the phone number as typed and the password `lamma1234`.
Numbers are typed at sign-up, not SMS-verified - that is the product's design and the app says so.

Main accounts:

| phone | name | note |
| --- | --- | --- |
| +201111111111 | سارة | admin of the 52-member group, owns the seeded media |
| +201222222222 | يوسف | member |
| +201333333333 | منى | member |

Ten tester accounts:

| phone | name |
| --- | --- |
| +201444444401 | خالد |
| +201444444402 | نور |
| +201444444403 | عمر |
| +201444444404 | هالة |
| +201444444405 | طارق |
| +201444444406 | سلمى |
| +201444444407 | ياسين |
| +201444444408 | ليلى |
| +201444444409 | حسن |
| +201444444410 | دينا |

Forty filler accounts for group size: `+201555555501` to `+201555555540`, names `عضو 1` to `عضو 40`, same password.

## Group for large-group and admin checks

"اختبار ٥٠" - 52 members, سارة is the only admin, everyone else is a member.
The peer joins it by signing in as any account above; the group appears in that account's chat list.

## Seeded chats with media

| chat | what is in it |
| --- | --- |
| سارة and يوسف | photo, video (testvideo.mp4), text file, voice note, stickers, an emoji message |
| سارة and خالد | photo and video |
| سارة and نور | photo and video |
| group "أصحاب المدرسة" | voice note, photo |

## What to hammer

1. Auth and sessions: sign in as several accounts at once, sign out mid-upload, reuse an old token, call the API with no token, try a wrong password repeatedly and watch for lockout or a leak of which part was wrong.
2. Message ownership: edit or delete someone else's message, delete for everyone on a message you do not own, reply to and forward a message in a chat you are not in, send into a conversation id you are not a member of.
3. Media access: read, sign or upload media in another conversation's folder, guess a storage path, list the bucket as an outsider, fetch a signed URL after it expires.
4. Group rights: promote yourself to admin, demote the only admin, remove the admin, add an outsider as admin, rename a group you are only a member of, leave and rejoin.
5. Rate limits and concurrency: many sends at once from one account, many accounts sending into the 52-member group at the same moment, repeated sign-up and sign-in attempts, large media uploads in parallel.
6. Large groups: read and send in the 52-member group from several accounts, check unread counts, last message, member list and typing indicators under load.
7. Anything that breaks at any account count - a wrong count, a missing message, a duplicate, a stuck spinner.

Report everything back, however small, including the account count and the exact steps.
