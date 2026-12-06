import 'dart:math';

import 'package:flutter/material.dart';

/// Tic-tac-toe, played inside the chat.
///
/// The game lives in ordinary messages: each move is a message of kind `game`
/// whose payload carries the board and whose turn it is next. That means the
/// history of a game is the history of the conversation, and both players see
/// the same thing because they read the same messages.

const tttLines = <List<int>>[
  [0, 1, 2], [3, 4, 5], [6, 7, 8],
  [0, 3, 6], [1, 4, 7], [2, 5, 8],
  [0, 4, 8], [2, 4, 6],
];

String emptyBoard() => '---------' ;

String placeMark(String board, int index, String mark) {
  if (index < 0 || index >= 9) return board;
  if (board[index] != '-') return board;
  return board.substring(0, index) + mark + board.substring(index + 1);
}

String? winnerOf(String board) {
  for (final line in tttLines) {
    final a = board[line[0]], b = board[line[1]], c = board[line[2]];
    if (a != '-' && a == b && b == c) return a;
  }
  return null;
}

bool isFull(String board) => !board.contains('-');

List<int> winningLine(String board) {
  for (final line in tttLines) {
    final a = board[line[0]], b = board[line[1]], c = board[line[2]];
    if (a != '-' && a == b && b == c) return line;
  }
  return const [];
}

/// A simple opponent for the demo accounts: win if it can, block if it must,
/// otherwise take the middle and then any free square.
int? botMove(String board, String mark) {
  final other = mark == 'x' ? 'o' : 'x';
  for (final m in [mark, other]) {
    for (var i = 0; i < 9; i++) {
      if (board[i] != '-') continue;
      if (winnerOf(placeMark(board, i, m)) == m) return i;
    }
  }
  if (board[4] == '-') return 4;
  for (final i in [0, 2, 6, 8, 1, 3, 5, 7]) {
    if (board[i] == '-') return i;
  }
  return null;
}

class TicTacToeBoard extends StatelessWidget {
  const TicTacToeBoard({
    super.key,
    required this.board,
    required this.myMark,
    required this.interactive,
    required this.onTap,
    required this.mineColor,
    required this.theirsColor,
    required this.onSurface,
  });

  final String board;
  final String myMark;
  final bool interactive;
  final void Function(int index) onTap;
  final Color mineColor;
  final Color theirsColor;
  final Color onSurface;

  @override
  Widget build(BuildContext context) {
    final line = winningLine(board);
    return Container(
      width: 196,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
      ),
      child: GridView.count(
        crossAxisCount: 3,
        shrinkWrap: true,
        childAspectRatio: 1,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
        children: List.generate(9, (i) {
          final mark = board[i];
          final isMine = mark == myMark;
          final highlighted = line.contains(i);
          return GestureDetector(
            onTap: interactive && mark == '-' ? () => onTap(i) : null,
            child: Container(
              decoration: BoxDecoration(
                color: highlighted
                    ? (isMine ? mineColor : theirsColor).withValues(alpha: 0.25)
                    : Colors.black.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(10),
                border: highlighted ? Border.all(color: onSurface.withValues(alpha: 0.35), width: 2) : null,
              ),
              child: Center(
                child: mark == '-'
                    ? (interactive
                        ? Icon(Icons.add, size: 18, color: onSurface.withValues(alpha: 0.25))
                        : const SizedBox.shrink())
                    : Text(
                        mark.toUpperCase(),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: isMine ? mineColor : theirsColor,
                        ),
                      ),
              ),
            ),
          );
        }),
      ),
    );
  }
}


// ---------------------------------------------------------------------------
// Rock, paper, scissors - best of five, both players pick in secret and the
// round resolves when the second pick lands.

const rpsPicks = <String>['rock', 'paper', 'scissors'];

/// What [a] beats.
String rpsBeats(String a) => a == 'rock' ? 'scissors' : (a == 'paper' ? 'rock' : 'paper');

Map<String, dynamic> rpsStart(List<String> players) => <String, dynamic>{
      'players': players,
      'round': 1,
      'scores': {for (final p in players) p: 0},
      'picks': <String, dynamic>{},
      'last': null,
      'winner': null,
    };

/// Applies one pick. Returns the new state; the caller saves it.
Map<String, dynamic> rpsApply(Map<String, dynamic> state, String userId, String pick) {
  if (state['winner'] != null) return state;
  final players = List<String>.from(state['players'] as List);
  if (!players.contains(userId) || !rpsPicks.contains(pick)) return state;
  final picks = Map<String, dynamic>.from((state['picks'] as Map?) ?? const {});
  picks[userId] = pick;
  final next = Map<String, dynamic>.from(state)..['picks'] = picks;
  if (picks.length < players.length) return next;
  final other = players.firstWhere((p) => p != userId);
  final mine = picks[userId] as String;
  final theirs = picks[other] as String;
  final scores = Map<String, dynamic>.from(state['scores'] as Map);
  String result;
  if (mine == theirs) {
    result = 'draw';
  } else if (rpsBeats(mine) == theirs) {
    result = 'win:$userId';
    scores[userId] = (scores[userId] as int) + 1;
  } else {
    result = 'win:$other';
    scores[other] = (scores[other] as int) + 1;
  }
  String? winner;
  for (final p in players) {
    if ((scores[p] as int) >= 3) winner = p;
  }
  return <String, dynamic>{
    ...state,
    'scores': scores,
    'picks': <String, dynamic>{},
    'last': <String, dynamic>{
      'round': state['round'],
      'moves': {userId: mine, other: theirs},
      'result': result,
    },
    'round': (state['round'] as int) + 1,
    'winner': winner,
  };
}


// ---------------------------------------------------------------------------
// Connect Four. Seven columns, six rows, four in a line wins.

const c4Cols = 7;
const c4Rows = 6;
int c4Index(int row, int col) => row * c4Cols + col;

Map<String, dynamic> c4Start(List<String> players) => <String, dynamic>{
      'players': players,
      'board': List<String>.filled(c4Cols * c4Rows, ''),
      'turn': 0,
      'over': false,
      'winner': null,
      'line': <int>[],
    };

/// The four-or-more cells in a line through [index], or null.
List<int>? c4LineAt(List<String> board, int index) {
  if (index < 0 || index >= board.length) return null;
  final mark = board[index];
  if (mark.isEmpty) return null;
  final row = index ~/ c4Cols, col = index % c4Cols;
  const dirs = <List<int>>[[0, 1], [1, 0], [1, 1], [1, -1]];
  for (final d in dirs) {
    final cells = <int>[index];
    for (final sign in <int>[1, -1]) {
      var r = row + d[0] * sign, c = col + d[1] * sign;
      while (r >= 0 && r < c4Rows && c >= 0 && c < c4Cols && board[c4Index(r, c)] == mark) {
        cells.add(c4Index(r, c));
        r += d[0] * sign;
        c += d[1] * sign;
      }
    }
    if (cells.length >= 4) {
      cells.sort();
      return cells;
    }
  }
  return null;
}

Map<String, dynamic> c4Drop(Map<String, dynamic> state, String userId, int col) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  final turn = state['turn'] as int? ?? 0;
  if (players.isEmpty || players[turn % players.length] != userId) return state;
  if (col < 0 || col >= c4Cols) return state;
  final board = List<String>.from((state['board'] as List).cast<String>());
  var placed = -1;
  for (var row = c4Rows - 1; row >= 0; row--) {
    final i = c4Index(row, col);
    if (board[i].isEmpty) {
      board[i] = userId;
      placed = i;
      break;
    }
  }
  if (placed < 0) return state;
  final line = c4LineAt(board, placed);
  final full = board.every((c) => c.isNotEmpty);
  final done = line != null || full;
  return <String, dynamic>{
    ...state,
    'board': board,
    'turn': done ? turn : (turn + 1) % players.length,
    'over': done,
    'winner': line != null ? userId : null,
    'line': line ?? <int>[],
  };
}

// ---------------------------------------------------------------------------
// Dots and Boxes. Four by four boxes. Claim an edge; closing a box scores it
// and gives the same player another turn.

const dbBoxRows = 4;
const dbBoxCols = 4;
const dbBoxes = dbBoxRows * dbBoxCols;
const dbHCount = (dbBoxRows + 1) * dbBoxCols;
const dbVCount = dbBoxRows * (dbBoxCols + 1);
int dbH(int row, int col) => row * dbBoxCols + col;
int dbV(int row, int col) => row * (dbBoxCols + 1) + col;

Map<String, dynamic> dbStart(List<String> players) => <String, dynamic>{
      'players': players,
      'h': List<bool>.filled(dbHCount, false),
      'v': List<bool>.filled(dbVCount, false),
      'owners': List<String>.filled(dbBoxes, ''),
      'scores': {for (final p in players) p: 0},
      'turn': 0,
      'over': false,
      'winner': null,
    };

/// Boxes that this edge just closed (0, 1 or 2 of them).
List<int> dbClosedBy(List<bool> h, List<bool> v, int row, int col) {
  final out = <int>[];
  for (final dr in <int>[0, -1]) {
    for (final dc in <int>[0, -1]) {
      final r = row + dr, c = col + dc;
      if (r < 0 || r >= dbBoxRows || c < 0 || c >= dbBoxCols) continue;
      final b = r * dbBoxCols + c;
      if (h[dbH(r, c)] && h[dbH(r + 1, c)] && v[dbV(r, c)] && v[dbV(r, c + 1)]) out.add(b);
    }
  }
  return out;
}

Map<String, dynamic> dbClaim(Map<String, dynamic> state, String userId, String side, int index) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  final turn = state['turn'] as int? ?? 0;
  if (players.isEmpty || players[turn % players.length] != userId) return state;
  final h = List<bool>.from((state['h'] as List).cast<bool>());
  final v = List<bool>.from((state['v'] as List).cast<bool>());
  final owners = List<String>.from((state['owners'] as List).cast<String>());
  final scores = Map<String, dynamic>.from(state['scores'] as Map);
  var row = 0, col = 0;
  if (side == 'h') {
    if (index < 0 || index >= dbHCount || h[index]) return state;
    h[index] = true;
    row = index ~/ dbBoxCols;
    col = index % dbBoxCols;
  } else if (side == 'v') {
    if (index < 0 || index >= dbVCount || v[index]) return state;
    v[index] = true;
    row = index ~/ (dbBoxCols + 1);
    col = index % (dbBoxCols + 1);
  } else {
    return state;
  }
  final closed = dbClosedBy(h, v, row, col);
  for (final b in closed) {
    if (owners[b].isEmpty) {
      owners[b] = userId;
      scores[userId] = (scores[userId] as int) + 1;
    }
  }
  final over = owners.every((o) => o.isNotEmpty);
  String? winner;
  if (over) {
    var best = -1;
    for (final p in players) {
      final sc = scores[p] as int;
      if (sc > best) {
        best = sc;
        winner = p;
      } else if (sc == best) {
        winner = null;
      }
    }
  }
  return <String, dynamic>{
    ...state,
    'h': h,
    'v': v,
    'owners': owners,
    'scores': scores,
    'turn': over || closed.isNotEmpty ? turn : (turn + 1) % players.length,
    'over': over,
    'winner': winner,
  };
}

/// The games the chat can start. One entry per game, in the order the sheet
/// shows them.
class GameKind {
  const GameKind(this.kind, this.label, this.icon);
  final String kind;
  final String label;
  final IconData icon;
}

const gameKinds = <GameKind>[
  GameKind('rps', 'rps', Icons.back_hand_outlined),
  GameKind('memory', 'memoryMatch', Icons.grid_view_rounded),
  GameKind('xo', 'ticTacToe', Icons.grid_on_rounded),
  GameKind('word', 'wordGuess', Icons.abc_rounded),
  GameKind('wyr', 'wouldYouRather', Icons.compare_arrows_rounded),
  GameKind('trivia', 'trivia', Icons.quiz_rounded),
  GameKind('draw', 'drawGuess', Icons.brush_rounded),
  GameKind('forbidden', 'forbiddenWord', Icons.block_rounded),
  GameKind('c4', 'connectFour', Icons.view_column_rounded),
  GameKind('db', 'dotsBoxes', Icons.grid_4x4_rounded),
  GameKind('rpsls', 'rpsls', Icons.casino_rounded),
  GameKind('hol', 'hol', Icons.swap_vert_rounded),
  GameKind('wc', 'wordChain', Icons.link_rounded),
  GameKind('eg', 'emojiGuess', Icons.emoji_emotions_outlined),
  GameKind('sr', 'storyRelay', Icons.menu_book_rounded),
  GameKind('tq', 'twentyQuestions', Icons.question_mark_rounded),
];


// ---------------------------------------------------------------------------
// Memory match - six pairs face down, two flips per turn. A pair stays open
// for the player who found it, a miss closes both and passes the turn.

const memoryPairs = 6;

Map<String, dynamic> memoryStart(List<String> players, int seed) {
  final deck = <int>[];
  for (var pair = 0; pair < memoryPairs; pair++) {
    deck..add(pair)..add(pair);
  }
  final rnd = Random(seed);
  for (var i = deck.length - 1; i > 0; i--) {
    final j = rnd.nextInt(i + 1);
    final t = deck[i];
    deck[i] = deck[j];
    deck[j] = t;
  }
  return <String, dynamic>{
    'players': players,
    'deck': deck,
    'open': <int>[],
    'matched': <int>[],
    'scores': {for (final p in players) p: 0},
    'turn': 0,
    'missPending': false,
    'over': false,
    'winner': null,
  };
}

/// Flips one card. Returns the new state, or the same state when the flip is
/// not allowed (not your turn, already open, already matched, game over).
Map<String, dynamic> memoryFlip(Map<String, dynamic> state, String userId, int index) {
  if (state['over'] == true) return state;
  if (state['missPending'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  final turn = state['turn'] as int? ?? 0;
  if (players.isEmpty || players[turn % players.length] != userId) return state;
  final deck = List<int>.from(state['deck'] as List);
  if (index < 0 || index >= deck.length) return state;
  final open = List<int>.from(state['open'] as List);
  final matched = List<int>.from(state['matched'] as List);
  if (matched.contains(index) || open.contains(index)) return state;

  open.add(index);
  if (open.length < 2) {
    return <String, dynamic>{...state, 'open': open};
  }

  final first = open[0];
  final second = open[1];
  final scores = Map<String, dynamic>.from(state['scores'] as Map);
  if (deck[first] == deck[second]) {
    matched..add(first)..add(second);
    scores[userId] = (scores[userId] as int) + 1;
    final done = matched.length == deck.length;
    String? winner;
    if (done) {
      final sorted = players.toList()..sort((a, b) => (scores[b] as int).compareTo(scores[a] as int));
      final best = scores[sorted.first] as int;
      final tied = players.where((p) => (scores[p] as int) == best).length;
      winner = tied == 1 ? sorted.first : null;
    }
    return <String, dynamic>{
      ...state,
      'open': <int>[],
      'matched': matched,
      'scores': scores,
      'over': done,
      'winner': winner,
    };
  }

  // Miss: keep both cards face up for a moment, hold the turn, and let the
  // player who flipped settle it with memorySettle.
  return <String, dynamic>{
    ...state,
    'open': open,
    'missPending': true,
  };
}

/// Closes a missed pair and passes the turn.
Map<String, dynamic> memorySettle(Map<String, dynamic> state) {
  if (state['missPending'] != true) return state;
  final players = List<String>.from(state['players'] as List);
  final turn = state['turn'] as int? ?? 0;
  return <String, dynamic>{
    ...state,
    'open': <int>[],
    'missPending': false,
    'turn': players.isEmpty ? 0 : (turn + 1) % players.length,
  };
}


// ---------------------------------------------------------------------------
// Tic-tac-toe on the live engine. The first player is x, the second is o, and
// a finished board records the winner's user id, or null for a draw.

Map<String, dynamic> tttStart(List<String> players) {
  return <String, dynamic>{
    'players': players,
    'board': emptyBoard(),
    'marks': {
      if (players.isNotEmpty) players[0]: 'x',
      if (players.length > 1) players[1]: 'o',
    },
    'turn': 0,
    'over': false,
    'winner': null,
    'line': <int>[],
  };
}

Map<String, dynamic> tttPlay(Map<String, dynamic> state, String userId, int index) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  final turn = state['turn'] as int? ?? 0;
  if (players.isEmpty || players[turn % players.length] != userId) return state;
  final board = state['board'] as String? ?? emptyBoard();
  if (index < 0 || index >= 9 || board[index] != '-') return state;
  final marks = Map<String, dynamic>.from(state['marks'] as Map);
  final mark = marks[userId] as String? ?? 'x';
  final next = placeMark(board, index, mark);
  final won = winnerOf(next);
  final done = won != null || isFull(next);
  String? winner;
  if (won != null) {
    winner = players.firstWhere((p) => marks[p] == won, orElse: () => '');
  }
  return <String, dynamic>{
    ...state,
    'board': next,
    'turn': done ? turn : (turn + 1) % players.length,
    'over': done,
    'winner': winner,
    'line': won != null ? winningLine(next) : <int>[],
  };
}


// ---------------------------------------------------------------------------
// Word guessing. One player knows the word, the other guesses letters. Six
// wrong letters and the picker wins; the word open and the guesser wins.

const wordBank = <String>[
  'مدرسة', 'قهوة', 'شمس', 'كتاب', 'بحر', 'صديق', 'لعبة', 'قمر',
  'باب', 'سماء', 'حاسوب', 'شجرة', 'ملعب', 'عصفور', 'مفتاح', 'سحابة',
];

const wordLetters = <String>[
  'ا', 'ب', 'ت', 'ث', 'ج', 'ح', 'خ', 'د', 'ذ', 'ر', 'ز', 'س', 'ش', 'ص',
  'ض', 'ط', 'ظ', 'ع', 'غ', 'ف', 'ق', 'ك', 'ل', 'م', 'ن', 'ه', 'و', 'ي',
  'ة', 'ء', 'ى', 'أ', 'ئ', 'ؤ', 'إ', 'آ',
];

Map<String, dynamic> wordStart(List<String> players, int seed) {
  final rnd = Random(seed);
  final word = wordBank[rnd.nextInt(wordBank.length)];
  return <String, dynamic>{
    'players': players,
    'word': word,
    'found': <String>[],
    'wrong': <String>[],
    'maxWrong': 6,
    'over': false,
    'winner': null,
  };
}

Map<String, dynamic> wordGuess(Map<String, dynamic> state, String userId, String letter) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (players.length < 2 || players[1] != userId) return state;
  final word = state['word'] as String? ?? '';
  final found = List<String>.from((state['found'] as List?) ?? const []);
  final wrong = List<String>.from((state['wrong'] as List?) ?? const []);
  if (found.contains(letter) || wrong.contains(letter)) return state;
  if (word.contains(letter)) {
    found.add(letter);
    final done = word.split('').every((c) => c == ' ' || found.contains(c));
    return <String, dynamic>{
      ...state,
      'found': found,
      'over': done,
      'winner': done ? userId : null,
      'reveal': done ? word : null,
    };
  }
  wrong.add(letter);
  final lost = wrong.length >= (state['maxWrong'] as int? ?? 6);
  return <String, dynamic>{
    ...state,
    'wrong': wrong,
    'over': lost,
    'winner': lost ? players[0] : null,
    'reveal': lost ? word : null,
  };
}


// ---------------------------------------------------------------------------
// Would you rather. Both players pick a side of the same question. When they
// agree on a question they both score; after the last question the higher
// score wins, and a tie is a tie.

const wyrQuestions = <List<String>>[
  ['قهوة', 'شاي'],
  ['بحر', 'جبل'],
  ['فطار', 'عشا'],
  ['ليل', 'نهار'],
  ['كتاب', 'فيلم'],
  ['قعدة البيت', 'خروجة'],
];

Map<String, dynamic> wyrStart(List<String> players) {
  return <String, dynamic>{
    'players': players,
    'index': 0,
    'votes': <String, String>{},
    'scores': {for (final p in players) p: 0},
    'last': null,
    'over': false,
    'winner': null,
  };
}

Map<String, dynamic> wyrVote(Map<String, dynamic> state, String userId, String choice) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (!players.contains(userId)) return state;
  final votes = Map<String, dynamic>.from((state['votes'] as Map?) ?? const {});
  if (votes.containsKey(userId)) return state;
  votes[userId] = choice;
  if (votes.length < players.length) {
    return <String, dynamic>{...state, 'votes': votes};
  }
  final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
  final agree = players.every((p) => votes[p] == votes[players.first]);
  if (agree) {
    for (final p in players) {
      scores[p] = ((scores[p] as int?) ?? 0) + 1;
    }
  }
  final index = (state['index'] as int? ?? 0) + 1;
  final done = index >= wyrQuestions.length;
  String? winner;
  if (done && players.isNotEmpty) {
    final sorted = players.toList()..sort((a, b) => ((scores[b] as int?) ?? 0).compareTo((scores[a] as int?) ?? 0));
    final best = (scores[sorted.first] as int?) ?? 0;
    final tied = players.where((p) => ((scores[p] as int?) ?? 0) == best).length;
    winner = tied == 1 ? sorted.first : null;
  }
  return <String, dynamic>{
    ...state,
    'votes': <String, dynamic>{},
    'scores': scores,
    'index': index,
    'last': {'agree': agree, 'votes': votes},
    'over': done,
    'winner': winner,
  };
}


// ---------------------------------------------------------------------------
// Turn-based trivia. Players take turns, one question each, four options, a
// right answer scores a point, and the higher score at the end wins.

class TriviaQ {
  const TriviaQ(this.q, this.options, this.answer);
  final String q;
  final List<String> options;
  final int answer;
}

const triviaBank = <TriviaQ>[
  TriviaQ('أكبر كوكب في المجموعة الشمسية؟', ['المشتري', 'زحل', 'الأرض', 'نبتون'], 0),
  TriviaQ('عاصمة مصر؟', ['الإسكندرية', 'القاهرة', 'أسوان', 'طنطا'], 1),
  TriviaQ('كم عدد أيام السنة الميلادية؟', ['364', '365', '366', '360'], 1),
  TriviaQ('أي حيوان يُعرف بسفينة الصحراء؟', ['الحصان', 'الجمل', 'الفيل', 'الأسد'], 1),
  TriviaQ('ما أطول نهر في العالم؟', ['النيل', 'الأمازون', 'المسيسيبي', 'الدانوب'], 0),
  TriviaQ('كم عدد قارات العالم؟', ['5', '6', '7', '8'], 2),
];

Map<String, dynamic> triviaStart(List<String> players) {
  return <String, dynamic>{
    'players': players,
    'index': 0,
    'turn': 0,
    'scores': {for (final p in players) p: 0},
    'last': null,
    'over': false,
    'winner': null,
  };
}

Map<String, dynamic> triviaAnswer(Map<String, dynamic> state, String userId, int choice) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  final turn = state['turn'] as int? ?? 0;
  if (players.isEmpty || players[turn % players.length] != userId) return state;
  final index = state['index'] as int? ?? 0;
  if (index >= triviaBank.length) return state;
  final q = triviaBank[index];
  if (choice < 0 || choice >= q.options.length) return state;
  final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
  final correct = choice == q.answer;
  if (correct) scores[userId] = ((scores[userId] as int?) ?? 0) + 1;
  final next = index + 1;
  final done = next >= triviaBank.length;
  String? winner;
  if (done && players.isNotEmpty) {
    final sorted = players.toList()..sort((a, b) => ((scores[b] as int?) ?? 0).compareTo((scores[a] as int?) ?? 0));
    final best = (scores[sorted.first] as int?) ?? 0;
    final tied = players.where((p) => ((scores[p] as int?) ?? 0) == best).length;
    winner = tied == 1 ? sorted.first : null;
  }
  return <String, dynamic>{
    ...state,
    'index': next,
    'turn': done ? turn : (turn + 1) % players.length,
    'scores': scores,
    'last': {'choice': choice, 'correct': correct, 'answer': q.answer, 'by': userId},
    'over': done,
    'winner': winner,
  };
}


// ---------------------------------------------------------------------------
// Draw and guess. The first player paints on a small grid, the second picks
// which of four words the picture is. Tapping keeps it usable on a phone.

const drawCells = 144; // 12 x 12
const drawGrid = 12;

const drawPictures = <List<String>>[
  ['شمس', 'قمر', 'بحر', 'جبل'],
  ['بيت', 'باب', 'شجرة', 'عربية'],
  ['قطة', 'كلب', 'عصفور', 'سمكة'],
  ['تفاحة', 'موزة', 'برتقان', 'عنب'],
];

Map<String, dynamic> drawStart(List<String> players, int seed) {
  final rnd = Random(seed);
  final set = drawPictures[rnd.nextInt(drawPictures.length)];
  final options = List<String>.from(set)..shuffle(rnd);
  return <String, dynamic>{
    'players': players,
    'target': set.first,
    'options': options,
    'answer': options.indexOf(set.first),
    'cells': List<int>.filled(drawCells, 0),
    'guess': null,
    'over': false,
    'winner': null,
  };
}

Map<String, dynamic> drawPaint(Map<String, dynamic> state, String userId, int index, int colour) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (players.isEmpty || players[0] != userId) return state;
  if (index < 0 || index >= drawCells) return state;
  final cells = List<int>.from(state['cells'] as List);
  if (cells[index] == colour) return state;
  cells[index] = colour;
  return <String, dynamic>{...state, 'cells': cells};
}

Map<String, dynamic> drawGuess(Map<String, dynamic> state, String userId, int choice) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (players.length < 2 || players[1] != userId) return state;
  final options = List<String>.from(state['options'] as List);
  if (choice < 0 || choice >= options.length) return state;
  final correct = choice == (state['answer'] as int? ?? -1);
  return <String, dynamic>{
    ...state,
    'guess': choice,
    'over': true,
    'winner': correct ? userId : players[0],
    'reveal': state['target'] ?? state['reveal'],
  };
}


// ---------------------------------------------------------------------------
// Forbidden word, tap only. One player sees the secret word and picks three
// clues from a list, the other picks which of six words it is. One of the six
// is the forbidden word: pick it and you lose.

class ForbiddenSet {
  const ForbiddenSet(this.target, this.options, this.forbidden, this.clues);
  final String target;
  final List<String> options;
  final String forbidden;
  final List<String> clues;
}

const forbiddenSets = <ForbiddenSet>[
  ForbiddenSet('شمس', ['شمس', 'قمر', 'نجم', 'سحابة', 'مصباح', 'نار'], 'نار',
      ['نور', 'سما', 'حرارة', 'صيف', 'أصفر', 'فجر', 'ضوء', 'شروق']),
  ForbiddenSet('بحر', ['بحر', 'نهر', 'مسبح', 'مطر', 'سفينة', 'ملح'], 'ملح',
      ['موج', 'أزرق', 'سمك', 'رمل', 'غرق', 'مياه', 'مركب', 'شاطئ']),
  ForbiddenSet('قطة', ['قطة', 'كلب', 'فأر', 'أسد', 'أرنب', 'عصفور'], 'كلب',
      ['مواء', 'فراء', 'ذيل', 'مخالب', 'بيت', 'حليب', 'ناعم', 'عين']),
];

Map<String, dynamic> forbiddenStart(List<String> players, int seed) {
  final rnd = Random(seed);
  final set = forbiddenSets[rnd.nextInt(forbiddenSets.length)];
  final options = List<String>.from(set.options)..shuffle(rnd);
  final clues = List<String>.from(set.clues)..shuffle(rnd);
  return <String, dynamic>{
    'players': players,
    'target': set.target,
    'options': options,
    'forbidden': set.forbidden,
    'clues': clues,
    'picked': <String>[],
    'guess': null,
    'over': false,
    'winner': null,
  };
}

Map<String, dynamic> forbiddenClue(Map<String, dynamic> state, String userId, String clue) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (players.isEmpty || players[0] != userId) return state;
  final picked = List<String>.from((state['picked'] as List?) ?? const []);
  final clues = List<String>.from((state['clues'] as List?) ?? const []);
  if (!clues.contains(clue) || picked.contains(clue) || picked.length >= 3) return state;
  picked.add(clue);
  return <String, dynamic>{...state, 'picked': picked};
}

Map<String, dynamic> forbiddenGuess(Map<String, dynamic> state, String userId, int choice) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (players.length < 2 || players[1] != userId) return state;
  if (((state['picked'] as List?) ?? const []).length < 3) return state;
  final options = List<String>.from(state['options'] as List);
  if (choice < 0 || choice >= options.length) return state;
  final pickedWord = options[choice];
  final correct = pickedWord == state['target'];
  return <String, dynamic>{
    ...state,
    'guess': choice,
    'over': true,
    'hitForbidden': pickedWord == state['forbidden'],
    'winner': correct ? userId : players[0],
    'reveal': state['target'] ?? state['reveal'],
  };
}



// ---------------------------------------------------------------------------
// Rock, paper, scissors, lizard, Spock. Five moves, so each one beats two.

const rpslsPicks = <String>['rock', 'paper', 'scissors', 'lizard', 'spock'];

const rpslsWins = <String, List<String>>{
  'rock': ['scissors', 'lizard'],
  'paper': ['rock', 'spock'],
  'scissors': ['paper', 'lizard'],
  'lizard': ['spock', 'paper'],
  'spock': ['scissors', 'rock'],
};

bool rpslsBeats(String a, String b) => (rpslsWins[a] ?? const <String>[]).contains(b);

Map<String, dynamic> rpslsStart(List<String> players) => <String, dynamic>{
      'players': players,
      'round': 1,
      'scores': {for (final p in players) p: 0},
      'picks': <String, dynamic>{},
      'last': null,
      'winner': null,
    };

/// Applies one pick. First to three rounds wins.
Map<String, dynamic> rpslsApply(Map<String, dynamic> state, String userId, String pick) {
  if (state['winner'] != null) return state;
  final players = List<String>.from(state['players'] as List);
  if (!players.contains(userId) || !rpslsPicks.contains(pick)) return state;
  final picks = Map<String, dynamic>.from((state['picks'] as Map?) ?? const {});
  picks[userId] = pick;
  if (picks.length < players.length) {
    return Map<String, dynamic>.from(state)..['picks'] = picks;
  }
  final other = players.firstWhere((p) => p != userId);
  final mine = picks[userId] as String;
  final theirs = picks[other] as String;
  final scores = Map<String, dynamic>.from(state['scores'] as Map);
  String result;
  if (mine == theirs) {
    result = 'draw';
  } else if (rpslsBeats(mine, theirs)) {
    result = 'win:$userId';
    scores[userId] = (scores[userId] as int) + 1;
  } else {
    result = 'win:$other';
    scores[other] = (scores[other] as int) + 1;
  }
  String? winner;
  for (final p in players) {
    if ((scores[p] as int) >= 3) winner = p;
  }
  return <String, dynamic>{
    ...state,
    'scores': scores,
    'picks': <String, dynamic>{},
    'last': <String, dynamic>{
      'round': state['round'],
      'moves': {userId: mine, other: theirs},
      'result': result,
    },
    'round': (state['round'] as int) + 1,
    'winner': winner,
  };
}


// ---------------------------------------------------------------------------
// Higher or lower. Both players guess about the next card at the same time.
// The next card is a secret until both guesses are in.

const holTarget = 5;

/// Deterministic next card, 1 to 9, so a game can be replayed from its seed.
int holNextCard(int current, int round) => 1 + ((current * 7 + round * 5) % 9);

Map<String, dynamic> holStart(List<String> players, int seed) {
  final current = 1 + (seed.abs() % 9);
  return <String, dynamic>{
    'players': players,
    'round': 1,
    'scores': {for (final p in players) p: 0},
    'current': current,
    'next': holNextCard(current, 1),
    'guesses': <String, dynamic>{},
    'last': null,
    'winner': null,
  };
}

Map<String, dynamic> holGuess(Map<String, dynamic> state, String userId, String guess) {
  if (state['winner'] != null) return state;
  final players = List<String>.from(state['players'] as List);
  if (!players.contains(userId)) return state;
  if (guess != 'higher' && guess != 'lower') return state;
  final guesses = Map<String, dynamic>.from((state['guesses'] as Map?) ?? const {});
  if (guesses.containsKey(userId)) return state;
  guesses[userId] = guess;
  if (guesses.length < players.length) {
    return Map<String, dynamic>.from(state)..['guesses'] = guesses;
  }
  final current = state['current'] as int;
  final next = state['next'] as int;
  final outcome = next == current ? 'same' : (next > current ? 'higher' : 'lower');
  final scores = Map<String, dynamic>.from(state['scores'] as Map);
  if (outcome != 'same') {
    for (final p in players) {
      if (guesses[p] == outcome) scores[p] = (scores[p] as int) + 1;
    }
  }
  String? winner;
  for (final p in players) {
    if ((scores[p] as int) >= holTarget) winner = p;
  }
  final round = (state['round'] as int) + 1;
  return <String, dynamic>{
    ...state,
    'scores': scores,
    'current': next,
    'next': holNextCard(next, round),
    'guesses': <String, dynamic>{},
    'round': round,
    'last': <String, dynamic>{
      'round': state['round'],
      'cards': <int>[current, next],
      'outcome': outcome,
      'guesses': guesses,
    },
    'winner': winner,
  };
}



// ---------------------------------------------------------------------------
// Word chain. Each player types a word that starts with the last letter of the
// word before it, and no word may be used twice. A wrong word ends the game.

const wcMarks = <String>['\u064B', '\u064C', '\u064D', '\u064E', '\u064F', '\u0650', '\u0651', '\u0652', '\u0640'];

/// Lower-cases and folds Arabic variants so a chain does not break on spelling.
String wcNormalize(String word) {
  var s = word.trim();
  for (final m in wcMarks) {
    s = s.replaceAll(m, '');
  }
  return s
      .replaceAll('أ', 'ا')
      .replaceAll('إ', 'ا')
      .replaceAll('آ', 'ا')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي')
      .replaceAll('ء', 'ا')
      .replaceAll('ى', 'ي')
      .replaceAll('ة', 'ه');
}

/// Letters an Arabic word can begin with. A bare hamza never starts a word, and
/// the folding above turns it into alef, so a chain can always continue.
const wcStartLetters = 'ابتثجحخدذرزسشصضطظعغفقكلمنهوي';

bool wcCanContinue(String need) => need.isNotEmpty && wcStartLetters.contains(need);

String wcFirst(String word) => wcNormalize(word).isEmpty ? '' : wcNormalize(word)[0];
String wcLast(String word) => wcNormalize(word).isEmpty ? '' : wcNormalize(word)[wcNormalize(word).length - 1];

Map<String, dynamic> wcStart(List<String> players, String seedWord) => <String, dynamic>{
      'players': players,
      'turn': 0,
      'chain': <String>[seedWord],
      'used': <String>[wcNormalize(seedWord)],
      'need': wcLast(seedWord),
      'last': null,
      'loser': null,
      'over': !wcCanContinue(wcLast(seedWord)),
      'reason': wcCanContinue(wcLast(seedWord)) ? null : 'stuck',
    };

Map<String, dynamic> wcPlay(Map<String, dynamic> state, String userId, String word) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (state['turn'] != players.indexOf(userId)) return state;
  final w = wcNormalize(word);
  if (w.length < 2) return state;
  final used = List<String>.from(state['used'] as List);
  final chain = List<String>.from(state['chain'] as List);
  final need = state['need'] as String;
  if (used.contains(w) || wcFirst(w) != need) {
    return <String, dynamic>{
      ...state,
      'over': true,
      'loser': userId,
      'last': <String, dynamic>{'word': word.trim(), 'by': userId, 'ok': false},
    };
  }
  used.add(w);
  chain.add(word.trim());
  final next = wcLast(w);
  final stuck = !wcCanContinue(next);
  return <String, dynamic>{
    ...state,
    'chain': chain,
    'used': used,
    'need': next,
    'turn': stuck ? (state['turn'] as int) : ((state['turn'] as int) + 1) % players.length,
    'last': <String, dynamic>{'word': word.trim(), 'by': userId, 'ok': true},
    'over': stuck,
    if (stuck) 'reason': 'stuck',
  };
}


// ---------------------------------------------------------------------------
// Emoji guess. One card of emoji is on screen; everyone types the word it
// stands for. The answer never leaves the private half of the state.

const egBank = <List<String>>[
  <String>['🍎', 'تفاحة'],
  <String>['🚗', 'عربية'],
  <String>['🌙', 'قمر'],
  <String>['🐟', 'سمكة'],
  <String>['☕', 'قهوة'],
  <String>['📱', 'موبايل'],
  <String>['🌞', 'شمس'],
  <String>['🐘', 'فيل'],
];

const egTarget = 3;

Map<String, dynamic> egStart(List<String> players, int seed) {
  final card = egBank[seed.abs() % egBank.length];
  return <String, dynamic>{
    'players': players,
    'round': 1,
    'scores': {for (final p in players) p: 0},
    'clue': card[0],
    'answer': card[1],
    'guesses': <String, dynamic>{},
    'last': null,
    'winner': null,
  };
}

Map<String, dynamic> egGuess(Map<String, dynamic> state, String userId, String guess) {
  if (state['winner'] != null) return state;
  final players = List<String>.from(state['players'] as List);
  if (!players.contains(userId)) return state;
  final guesses = Map<String, dynamic>.from((state['guesses'] as Map?) ?? const {});
  if (guesses.containsKey(userId)) return state;
  if (guess.trim().isEmpty) return state;
  guesses[userId] = guess.trim();
  if (guesses.length < players.length) {
    return Map<String, dynamic>.from(state)..['guesses'] = guesses;
  }
  final answer = wcNormalize(state['answer'] as String);
  final scores = Map<String, dynamic>.from(state['scores'] as Map);
  for (final p in players) {
    if (wcNormalize(guesses[p] as String) == answer) {
      scores[p] = (scores[p] as int) + 1;
    }
  }
  String? winner;
  for (final p in players) {
    if ((scores[p] as int) >= egTarget) winner = p;
  }
  final round = (state['round'] as int) + 1;
  final card = egBank[(round * 7 + 3) % egBank.length];
  return <String, dynamic>{
    ...state,
    'scores': scores,
    'clue': card[0],
    'answer': card[1],
    'guesses': <String, dynamic>{},
    'round': round,
    'last': <String, dynamic>{
      'round': state['round'],
      'clue': state['clue'],
      'answer': state['answer'],
      'guesses': guesses,
    },
    'winner': winner,
  };
}


// ---------------------------------------------------------------------------
// Story relay. Players take turns adding one sentence until the story is long
// enough. There is no loser; the group builds it together.

const srLines = 6;

Map<String, dynamic> srStart(List<String> players) => <String, dynamic>{
      'players': players,
      'turn': 0,
      'lines': <String>[],
      'over': false,
    };

Map<String, dynamic> srAdd(Map<String, dynamic> state, String userId, String line) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (state['turn'] != players.indexOf(userId)) return state;
  final text = line.trim();
  if (text.isEmpty) return state;
  final lines = List<String>.from(state['lines'] as List)..add(text);
  return <String, dynamic>{
    ...state,
    'lines': lines,
    'turn': ((state['turn'] as int) + 1) % players.length,
    'over': lines.length >= srLines,
  };
}



// ---------------------------------------------------------------------------
// Twenty questions. One player holds a secret and answers yes or no; the rest
// ask, one at a time, and may guess at any point. Twenty questions then reveal.

const tqLimit = 20;

Map<String, dynamic> tqStart(List<String> players, String secret) => <String, dynamic>{
      'players': players,
      'answerer': 0,
      'secret': secret,
      'asked': <Map<String, dynamic>>[],
      'guesses': <String, dynamic>{},
      'turn': 1 % players.length,
      'reveal': null,
      'over': false,
      'winner': null,
    };

Map<String, dynamic> tqAsk(Map<String, dynamic> state, String userId, String question) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (players.indexOf(userId) == (state['answerer'] as int)) return state;
  if (state['turn'] != players.indexOf(userId)) return state;
  final text = question.trim();
  if (text.isEmpty) return state;
  final asked = List<Map<String, dynamic>>.from(
      (state['asked'] as List).map((e) => Map<String, dynamic>.from(e as Map)));
  if (asked.isNotEmpty && asked.last['a'] == null) return state;
  asked.add(<String, dynamic>{'by': userId, 'q': text, 'a': null});
  return Map<String, dynamic>.from(state)..['asked'] = asked;
}

Map<String, dynamic> tqAnswer(Map<String, dynamic> state, String userId, String verdict) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  if (players.indexOf(userId) != (state['answerer'] as int)) return state;
  if (verdict != 'yes' && verdict != 'no') return state;
  final asked = List<Map<String, dynamic>>.from(
      (state['asked'] as List).map((e) => Map<String, dynamic>.from(e as Map)));
  if (asked.isEmpty || asked.last['a'] != null) return state;
  asked.last['a'] = verdict;
  final out = Map<String, dynamic>.from(state)..['asked'] = asked;
  if (asked.length >= tqLimit) {
    return <String, dynamic>{
      ...out,
      'over': true,
      'reveal': state['secret'],
      'winner': null,
    };
  }
  var nextTurn = (players.indexOf(asked.last['by'] as String) + 1) % players.length;
  if (nextTurn == (state['answerer'] as int)) {
    nextTurn = (nextTurn + 1) % players.length;
  }
  return <String, dynamic>{
    ...out,
    'turn': nextTurn,
  };
}

Map<String, dynamic> tqGuess(Map<String, dynamic> state, String userId, String guess) {
  if (state['over'] == true) return state;
  final players = List<String>.from(state['players'] as List);
  final idx = players.indexOf(userId);
  if (idx < 0 || idx == (state['answerer'] as int)) return state;
  final text = guess.trim();
  if (text.isEmpty) return state;
  final guesses = Map<String, dynamic>.from((state['guesses'] as Map?) ?? const {});
  if (guesses.containsKey(userId)) return state;
  if (wcNormalize(text) == wcNormalize(state['secret'] as String)) {
    return <String, dynamic>{
      ...state,
      'over': true,
      'winner': userId,
      'reveal': state['secret'],
    };
  }
  guesses[userId] = text;
  return Map<String, dynamic>.from(state)..['guesses'] = guesses;
}


// ---------------------------------------------------------------------------
// Answers stay private. The row both players stream never carries the answer
// to a guessing game; it lives in its own table that only the player who set
// it can read, and the server checks the guess.

const gameSecretKeys = <String>['word', 'target', 'forbidden', 'answer', 'next', 'secret'];

/// The part of a freshly built game state that both players may see.
Map<String, dynamic> publicGameState(Map<String, dynamic> full) =>
    Map<String, dynamic>.from(full)..removeWhere((k, _) => gameSecretKeys.contains(k));

/// The part that goes to the private table: only the setter can read it.
Map<String, dynamic> gameSecretOf(Map<String, dynamic> full) => <String, dynamic>{
      for (final k in gameSecretKeys)
        if (full.containsKey(k)) k: full[k],
    };
