import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/api.dart';
import 'package:lamma/game.dart';
import 'package:lamma/i18n.dart';

void main() {
  group('phone numbers', () {
    test('Egyptian local number becomes E.164', () {
      expect(normalisePhone('01111111111'), '+201111111111');
    });
    test('spaces and dashes are removed', () {
      expect(normalisePhone('+20 111-111 1111'), '+201111111111');
    });
    test('00 prefix becomes +', () {
      expect(normalisePhone('00201222222222'), '+201222222222');
    });
    test('number starting with country code gets a plus', () {
      expect(normalisePhone('201333333333'), '+201333333333');
    });
    test('login email is derived from the number', () {
      expect(emailForPhone('+201111111111'), '201111111111@phone.lamma.app');
    });
  });

  group('tic-tac-toe', () {
    test('empty board has no winner and is not full', () {
      expect(winnerOf(emptyBoard()), isNull);
      expect(isFull(emptyBoard()), isFalse);
    });
    test('placing a mark twice on one square is ignored', () {
      final b = placeMark(emptyBoard(), 4, 'x');
      expect(placeMark(b, 4, 'o'), b);
    });
    test('row win is detected with its line', () {
      expect(winnerOf('xxx-oo---'), 'x');
      expect(winningLine('xxx-oo---'), [0, 1, 2]);
    });
    test('diagonal win is detected', () {
      expect(winnerOf('o-x-ox--o'), 'o');
    });
    test('bot takes a winning move', () {
      expect(botMove('xx-oo----', 'x'), 2);
    });
    test('bot blocks the opponent', () {
      expect(botMove('oo-x-----', 'x'), 2);
    });
    test('full board with no winner is a draw', () {
      const draw = 'xoxxoooxx';
      expect(winnerOf(draw), isNull);
      expect(isFull(draw), isTrue);
    });
  });

  group('strings', () {
    test('Arabic and English both define the app name', () {
      expect(const Strings(true)('app'), isNot('app'));
      expect(const Strings(false)('app'), isNot('app'));
    });
    test('placeholders are filled in', () {
      final text = const Strings(false)('lastSeen', {'when': '5:00 PM'});
      expect(text.contains('5:00 PM'), isTrue);
    });
    test('unknown keys fall back to the key', () {
      expect(const Strings(true)('no_such_key'), 'no_such_key');
    });
  });

  group('rock paper scissors', () {
    final players = ['a', 'b'];

    test('a single pick waits for the other player', () {
      final s = rpsApply(rpsStart(players), 'a', 'rock');
      expect(s['picks'], {'a': 'rock'});
      expect((s['scores'] as Map)['a'], 0);
      expect(s['round'], 1);
    });

    test('rock beats scissors and scores for the picker', () {
      var s = rpsApply(rpsStart(players), 'a', 'rock');
      s = rpsApply(s, 'b', 'scissors');
      expect((s['scores'] as Map)['a'], 1);
      expect((s['scores'] as Map)['b'], 0);
      expect(s['round'], 2);
      expect((s['picks'] as Map).isEmpty, true);
      expect(((s['last'] as Map)['result']), 'win:a');
    });

    test('paper beats rock', () {
      var s = rpsApply(rpsStart(players), 'a', 'rock');
      s = rpsApply(s, 'b', 'paper');
      expect((s['scores'] as Map)['b'], 1);
    });

    test('same pick is a draw and nobody scores', () {
      var s = rpsApply(rpsStart(players), 'a', 'paper');
      s = rpsApply(s, 'b', 'paper');
      expect((s['scores'] as Map)['a'], 0);
      expect((s['scores'] as Map)['b'], 0);
      expect((s['last'] as Map)['result'], 'draw');
      expect(s['round'], 2);
    });

    test('best of five ends at three wins', () {
      var s = rpsStart(players);
      for (var i = 0; i < 3; i++) {
        s = rpsApply(s, 'a', 'rock');
        s = rpsApply(s, 'b', 'scissors');
      }
      expect(s['winner'], 'a');
      final after = rpsApply(s, 'b', 'paper');
      expect(after['winner'], 'a');
      expect((after['scores'] as Map)['b'], 0);
    });

    test('unknown pick and unknown player are ignored', () {
      final start = rpsStart(players);
      expect(rpsApply(start, 'a', 'fire'), same(start));
      expect(rpsApply(start, 'z', 'rock'), same(start));
    });
  });

  group('memory match', () {
    final players = ['a', 'b'];

    test('a fresh deck has six pairs shuffled', () {
      final s = memoryStart(players, 7);
      final deck = List<int>.from(s['deck'] as List);
      expect(deck.length, 12);
      for (var pair = 0; pair < 6; pair++) {
        expect(deck.where((c) => c == pair).length, 2);
      }
      expect(s['turn'], 0);
      expect(s['over'], false);
    });

    test('the wrong player cannot flip', () {
      final start = memoryStart(players, 7);
      expect(memoryFlip(start, 'b', 0), same(start));
    });

    test('a pair scores and keeps the turn', () {
      final s0 = memoryStart(players, 7);
      final deck = List<int>.from(s0['deck'] as List);
      final first = deck.indexOf(deck[0]);
      final second = deck.lastIndexOf(deck[0]);
      var s = memoryFlip(s0, 'a', first);
      s = memoryFlip(s, 'a', second);
      expect((s['scores'] as Map)['a'], 1);
      expect((s['matched'] as List).length, 2);
      expect(s['turn'], 0);
      expect((s['open'] as List).isEmpty, true);
    });

    test('a miss holds both cards, then settles and passes the turn', () {
      final s0 = memoryStart(players, 7);
      final deck = List<int>.from(s0['deck'] as List);
      final i = deck.indexWhere((c) => c != deck[0]);
      var s = memoryFlip(s0, 'a', 0);
      s = memoryFlip(s, 'a', i);
      expect((s['open'] as List).length, 2);
      expect(s['missPending'], true);
      expect((s['scores'] as Map)['a'], 0);
      expect(s['turn'], 0);
      expect(memoryFlip(s, 'b', 5), same(s));
      final settled = memorySettle(s);
      expect((settled['open'] as List).isEmpty, true);
      expect(settled['missPending'], false);
      expect(settled['turn'], 1);
    });

    test('settling a state with no pending miss does nothing', () {
      final s0 = memoryStart(players, 7);
      expect(memorySettle(s0), same(s0));
    });

    test('flipping the same card twice is ignored', () {
      final s0 = memoryStart(players, 7);
      final s1 = memoryFlip(s0, 'a', 0);
      expect(memoryFlip(s1, 'a', 0), same(s1));
    });
  });

  group('tic tac toe live engine', () {
    final players = ['a', 'b'];

    test('x moves first and marks alternate', () {
      var s = tttStart(players);
      s = tttPlay(s, 'a', 0);
      expect((s['board'] as String)[0], 'x');
      expect(s['turn'], 1);
      expect(identical(tttPlay(s, 'a', 1), s), true);
      s = tttPlay(s, 'b', 4);
      expect((s['board'] as String)[4], 'o');
      expect(s['turn'], 0);
    });

    test('a taken square is ignored', () {
      final s = tttPlay(tttStart(players), 'a', 0);
      expect(identical(tttPlay(s, 'b', 0), s), true);
    });

    test('three in a row ends the game with the right winner', () {
      var s = tttStart(players);
      s = tttPlay(s, 'a', 0);
      s = tttPlay(s, 'b', 3);
      s = tttPlay(s, 'a', 1);
      s = tttPlay(s, 'b', 4);
      s = tttPlay(s, 'a', 2);
      expect(s['over'], true);
      expect(s['winner'], 'a');
      expect((s['line'] as List).length, 3);
      expect(identical(tttPlay(s, 'b', 8), s), true);
    });

    test('a full board with no line is a draw', () {
      var s = tttStart(players);
      for (final m in [[0,'a'],[1,'b'],[2,'a'],[4,'b'],[3,'a'],[5,'b'],[7,'a'],[6,'b'],[8,'a']]) {
        s = tttPlay(s, m[1] as String, m[0] as int);
      }
      expect(s['over'], true);
      expect(s['winner'], null);
    });
  });

  group('word guessing', () {
    final players = ['picker', 'guesser'];

    test('a right letter is revealed and a repeat is ignored', () {
      var s = wordStart(players, 3);
      final word = s['word'] as String;
      s = wordGuess(s, 'guesser', word[0]);
      expect((s['found'] as List).contains(word[0]), true);
      expect(identical(wordGuess(s, 'guesser', word[0]), s), true);
    });

    test('the picker cannot guess', () {
      final s = wordStart(players, 3);
      expect(identical(wordGuess(s, 'picker', 'ب'), s), true);
    });

    test('six wrong letters end it for the picker', () {
      var s = wordStart(players, 3);
      final word = s['word'] as String;
      final wrong = wordLetters.where((l) => !word.contains(l)).take(6).toList();
      for (final l in wrong) {
        s = wordGuess(s, 'guesser', l);
      }
      expect((s['wrong'] as List).length, 6);
      expect(s['over'], true);
      expect(s['winner'], 'picker');
    });


    test('the board carries every hamza and alef form Arabic words use', () {
      for (final ch in ['إ', 'آ', 'أ', 'ئ', 'ؤ', 'ء', 'ة', 'ى']) {
        expect(wordLetters.contains(ch), true, reason: '$ch is missing from the board');
      }
    });

    test('every word in the bank can actually be guessed', () {
      for (final w in wordBank) {
        for (final ch in w.split('')) {
          expect(wordLetters.contains(ch), true, reason: 'letter $ch of $w is not on the board');
        }
      }
    });
    test('opening the whole word ends it for the guesser', () {
      var s = wordStart(players, 3);
      final word = s['word'] as String;
      for (final l in word.split('').toSet()) {
        s = wordGuess(s, 'guesser', l);
      }
      expect(s['over'], true);
      expect(s['winner'], 'guesser');
    });
  });

  group('would you rather', () {
    final players = ['a', 'b'];

    test('the first vote waits for the second', () {
      var s = wyrStart(players);
      s = wyrVote(s, 'a', 'a');
      expect(s['index'], 0);
      expect((s['votes'] as Map)['a'], 'a');
      expect(identical(wyrVote(s, 'a', 'b'), s), true);
    });

    test('agreeing scores both and moves on', () {
      var s = wyrStart(players);
      s = wyrVote(s, 'a', 'a');
      s = wyrVote(s, 'b', 'a');
      expect(s['index'], 1);
      expect((s['scores'] as Map)['a'], 1);
      expect((s['scores'] as Map)['b'], 1);
      expect((s['last'] as Map)['agree'], true);
    });

    test('disagreeing scores nobody', () {
      var s = wyrStart(players);
      s = wyrVote(s, 'a', 'a');
      s = wyrVote(s, 'b', 'b');
      expect((s['scores'] as Map)['a'], 0);
      expect((s['last'] as Map)['agree'], false);
    });

    test('the game ends after the last question', () {
      var s = wyrStart(players);
      for (var i = 0; i < wyrQuestions.length; i++) {
        s = wyrVote(s, 'a', 'a');
        s = wyrVote(s, 'b', 'a');
      }
      expect(s['over'], true);
      expect(s['winner'], null); // both agreed every time, so a tie
      expect((s['scores'] as Map)['a'], wyrQuestions.length);
    });
  });

  group('trivia', () {
    final players = ['a', 'b'];

    test('only the player whose turn it is can answer', () {
      final s = triviaStart(players);
      expect(identical(triviaAnswer(s, 'b', 0), s), true);
    });

    test('a right answer scores and passes the turn', () {
      var s = triviaStart(players);
      s = triviaAnswer(s, 'a', triviaBank[0].answer);
      expect((s['scores'] as Map)['a'], 1);
      expect(s['turn'], 1);
      expect((s['last'] as Map)['correct'], true);
    });

    test('a wrong answer scores nothing', () {
      var s = triviaStart(players);
      final wrong = (triviaBank[0].answer + 1) % 4;
      s = triviaAnswer(s, 'a', wrong);
      expect((s['scores'] as Map)['a'], 0);
      expect((s['last'] as Map)['correct'], false);
    });

    test('the game ends after the last question with a winner', () {
      var s = triviaStart(players);
      for (var i = 0; i < triviaBank.length; i++) {
        final who = (s['turn'] as int) == 0 ? 'a' : 'b';
        s = triviaAnswer(s, who, triviaBank[i].answer);
      }
      expect(s['over'], true);
      expect((s['scores'] as Map)['a'], 3);
      expect((s['scores'] as Map)['b'], 3);
      expect(s['winner'], null);
      expect(identical(triviaAnswer(s, 'a', 0), s), true);
    });
  });

  group('draw and guess', () {
    final players = ['drawer', 'guesser'];

    test('the picture word is one of the four options', () {
      final s = drawStart(players, 11);
      final options = List<String>.from(s['options'] as List);
      expect(options.length, 4);
      expect(options[s['answer'] as int], s['target']);
    });

    test('only the drawer can paint', () {
      final s = drawStart(players, 11);
      expect(identical(drawPaint(s, 'guesser', 3, 1), s), true);
      final painted = drawPaint(s, 'drawer', 3, 2);
      expect((painted['cells'] as List)[3], 2);
    });

    test('the same colour on the same cell is not a change', () {
      final s = drawPaint(drawStart(players, 11), 'drawer', 5, 1);
      expect(identical(drawPaint(s, 'drawer', 5, 1), s), true);
    });

    test('a right guess wins for the guesser, a wrong one for the drawer', () {
      var s = drawStart(players, 11);
      final right = drawGuess(s, 'guesser', s['answer'] as int);
      expect(right['winner'], 'guesser');
      expect(right['over'], true);
      final wrongChoice = ((s['answer'] as int) + 1) % 4;
      final wrong = drawGuess(s, 'guesser', wrongChoice);
      expect(wrong['winner'], 'drawer');
    });

    test('the drawer cannot guess', () {
      final s = drawStart(players, 11);
      expect(identical(drawGuess(s, 'drawer', 0), s), true);
    });
  });

  group('forbidden word', () {
    final players = ['picker', 'guesser'];

    test('the picker takes three clues and no more', () {
      var s = forbiddenStart(players, 5);
      final clues = List<String>.from(s['clues'] as List);
      for (var i = 0; i < 4; i++) {
        s = forbiddenClue(s, 'picker', clues[i]);
      }
      expect((s['picked'] as List).length, 3);
    });

    test('the guesser cannot guess before the clues are in', () {
      final s = forbiddenStart(players, 5);
      expect(identical(forbiddenGuess(s, 'guesser', 0), s), true);
    });

    test('only the picker can give clues', () {
      final s = forbiddenStart(players, 5);
      final clue = (s['clues'] as List).first as String;
      expect(identical(forbiddenClue(s, 'guesser', clue), s), true);
    });

    test('the right word wins for the guesser, the forbidden one loses', () {
      var s = forbiddenStart(players, 5);
      for (final c in List<String>.from(s['clues'] as List).take(3)) {
        s = forbiddenClue(s, 'picker', c);
      }
      final options = List<String>.from(s['options'] as List);
      final right = forbiddenGuess(s, 'guesser', options.indexOf(s['target'] as String));
      expect(right['reveal'], s['target']);
      expect(right['winner'], 'guesser');
      final bad = forbiddenGuess(s, 'guesser', options.indexOf(s['forbidden'] as String));
      expect(bad['winner'], 'picker');
      expect(bad['hitForbidden'], true);
    });
  });

  group('private answers', () {
    test('the public state of the three guessing games has no answer', () {
      final players = ['picker', 'guesser'];
      for (final full in [
        wordStart(players, 3),
        drawStart(players, 11),
        forbiddenStart(players, 5),
      ]) {
        final pub = publicGameState(full);
        final sec = gameSecretOf(full);
        expect(sec, isNotEmpty);
        for (final k in gameSecretKeys) {
          expect(pub.containsKey(k), false, reason: 'public state still carries $k');
        }
        expect(jsonEncode(pub), isNot(contains('"target"')));
      }
    });

    test('other games keep their whole state public', () {
      final players = ['a', 'b'];
      for (final full in [tttStart(players), wyrStart(players), rpsStart(players), triviaStart(players)]) {
        expect(gameSecretOf(full), isEmpty);
        expect(publicGameState(full), full);
      }
    });

    test('word secret carries the word only', () {
      final full = wordStart(['p', 'g'], 3);
      expect(gameSecretOf(full).keys.toList(), ['word']);
    });
  });
}
