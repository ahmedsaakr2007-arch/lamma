import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/game.dart';

void main() {
  group('connect four', () {
    test('drops land on the lowest free row and turns alternate', () {
      var s = c4Start(['a', 'b']);
      s = c4Drop(s, 'a', 3);
      expect(s['board'][c4Index(c4Rows - 1, 3)], 'a');
      expect(s['turn'], 1);
      s = c4Drop(s, 'b', 3);
      expect(s['board'][c4Index(c4Rows - 2, 3)], 'b');
      expect(s['turn'], 0);
    });

    test('a full column ignores the move', () {
      var s = c4Start(['a', 'b']);
      for (var i = 0; i < c4Rows; i++) {
        s = c4Drop(s, i.isEven ? 'a' : 'b', 0);
      }
      final before = List<String>.from((s['board'] as List).cast<String>());
      s = c4Drop(s, 'a', 0);
      expect(s['board'], before);
    });

    test('four in a column wins and the game stops', () {
      var s = c4Start(['a', 'b']);
      s = c4Drop(s, 'a', 0);
      s = c4Drop(s, 'b', 1);
      s = c4Drop(s, 'a', 0);
      s = c4Drop(s, 'b', 1);
      s = c4Drop(s, 'a', 0);
      s = c4Drop(s, 'b', 1);
      s = c4Drop(s, 'a', 0);
      expect(s['over'], true);
      expect(s['winner'], 'a');
      final after = c4Drop(s, 'b', 2);
      expect(after['board'], s['board']);
    });

    test('a diagonal wins', () {
      var s = c4Start(['a', 'b']);
      s = c4Drop(s, 'a', 0);
      s = c4Drop(s, 'b', 1);
      s = c4Drop(s, 'a', 1);
      s = c4Drop(s, 'b', 2);
      s = c4Drop(s, 'a', 2);
      s = c4Drop(s, 'b', 3);
      s = c4Drop(s, 'a', 2);
      s = c4Drop(s, 'b', 3);
      s = c4Drop(s, 'a', 3);
      s = c4Drop(s, 'b', 6);
      s = c4Drop(s, 'a', 3);
      expect(s['over'], true);
      expect(s['winner'], 'a');
      expect((s['line'] as List).length, 4);
    });

    test('the wrong player cannot move', () {
      final s = c4Start(['a', 'b']);
      expect(c4Drop(s, 'b', 0)['board'], s['board']);
    });
  });

  group('dots and boxes', () {
    test('claiming an edge alternates the turn', () {
      var s = dbStart(['a', 'b']);
      s = dbClaim(s, 'a', 'h', dbH(0, 0));
      expect(s['h'][dbH(0, 0)], true);
      expect(s['turn'], 1);
      expect(dbClaim(s, 'a', 'v', dbV(0, 0))['turn'], 1);
    });

    test('an edge cannot be claimed twice', () {
      var s = dbStart(['a', 'b']);
      s = dbClaim(s, 'a', 'h', dbH(1, 1));
      final before = List<bool>.from((s['h'] as List).cast<bool>());
      s = dbClaim(s, 'b', 'h', dbH(1, 1));
      expect(s['h'], before);
      expect(s['turn'], 1);
    });

    test('closing a box scores it and keeps the turn', () {
      var s = dbStart(['a', 'b']);
      s = dbClaim(s, 'a', 'h', dbH(0, 0));
      s = dbClaim(s, 'b', 'h', dbH(1, 0));
      s = dbClaim(s, 'a', 'v', dbV(0, 0));
      s = dbClaim(s, 'b', 'h', dbH(0, 5));
      s = dbClaim(s, 'a', 'v', dbV(0, 1));
      expect(s['owners'][0], 'a');
      expect(s['scores']['a'], 1);
      expect(s['turn'], 0);
    });

    test('the game ends when every box is owned', () {
      var s = dbStart(['a', 'b']);
      var turn = 'a';
      for (var r = 0; r < dbBoxRows; r++) {
        for (var c = 0; c < dbBoxCols; c++) {
          for (final e in [['h', dbH(r, c)], ['h', dbH(r + 1, c)], ['v', dbV(r, c)], ['v', dbV(r, c + 1)]]) {
            if (s['over'] == true) break;
            s = dbClaim(s, turn, e[0] as String, e[1] as int);
            turn = s['turn'] == 0 ? 'a' : 'b';
          }
        }
      }
      expect(s['over'], true);
      expect((s['owners'] as List).every((o) => (o as String).isNotEmpty), true);
    });
  });

  group('rps lizard spock', () {
    test('the two new moves beat what they should', () {
      expect(rpslsBeats('spock', 'scissors'), true);
      expect(rpslsBeats('spock', 'rock'), true);
      expect(rpslsBeats('lizard', 'spock'), true);
      expect(rpslsBeats('lizard', 'paper'), true);
      expect(rpslsBeats('rock', 'lizard'), true);
      expect(rpslsBeats('scissors', 'lizard'), true);
      expect(rpslsBeats('rock', 'paper'), false);
    });

    test('a pick outside the five is ignored', () {
      final s = rpslsStart(['a', 'b']);
      expect(rpslsApply(s, 'a', 'banana')['picks'], isEmpty);
      expect(rpslsApply(s, 'zz', 'rock')['picks'], isEmpty);
    });

    test('both picks resolve and three wins ends the game', () {
      var s = rpslsStart(['a', 'b']);
      for (var i = 0; i < 3; i++) {
        s = rpslsApply(s, 'a', 'spock');
        s = rpslsApply(s, 'b', 'scissors');
      }
      expect(s['scores']['a'], 3);
      expect(s['winner'], 'a');
      final after = rpslsApply(s, 'b', 'rock');
      expect(after['round'], s['round']);
    });
  });

  group('higher or lower', () {
    test('one guess waits for the other and a repeat is ignored', () {
      final s = holStart(['a', 'b'], 3);
      final one = holGuess(s, 'a', 'higher');
      expect(one['guesses']['a'], 'higher');
      expect(one['round'], 1);
      final again = holGuess(one, 'a', 'lower');
      expect(again['guesses']['a'], 'higher');
      expect(holGuess(s, 'a', 'sideways')['guesses'], isEmpty);
    });

    test('correct guesses score and the cards move on', () {
      final s = holStart(['a', 'b'], 3);
      final current = s['current'] as int;
      final next = s['next'] as int;
      final right = next > current ? 'higher' : (next < current ? 'lower' : 'same');
      var g = holGuess(s, 'a', right == 'lower' ? 'lower' : 'higher');
      g = holGuess(g, 'b', right == 'lower' ? 'higher' : 'lower');
      expect(g['current'], next);
      if (right == 'same') {
        expect(g['scores']['a'], 0);
        expect(g['scores']['b'], 0);
      } else {
        expect(g['scores'][right == 'higher' ? 'a' : 'b'], 1);
        expect(g['scores'][right == 'higher' ? 'b' : 'a'], 0);
      }
      expect(g['round'], 2);
    });

    test('five right rounds win and stop the game', () {
      var s = holStart(['a', 'b'], 3);
      var guard = 0;
      while (s['winner'] == null && guard < 40) {
        final current = s['current'] as int;
        final next = s['next'] as int;
        final right = next > current ? 'higher' : 'lower';
        s = holGuess(s, 'a', right);
        s = holGuess(s, 'b', right == 'higher' ? 'lower' : 'higher');
        guard++;
      }
      expect(s['winner'], 'a');
      expect(s['scores']['a'], 5);
      final after = holGuess(s, 'b', 'higher');
      expect(after['round'], s['round']);
    });
  });

  group('word chain', () {
    test('a word must start with the last letter and turns alternate', () {
      var s = wcStart(['a', 'b'], 'قمر');
      expect(s['need'], 'ر');
      s = wcPlay(s, 'b', 'رمان');
      expect(s['chain'].length, 1);
      s = wcPlay(s, 'a', 'رمل');
      expect(s['chain'], ['قمر', 'رمل']);
      expect(s['need'], 'ل');
      expect(s['turn'], 1);
    });

    test('a wrong letter ends the game and names the loser', () {
      final s = wcStart(['a', 'b'], 'قمر');
      final bad = wcPlay(s, 'a', 'شمس');
      expect(bad['over'], true);
      expect(bad['loser'], 'a');
      expect(bad['chain'], ['قمر']);
    });

    test('a repeated word loses, and ta marbuta folds to ha', () {
      var s = wcStart(['a', 'b'], 'وردة');
      expect(s['need'], 'ه');
      s = wcPlay(s, 'a', 'هدهد');
      expect(s['over'], false);
      final again = wcPlay(s, 'b', 'هدهد');
      expect(again['over'], true);
      expect(wcNormalize('وردة'), wcNormalize('ورده'));
    });
  });

  group('emoji guess', () {
    test('one guess waits for the others and a repeat is ignored', () {
      final s = egStart(['a', 'b'], 0);
      final one = egGuess(s, 'a', 'تفاحة');
      expect(one['guesses']['a'], 'تفاحة');
      expect(one['round'], 1);
      expect(egGuess(one, 'a', 'قمر')['guesses']['a'], 'تفاحة');
    });

    test('a right answer scores and the card changes', () {
      var s = egStart(['a', 'b'], 0);
      final clue = s['clue'];
      s = egGuess(s, 'a', 'تفاحه');
      s = egGuess(s, 'b', 'موز');
      expect(s['scores']['a'], 1);
      expect(s['scores']['b'], 0);
      expect(s['round'], 2);
      expect(s['clue'], isNot(clue));
    });

    test('three right answers win and stop the game', () {
      var s = egStart(['a', 'b'], 0);
      var guard = 0;
      while (s['winner'] == null && guard < 10) {
        final answer = s['answer'] as String;
        s = egGuess(s, 'a', answer);
        s = egGuess(s, 'b', 'غلط');
        guard++;
      }
      expect(s['winner'], 'a');
      expect(s['scores']['a'], 3);
      final after = egGuess(s, 'b', 'تفاحة');
      expect(after['round'], s['round']);
    });
  });

  group('story relay', () {
    test('turns alternate and an empty line is ignored', () {
      var s = srStart(['a', 'b']);
      expect(srAdd(s, 'b', 'كان في يوم')['lines'], isEmpty);
      s = srAdd(s, 'a', 'كان في يوم');
      expect(s['lines'], ['كان في يوم']);
      expect(s['turn'], 1);
      expect(srAdd(s, 'a', 'تاني')['lines'].length, 1);
    });

    test('the story closes after six sentences', () {
      var s = srStart(['a', 'b']);
      for (var i = 0; i < srLines; i++) {
        s = srAdd(s, i.isEven ? 'a' : 'b', 'جملة رقم $i');
      }
      expect(s['over'], true);
      expect(s['lines'].length, srLines);
      expect(srAdd(s, 'a', 'زيادة')['lines'].length, srLines);
    });
  });

  group('twenty questions', () {
    test('only the player whose turn it is asks, and the answerer does not', () {
      var s = tqStart(['a', 'b', 'c'], 'فيل');
      expect(tqAsk(s, 'c', 'حيوان؟')['asked'], isEmpty);
      expect(tqAsk(s, 'a', 'حيوان؟')['asked'], isEmpty);
      s = tqAsk(s, 'b', 'حيوان؟');
      expect((s['asked'] as List).length, 1);
      expect(tqAsk(s, 'b', 'طاير؟')['asked'].length, 1);
    });

    test('an answer moves the turn on, and only the answerer may answer', () {
      var s = tqStart(['a', 'b', 'c'], 'فيل');
      s = tqAsk(s, 'b', 'حيوان؟');
      expect(tqAnswer(s, 'b', 'yes')['asked'][0]['a'], null);
      s = tqAnswer(s, 'a', 'yes');
      expect(s['asked'][0]['a'], 'yes');
      expect(s['turn'], 2);
    });

    test('a wrong guess is kept and the game goes on', () {
      var s = tqStart(['a', 'b'], 'فيل');
      s = tqGuess(s, 'b', 'جمل');
      expect(s['over'], false);
      expect(s['guesses']['b'], 'جمل');
      expect(tqGuess(s, 'b', 'فيل')['winner'], null);
    });

    test('a right guess wins and reveals the secret', () {
      var s = tqStart(['a', 'b'], 'فيل');
      s = tqGuess(s, 'b', 'فيل');
      expect(s['over'], true);
      expect(s['winner'], 'b');
      expect(s['reveal'], 'فيل');
    });

    test('twenty questions reveal without a winner', () {
      var s = tqStart(['a', 'b'], 'فيل');
      for (var i = 0; i < tqLimit; i++) {
        s = tqAsk(s, 'b', 'سؤال $i');
        s = tqAnswer(s, 'a', 'no');
      }
      expect(s['over'], true);
      expect(s['winner'], null);
      expect(s['reveal'], 'فيل');
    });
  });
}
