import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/account_flow.dart';
import 'package:lamma/api.dart';
import 'package:lamma/i18n.dart';

Gate g({bool ph = false, bool user = true, bool ok = false, bool pw = false, bool later = false}) =>
    gateKind(placeholderEmail: ph, hasUsername: user, emailOk: ok, pwSet: pw, later: later);

void main() {
  group('first screen after sign-in', () {
    test('new sign-up without a username goes to page 2', () => expect(g(user: false), Gate.complete));
    test('finished new account goes home', () => expect(g(ok: true, pw: true), Gate.home));
    test('old phone account without username picks one first', () => expect(g(ph: true, user: false), Gate.username));
    test('old phone account is asked for an email', () => expect(g(ph: true), Gate.addEmail));
    test('Later skips the email step for this session only', () {
      expect(g(ph: true, later: true), Gate.home);
      expect(g(ph: true, later: false), Gate.addEmail);
    });
    test('email-only account with an unconfirmed address confirms it', () => expect(g(), Gate.confirmEmail));
    test('email already confirmed goes home', () => expect(g(ok: true), Gate.home));
    test('old account that added its email is not asked again', () => expect(g(ok: true), Gate.home));
  });

  group('sign-up page 1 inputs', () {
    test('phone typed locally becomes E.164 for the metadata', () {
      expect(normalisePhone('010 1234 5678'), '+201012345678');
      expect(normalisePhone('+201012345678'), '+201012345678');
    });
    test('placeholder email for old accounts is derived from the number', () {
      expect(emailForPhone('+201012345678'), '201012345678@phone.lamma.app');
    });
    test('username pattern', () {
      expect(usernamePattern.hasMatch('sara_t3'), isTrue);
      expect(usernamePattern.hasMatch('ab'), isFalse);
      expect(usernamePattern.hasMatch('Sara'), isFalse);
    });
  });

  group('sign-up strings', () {
    const keys = [
      'badPhone', 'badCode', 'codeExpired', 'codeSent', 'codeLabel', 'sendCode', 'confirmCode', 'completeTitle', 'completeBody',
      'passwordRule', 'addEmailTitle', 'addEmailBody', 'confirmEmailTitle', 'confirmEmailBody', 'updateTitle', 'updateBody',
      'updateNow', 'later',
    ];
    for (final ar in [true, false]) {
      test('every new key has a text in ${ar ? 'Arabic' : 'English'}', () {
        final s = Strings(ar);
        for (final k in keys) {
          final t = s(k, {'email': 'a@b.c'});
          expect(t.isNotEmpty && t != k, isTrue, reason: k);
        }
      });
    }
    test('the code text names the email and no placeholder is left', () {
      expect(const Strings(false)('codeSent', {'email': 'a@b.c'}), contains('a@b.c'));
      expect(const Strings(true)('completeBody', {'email': 'a@b.c'}), isNot(contains('{')));
    });
  });

  group('spectator view of a finished game', () {
    test('a watcher never sees "your turn" or "you won"', () {
      const s = SpectatorStrings(false, 'Alice');
      expect(s('yourTurn'), '');
      expect(s('pickClues'), '');
      expect(s('youWon'), const Strings(false)('youLost', {'name': 'Alice'}));
    });
    test('other keys pass through', () {
      expect(const SpectatorStrings(true, 'x')('cancel'), const Strings(true)('cancel'));
    });
  });
}
