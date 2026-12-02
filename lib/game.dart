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
