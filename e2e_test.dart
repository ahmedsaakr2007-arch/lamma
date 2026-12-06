import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/e2e.dart';

void main() {
  test('text round trip, bound to chat and sender', () async {
    final key = newChatKey();
    final body = await sealText(key, 3, 'مرحبا hello', 'conv-1', 'alice');
    expect(body.startsWith('e2e1:3:'), isTrue);
    expect(body.contains('hello'), isFalse);
    final back = await openText((v) => v == 3 ? key : throw StateError('v'), body, 'conv-1', 'alice');
    expect(back, 'مرحبا hello');
    await expectLater(openText((_) => key, body, 'conv-2', 'alice'), throwsA(anything));
    await expectLater(openText((_) => key, body, 'conv-1', 'mallory'), throwsA(anything));
    await expectLater(openText((_) => newChatKey(), body, 'conv-1', 'alice'), throwsA(anything));
  });

  test('plain text is passed through as null, tampering is detected', () async {
    expect(await openText((_) => newChatKey(), 'just text', 'c', 's'), isNull);
    final key = newChatKey();
    final body = await sealText(key, 1, 'secret', 'c', 's');
    final raw = unb64(body.substring('e2e1:1:'.length));
    raw[raw.length - 1] ^= 1;
    await expectLater(openText((_) => key, 'e2e1:1:${b64(raw)}', 'c', 's'), throwsA(anything));
    expect(Envelope.parse('e2e1:x:abc'), isNull);
    expect(Envelope.parse('e2e1:0:abc'), isNull);
  });

  test('two sealings of the same text differ', () async {
    final key = newChatKey();
    expect(await sealText(key, 1, 'same', 'c', 's'), isNot(await sealText(key, 1, 'same', 'c', 's')));
  });

  test('files seal and open', () async {
    final key = newChatKey();
    final data = Uint8List.fromList(List.generate(5000, (i) => i % 251));
    final sealed = await sealBytes(key, data, fileAad('c', 's'));
    expect(sealed.length, data.length + 28);
    expect(await openBytes(key, sealed, fileAad('c', 's')), data);
    await expectLater(openBytes(key, sealed, fileAad('c', 'x')), throwsA(anything));
  });

  test('chat key wraps to a member and only they can open it', () async {
    final alice = await Identity.generate();
    final bob = await Identity.generate();
    final key = newChatKey();
    final sealed = await sealTo(bob.publicB64, key);
    expect(await openSealedTo(bob, sealed), key);
    await expectLater(openSealedTo(alice, sealed), throwsA(anything));
  });

  test('identity backup opens with the passphrase only', () async {
    final id = await Identity.generate();
    final wrapped = await wrapIdentity(id, 'correct horse battery', iterations: 100000);
    expect(jsonEncode(wrapped).contains(b64(id.privateKey)), isFalse);
    final back = await unwrapIdentity(wrapped, 'correct horse battery');
    expect(back.privateKey, id.privateKey);
    expect(back.publicKey, id.publicKey);
    await expectLater(unwrapIdentity(wrapped, 'wrong passphrase!'), throwsA(anything));
    await expectLater(unwrapIdentity({...wrapped, 'it': 10}, 'correct horse battery'), throwsA(anything));
  });

  test('safety code is the same for both sides and changes with a key', () async {
    final a = await Identity.generate();
    final b = await Identity.generate();
    final c = await Identity.generate();
    expect(await safetyCode(a.publicB64, b.publicB64), await safetyCode(b.publicB64, a.publicB64));
    expect(await safetyCode(a.publicB64, b.publicB64), isNot(await safetyCode(a.publicB64, c.publicB64)));
    expect((await safetyCode(a.publicB64, b.publicB64)).split(' ').length, 6);
  });

  test('passphrase rule', () {
    expect(passphraseOk('short'), isFalse);
    expect(passphraseOk('long enough pass'), isTrue);
  });
}
