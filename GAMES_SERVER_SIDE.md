# Games: server-side state transitions (applied)

Why: today `games_update` lets any player of a conversation rewrite the whole
`state` jsonb (scores, winner, board). A cheater can set himself the winner.
The fix moves every state transition into Postgres functions and removes the
client's write access to `games.state`.

## Target API (all SECURITY DEFINER, `search_path = public`, execute granted to authenticated only; revoked from public and anon)

- `game_start(p_conversation uuid, p_kind text, p_players uuid[] default null) returns games`
  Builds the initial state server-side, picks the content (word, trivia set,
  draw set, forbidden set, wyr order) and stores the secret part in
  `game_secrets` for the caller only. Requires `is_member(conversation)`.
- `game_move(p_game uuid, p_action jsonb) returns games`
  One entry point. Dispatches on `games.kind`; validates that the caller is a
  player, that it is their turn, and that the action is legal for the current
  state. Reads secrets inside the function. Never trusts client state.
- `game_guess` stays only as a thin wrapper if the app still calls it.

Actions (`p_action->>'a'`):
| kind | actions |
| --- | --- |
| rps | `pick` (choice) |
| memory | `flip` (index), `settle` |
| ttt | `play` (index) |
| word | `letter` (letter) |
| wyr | `vote` (choice) |
| trivia | `answer` (choice) |
| draw | `paint` (index, colour), `guess` (choice) |
| forbidden | `clue` (clue), `guess` (choice) |

## Rules ported from lib/game.dart (line numbers are the current source)

- rps: 139-190. Two picks per round, first to 3, `last` holds both moves.
- memory: 220-320. 6 pairs, seeded shuffle, `missPending` settle step.
- ttt: 322-362. Turn order = players order, winner by line.
- word: 363-425. Word from `wordBank`, 6 wrong letters, picker wins on miss.
- wyr: 428-495. Both pick a side; agreement scores both; higher score wins.
- trivia: 498-560. Turn-based, right answer scores, higher score wins.
- draw: 561-612. Player 1 paints, player 2 guesses one of four words.
- forbidden: 613-660. Player 1 gives 3 clues, player 2 picks one of six; the
  forbidden word loses.

Content banks (word list, wyr questions, trivia questions+answers, draw sets,
forbidden sets) move into the functions as SQL arrays. Secrets (`word`,
`target`, `forbidden`, `answer`) never go in `games.state`.

## RLS / grants

- Drop policy `games_update`.
- Keep `games_select` (members read).
- Remove `INSERT`/`UPDATE` on `games` from `authenticated`; the functions own
  both. `game_moves` stays append-only by players (it is a log, not state).
- `game_secrets`: readable only by the player who set it (existing rule), and
  only the functions read it during a move.

## Test plan (two real accounts, live DB)

1. Start each of the 8 games as A; B is the second player.
2. Play each game to a real finish; check the state and winner.
3. Cheat attempts, each must fail with an error and change nothing:
   - `PATCH /rest/v1/games?id=eq.<id>` setting `state.winner` to self.
   - calling `game_move` out of turn.
   - calling `game_move` with a forged `state` field in the action payload.
   - non-member calling `game_start` / `game_move`.
4. Confirm the app's old `saveGame` path now fails (that is expected; the app
   is updated in the same release).

## After the server side is proven

Dart: `lib/api.dart` `saveGame`/`createGame`/`setGameSecret` become
`game_start`/`game_move`; `lib/main.dart` (14 call sites) sends actions
instead of full states. Then one web deploy and one APK rebuild through the
peer's CI.
