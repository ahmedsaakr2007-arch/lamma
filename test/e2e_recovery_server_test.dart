// The proof the recovery code has to pass, against the TEST project with real
// clients: a message sealed to a device before its passphrase was forgotten
// must open again after recovering with the code.
//
// Run: LAMMA_E2E_URL=... LAMMA_E2E_USERS=/tmp/e2e_users.json \
//      LAMMA_E2E_SERVICE=/tmp/test_service.key flutter test test/e2e_recovery_server_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/api.dart';
import 'package:lamma/e2e.dart';
import 'package:lamma/e2e_session.dart';
import 'package:lamma/local_copy.dart';
import 'package:supabase/supabase.dart';

final url = Platform.environment['LAMMA_E2E_URL'] ?? '';

Future<LammaApi> client(Map u, String anon) async {
  final db = SupabaseClient(url, anon);
  await db.auth.signInWithPassword(email: u['email'] as String, password: 'Password123');
  return LammaApi(db, keyStore: MemoryKeyStore());
}

void main() {
  final usersPath = Platform.environment['LAMMA_E2E_USERS'];
  final servicePath = Platform.environment['LAMMA_E2E_SERVICE'];
  if (usersPath == null || servicePath == null || url.isEmpty) {
    test('skipped without the TEST project', () {}, skip: 'needs LAMMA_E2E_USERS and LAMMA_E2E_SERVICE');
    return;
  }
  final users = jsonDecode(File(usersPath).readAsStringSync()) as Map<String, dynamic>;
  final service = File(servicePath).readAsStringSync().trim();
  final anon = Platform.environment['LAMMA_E2E_ANON'] ?? File('/tmp/test_anon.key').readAsStringSync().trim();
  final admin = SupabaseClient(url, service);
  const pass1 = 'the first passphrase, now forgotten';
  const pass2 = 'a brand new passphrase after recovery';
  late LammaApi alice, aliceAfter;
  late String conv, code, beforePub, sealedBody;
  late int messageId;
  String id(String n) => users[n]['id'] as String;

  test('1. alice sets up, gets a code, and a message is sealed to her', () async {
    // A fresh identity and a fresh conversation, so nothing from an older run
    // can stand in for what this test proves.
    final mem = await admin.from('conversation_members').select('conversation_id').inFilter('user_id', [id('alice'), id('bob')]);
    final convs = {for (final m in mem) m['conversation_id'] as String}.toList();
    if (convs.isNotEmpty) {
      await admin.from('messages').delete().inFilter('conversation_id', convs);
      await admin.from('conversation_keys').delete().inFilter('conversation_id', convs);
      await admin.from('conversation_members').delete().inFilter('conversation_id', convs);
      await admin.from('conversations').delete().inFilter('id', convs);
    }
    await admin.from('key_backups').delete().eq('user_id', id('alice'));
    await admin.from('profiles').update({'public_key': null}).eq('id', id('alice'));

    alice = await client(users['alice'], anon);
    expect(await alice.e2ee.init(), E2eeState.needsSetup);
    code = await alice.e2ee.setup(pass1);
    expect(code.length, 32, reason: '26 symbols and six dashes: $code');

    final row = await admin.from('key_backups').select('wrapped,recovery').eq('user_id', id('alice')).single();
    expect(row['recovery'], isNotNull);
    final stored = jsonEncode(row['recovery']);
    expect(stored.contains(code.replaceAll('-', '')), isFalse, reason: 'the server must not hold the code itself');
    expect(stored.contains(normalizeRecoveryCode(code)), isFalse);

    beforePub = (await admin.from('profiles').select('public_key').eq('id', id('alice')).single())['public_key'] as String;
    conv = await alice.openDirectWith(Profile(id: id('bob'), name: 'Bob'));
    final sent = await alice.sendText(conv, 'this must survive a forgotten passphrase');
    messageId = sent.id;
    sealedBody = (await admin.from('messages').select('body').eq('id', messageId).single())['body'] as String;
    expect(sealedBody, startsWith('e2e1:'));
    expect(sealedBody.contains('survive'), isFalse);
    final seen = await alice.messages(conv);
    expect(seen.firstWhere((m) => m.id == messageId).body.contains('survive'), isTrue);
  });

  test('2. a device with no key and a wrong code gets nowhere', () async {
    aliceAfter = await client(users['alice'], anon);
    expect(await aliceAfter.e2ee.init(), E2eeState.locked);
    await expectLater(aliceAfter.e2ee.recoverWithCode(generateRecoveryCode(), pass2), throwsA(anything));
    final pub = (await admin.from('profiles').select('public_key').eq('id', id('alice')).single())['public_key'] as String;
    expect(pub, beforePub, reason: 'a failed recovery must not change the identity');
  });

  test('3. the code brings the same identity back and the old message opens', () async {
    await aliceAfter.e2ee.recoverWithCode(code, pass2);
    final pub = (await admin.from('profiles').select('public_key').eq('id', id('alice')).single())['public_key'] as String;
    expect(pub, beforePub, reason: 'recovery restores the identity, it does not replace it');
    final rows = await aliceAfter.messages(conv);
    expect(rows.firstWhere((m) => m.id == messageId).body.contains('survive'), isTrue,
        reason: 'sealed before the reset, must open after recovery');
  });

  test('4. the new passphrase opens a third device', () async {
    final third = await client(users['alice'], anon);
    expect(await third.e2ee.init(), E2eeState.locked);
    await third.e2ee.unlock(pass2);
    final rows = await third.messages(conv);
    expect(rows.firstWhere((m) => m.id == messageId).body.contains('survive'), isTrue);
  });
}
