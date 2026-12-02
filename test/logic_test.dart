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
}
