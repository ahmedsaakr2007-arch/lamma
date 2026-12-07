# A message the server refuses is kept, shown, and can be sent again

Branch `outbox-failure-state`, off main `fca30a8`.

## What it does

A text message that fails to send is written to a sealed queue on the device and drawn
as a bubble marked "مش اتبعتت" with an "ابعت تاني" control. The queue survives a page
reload and an app restart. Tapping the control puts the message back in the send path.

Two states, not one:

- **not sent** - the server answered and refused (a `PostgrestException` that is not a
  token error). Retrying on its own would hammer a refusal, so it waits for the person.
- **retrying** - no answer, a busy server, a rate limit, or the encryption keys not being
  ready yet. The loop retries these, oldest first, and stops when one is refused.

The queue is one AES-256-GCM blob per account, key in the platform key store (browser
storage wrapped by the browser's crypto on web, the Android keystore on the phone), so
the key store only ever holds ciphertext. A queue that cannot be opened is reported once
in the same words as a refused message rather than dropped in silence.

Screen readers get the bubble as one name - "«النص». مش اتبعتت … ابعت تاني" - and the
state change is announced.

## What it covers, plainly

**Text only.** Sticker, voice, photo, video and file sends still catch their error, log
it, and show "upload failed"; they are **not** queued, so a refused or dropped media send
is still lost. That is the next piece of work, not something this branch hides.

## The bug that made the first four commits useless in a browser

`newId()` used `_rand.nextInt(1 << 32)`. On the web that throws a range error, and the
throw happened **inside the failure path itself** - after the send failed, before anything
was written or drawn. So the queue never ran: no bubble, nothing stored, no error the
person could see. It passed every test because the tests use a memory key store and never
call the web's `Random`.

Found by driving a real build in a real browser and refusing the insert with a 403. Fixed
by using `0x7fffffff`, the largest bound `nextInt` accepts on every platform.

The lesson worth keeping: a failure path has to be run against the platform it ships on.
A green suite says nothing about code that only executes when something else has already
gone wrong.

## Why the TEST site was talking to live

`lib/api.dart` hardcoded the live project URL and the live anon key, so every build made
from the tree talked to the live database no matter where it was hosted. That is how the
TEST alias ended up serving a live-pointed build. Commit `7de5e76` moves both to
`String.fromEnvironment` with the live values as defaults, so a build has to be told where
it points, and a build that is not told still lands where it always did. It can go to main
on its own.

## Evidence

Driven on `https://lamma-test.pages.dev` (deployment `4071d2bd`, served `main.dart.js`
sha256 `a8d4005b210fad7982bce787f32e8530dc471a286e5f0960c5621d156f5f65b6`, which carries
the TEST project ref once and the live ref zero times), signed in as a TEST account, with
`window.fetch` answering the message insert with 403 / code 42501:

1. `cloud-browser-20261207-160811.png` - refused send, bubble "مش اتبعتت" + "ابعت تاني",
   sealed queue written to browser storage.
2. `cloud-browser-20261207-160834.png` - after a full page reload, the bubble is still
   there, read back from the queue.
3. `cloud-browser-20261207-160906.png` - "ابعت تاني" tapped with the refusal gone: the
   message arrives as a normal bubble with a tick, and the queue slot is deleted.

Not proven here: media/voice/sticker failures (not covered), a restart of the Android app
(web reload only), and the resend of an item whose conversation was deleted meanwhile.
