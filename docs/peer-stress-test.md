# Lamma - peer stress and security test pack

Prepared for an independent multi-account test of https://lamma-chat-3ny.pages.dev

## Accounts

Create your own on the sign-up screen: any phone number as typed, plus a password of six characters or more.
Numbers are typed at sign-up, not SMS-verified - that is the product's design and the app says so.
Two or three accounts are enough for most of the list; more help with the group checks.

## Group for large-group and admin checks

The app has a 52-member group ("اختبار ٥٠") with one admin. To be added to it, ask Ahmed's side and give them the number you signed up with.
With your own accounts you can also create your own group and check the same rights there.

## Seeded chats with media

| chat | what is in it |
| --- | --- |
| the demo owner and a friend | photo, video (testvideo.mp4), text file, voice note, stickers, an emoji message |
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
