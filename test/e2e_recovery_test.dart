// The recovery code, tested without a server: what it looks like, what it
// survives, and that it opens the identity it was made for and nothing else.
import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/e2e.dart';

void main() {
  test('a generated code is 26 symbols in six groups of four and a pair', () {
    final shape = RegExp(r'^([0-9A-HJKMNP-TV-Z]{4}-){6}[0-9A-HJKMNP-TV-Z]{2}$');
    for (var i = 0; i < 50; i++) {
      final code = generateRecoveryCode();
      expect(shape.hasMatch(code), isTrue, reason: code);
      expect(normalizeRecoveryCode(code), code.replaceAll('-', ''));
    }
  });

  test('lower case, spaces and the letters that look like digits still open', () {
    const typed = ' abcd efgh jklm npqr stvw xyz2 34 ';
    // the l in jklm is one of the letters that reads as a digit, so it lands as 1
    expect(normalizeRecoveryCode(typed), 'ABCDEFGHJK1MNPQRSTVWXYZ234');
    expect(normalizeRecoveryCode('ilo-ILO'), '110110');
    expect(normalizeRecoveryCode('0O1I1L'), '001111');
  });

  test('two codes made back to back are not the same', () {
    final seen = <String>{};
    for (var i = 0; i < 20; i++) {
      expect(seen.add(generateRecoveryCode()), isTrue);
    }
  });

  test('the identity comes back from the recovery wrapping and a wrong code fails', () async {
    final id = await Identity.generate();
    final code = generateRecoveryCode();
    final wrapped = await wrapIdentity(id, normalizeRecoveryCode(code), iterations: recoveryIterations);
    expect(wrapped['it'], recoveryIterations);
    final back = await unwrapIdentity(wrapped, normalizeRecoveryCode(code));
    expect(back.publicB64, id.publicB64);
    expect(back.privateKey, id.privateKey);
    await expectLater(
      unwrapIdentity(wrapped, normalizeRecoveryCode(generateRecoveryCode())),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });
}
