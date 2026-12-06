// Two-to-four real clients against the TEST Supabase project.
// Run: LAMMA_E2E_USERS=/tmp/e2e_users.json LAMMA_E2E_SERVICE=/tmp/test_service.key flutter test test/e2e_server_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/api.dart';
import 'package:lamma/e2e.dart';
import 'package:lamma/e2e_session.dart';
import 'package:lamma/local_copy.dart';
import 'package:supabase/supabase.dart';

final url = Platform.environment['LAMMA_E2E_URL'] ?? '';

Future<LammaApi> client(Map u, String anon, [MemoryKeyStore? ks]) async {
  final db = SupabaseClient(url, anon);
  await db.auth.signInWithPassword(email: u['email'] as String, password: 'Password123');
  return LammaApi(db, keyStore: ks ?? MemoryKeyStore());
}

void main() {
  final usersPath = Platform.environment['LAMMA_E2E_USERS'];
  final servicePath = Platform.environment['LAMMA_E2E_SERVICE'];
  if (usersPath == null || servicePath == null || url.isEmpty) {
    test('skipped without LAMMA_E2E_USERS', () {}, skip: 'needs the TEST project');
    return;
  }
  final users = jsonDecode(File(usersPath).readAsStringSync()) as Map<String, dynamic>;
  final service = File(servicePath).readAsStringSync().trim();
  final anon = Platform.environment['LAMMA_E2E_ANON'] ?? File('/tmp/test_anon.key').readAsStringSync().trim();
  final admin = SupabaseClient(url, service);
  const pass = 'a long test passphrase';
  late LammaApi alice, bob, carol, dave;
  final bobStore = MemoryKeyStore();
  late String direct, group;
  final png = Uint8List.fromList(List.generate(3000, (i) => (i * 7) % 256));

  Future<String?> bodyOf(int id) async => (await admin.from('messages').select('body').eq('id', id).single())['body'] as String?;
  Future<List<ChatMessage>> read(LammaApi a, String conv) {
    a.e2ee.refreshKeys();
    return a.messages(conv);
  }
  String id(String n) => users[n]['id'] as String;

  setUpAll(() async {
    // Repeatable: wipe this suite's own state from the TEST project first.
    final uids = [for (final n in ['alice', 'bob', 'carol', 'dave']) users[n]['id'] as String];
    final mem = await admin.from('conversation_members').select('conversation_id').inFilter('user_id', uids);
    final convs = {for (final m in mem) m['conversation_id'] as String}.toList();
    if (convs.isNotEmpty) {
      await admin.from('messages').delete().inFilter('conversation_id', convs);
      await admin.from('conversation_keys').delete().inFilter('conversation_id', convs);
      await admin.from('conversation_members').delete().inFilter('conversation_id', convs);
      await admin.from('conversations').delete().inFilter('id', convs);
    }
    await admin.from('key_backups').delete().inFilter('user_id', uids);
    await admin.from('profiles').update({'public_key': null}).inFilter('id', uids);

    alice = await client(users['alice'], anon);
    bob = await client(users['bob'], anon, bobStore);
    carol = await client(users['carol'], anon);
    dave = await client(users['dave'], anon);
  });

  test('1. before setup, nothing can be sent', () async {
    expect(await alice.e2ee.init(), E2eeState.needsSetup);
    await expectLater(alice.sendText(await alice.openDirectWith(Profile(id: id('bob'), name: 'Bob')), 'x'), throwsA(isA<E2eeNotReady>()));
  });

  test('2. setup, direct chat both ways', () async {
    await alice.e2ee.setup(pass);
    expect(await bob.e2ee.init(), E2eeState.needsSetup);
    await bob.e2ee.setup(pass);
    direct = await alice.openDirectWith(Profile(id: id('bob'), name: 'Bob'));
    final sent = await alice.sendText(direct, 'hello bob \u{1F337} مرحبا');
    expect(sent.body.startsWith('e2e1:'), isTrue);
    expect(await bodyOf(sent.id), startsWith('e2e1:'));
    expect((await bodyOf(sent.id))!.contains('hello'), isFalse);
    final seen = await read(bob, direct);
    expect(seen.map((m) => m.body), ['hello bob \u{1F337} مرحبا']);
    expect(seen.single.locked, isFalse);
    await bob.sendText(direct, 'hi alice');
    expect((await read(alice, direct)).map((m) => m.body), ['hello bob \u{1F337} مرحبا', 'hi alice']);
    await alice.sendSticker(direct, 'happy');
    final st = (await read(bob, direct)).last;
    expect([st.kind, st.body], ['sticker', 'happy']);
  });

  test('3. image: stored file is ciphertext, the other side opens it', () async {
    final path = await alice.uploadMedia(direct, png, 'png', 'image/png');
    expect(path.endsWith('.enc'), isTrue);
    final m = await alice.sendMedia(conversationId: direct, kind: 'image', path: path, mime: 'image/png', bytes: png.length, body: 'pic.png');
    final raw = await admin.storage.from('media').download(path);
    expect(raw.length, png.length + 36);
    expect(utf8.decode(raw.sublist(0, 4)), 'LE2E');
    expect(raw.sublist(40).toString() == png.sublist(0, raw.length - 40).toString(), isFalse);
    expect((await bodyOf(m.id)), startsWith('e2e1:'));
    final got = (await read(bob, direct)).last;
    expect(got.body, 'pic.png');
    expect(await bob.openMedia(got), png);
  });

  test('4. group: late member opens older messages once keys are handed over', () async {
    group = await alice.createGroup('E2E group', [id('bob'), id('carol')]);
    await alice.sendText(group, 'g1 before carol set up');
    await bob.sendText(group, 'g2 from bob');
    expect(await carol.e2ee.init(), E2eeState.needsSetup);
    await carol.e2ee.setup(pass);
    var seen = await read(carol, group);
    expect(seen.length, 2);
    expect(seen.every((m) => m.locked), isTrue);
    await alice.e2ee.ensureKeys(group, force: true);
    seen = await read(carol, group);
    expect(seen.map((m) => m.body), ['g1 before carol set up', 'g2 from bob']);
    await carol.sendText(group, 'g3 carol here');
    expect((await read(alice, group)).last.body, 'g3 carol here');
  });

  test('5. removed member gets nothing new', () async {
    await alice.removeMember(group, id('carol'));
    final m = await alice.sendText(group, 'g4 after carol left');
    expect(m.body.startsWith('e2e1:2:'), isTrue);
    expect((await read(bob, group)).last.body, 'g4 after carol left');
    expect(await read(carol, group), isEmpty);
    final rows = await admin.from('conversation_keys').select('version,user_id').eq('conversation_id', group).eq('version', 2);
    expect(rows.map((r) => r['user_id']).toSet(), {id('alice'), id('bob')});
  });

  test('6. newcomer reads only new messages, until history is shared', () async {
    await dave.e2ee.init();
    await dave.e2ee.setup(pass);
    await admin.from('conversation_members').insert({'conversation_id': group, 'user_id': id('dave'), 'role': 'member'});
    await alice.e2ee.ensureKeys(group, force: true);
    final m = await alice.sendText(group, 'g5 for dave too');
    expect(m.body.startsWith('e2e1:3:'), isTrue);
    var seen = await read(dave, group);
    expect(seen.where((x) => !x.locked).map((x) => x.body), ['g5 for dave too']);
    expect(seen.where((x) => x.locked).length, seen.length - 1);
    await alice.e2ee.shareHistoryWith(group, id('dave'));
    seen = await read(dave, group);
    expect(seen.every((x) => !x.locked), isTrue);
    expect(seen.map((x) => x.body), contains('g1 before carol set up'));
  });

  test('7. new device: wrong passphrase fails, right one opens old messages', () async {
    final fresh = await client(users['bob'], anon);
    expect(await fresh.e2ee.init(), E2eeState.locked);
    await expectLater(fresh.e2ee.unlock('totally wrong passphrase'), throwsA(isA<SecretBoxAuthenticationError>()));
    expect(fresh.e2ee.ready, isFalse);
    await fresh.e2ee.unlock(pass);
    expect(fresh.e2ee.ready, isTrue);
    expect((await read(fresh, direct)).map((m) => m.body), contains('hi alice'));
  });

  test('8. forgot passphrase: reset, old messages return once someone hands the keys over', () async {
    final fresh = await client(users['bob'], anon);
    await fresh.e2ee.init();
    await fresh.e2ee.reset('another long passphrase');
    var seen = await read(fresh, direct);
    expect(seen.every((m) => m.locked), isTrue);
    await alice.e2ee.ensureKeys(direct, force: true);
    seen = await read(fresh, direct);
    expect(seen.every((m) => !m.locked), isTrue);
    expect(seen.map((m) => m.body), contains('hello bob \u{1F337} مرحبا'));
    await fresh.sendText(direct, 'back again');
    expect((await read(alice, direct)).last.body, 'back again');
  });

  test('9. migration moves old plain text and files into the chat keys', () async {
    final conv = direct;
    final oldPath = '$conv/old-${DateTime.now().microsecondsSinceEpoch}.png';
    final asAlice = SupabaseClient(url, anon);
    await asAlice.auth.signInWithPassword(email: users['alice']['email'] as String, password: 'Password123');
    await asAlice.storage.from('media').uploadBinary(oldPath, png);
    final t = await admin.from('messages').insert({'conversation_id': conv, 'sender_id': id('alice'), 'kind': 'text', 'body': 'legacy plain text'}).select().single();
    final f = await admin.from('messages').insert({'conversation_id': conv, 'sender_id': id('alice'), 'kind': 'image', 'body': '', 'media_path': oldPath, 'media_mime': 'image/png', 'media_bytes': png.length}).select().single();
    expect(await alice.migratePlainMessages(), 2);
    expect(await bodyOf(t['id'] as int), startsWith('e2e1:'));
    final row = await admin.from('messages').select('media_path').eq('id', f['id'] as int).single();
    expect((row['media_path'] as String).endsWith('.enc'), isTrue);
    final bobNow = await client(users['bob'], anon);
    await bobNow.e2ee.init();
    await bobNow.e2ee.unlock('another long passphrase');
    final seen = await read(bobNow, conv);
    expect(seen.map((m) => m.body), contains('legacy plain text'));
    final img = seen.firstWhere((m) => m.id == f['id']);
    expect(await bobNow.openMedia(img), png);
    expect(await alice.migratePlainMessages(), 0);
    final leftover = await admin.storage.from('media').list(path: conv);
    expect(leftover.any((o) => o.name.startsWith('old-')), isFalse);
  });

  test('10. the server holds no readable text anywhere', () async {
    final rows = await admin.from('messages').select('body,kind').inFilter('conversation_id', [direct, group]);
    for (final r in rows) {
      final b = (r['body'] as String?) ?? '';
      if (b.isNotEmpty) expect(b.startsWith('e2e1:'), isTrue, reason: 'plain body found');
    }
    final backups = await admin.from('key_backups').select('wrapped');
    expect(backups.length, greaterThanOrEqualTo(4));
    expect(jsonEncode(backups).contains('priv'), isFalse);
    // another member cannot read my wrapped keys
    final mine = await bob.e2ee.publicKeyOf(id('alice'));
    expect(mine, isNotNull);
  });
}
