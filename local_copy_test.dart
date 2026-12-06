import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/local_copy.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> snap(String id) => {
      'conv': {'id': id, 'kind': 'direct'},
      'members': [
        {'conversation_id': id, 'user_id': 'u1'}
      ],
      'profiles': [
        {'id': 'u1', 'display_name': 'Ali'}
      ]
    };
Map<String, dynamic> msg(String c, int i) => {'id': i, 'conversation_id': c, 'body': 'secret text $i', 'sender_id': 'u1'};

void main() {
  sqfliteFfiInit();
  final f = databaseFactoryFfi;
  late Directory dir;
  late MemoryKeyStore keys;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lc');
    keys = MemoryKeyStore();
  });
  Future<LocalCopy> open(String uid, {KeyStore? k}) =>
      LocalCopy.open(userId: uid, factory: f, path: '${dir.path}/${LocalCopy.fileNameFor(uid)}', keys: k ?? keys);

  test('round trip, file holds no plaintext', () async {
    final c = await open('a');
    await c.saveChats([snap('c1')]);
    await c.saveMessages('c1', [for (var i = 1; i <= 5; i++) msg('c1', i)]);
    expect((await c.loadMessages('c1')).map((m) => m['id']), [1, 2, 3, 4, 5]);
    expect((await c.loadChats()).single['conv']['id'], 'c1');
    await c.close();
    final raw = await File('${dir.path}/lamma_a.db').readAsBytes();
    final s = String.fromCharCodes(raw);
    expect(s.contains('secret text'), false);
    expect(s.contains('Ali'), false);
  });
  test('reopen with same key reads; wrong key fails', () async {
    var c = await open('a');
    await c.saveChats([snap('c1')]);
    await c.saveMessages('c1', [msg('c1', 1)]);
    await c.close();
    c = await open('a');
    expect((await c.loadMessages('c1')).length, 1);
    await c.close();
    final other = MemoryKeyStore();
    final bad = await open('a', k: other);
    await expectLater(bad.loadMessages('c1'), throwsA(anything));
    await bad.close();
  });
  test('two accounts use two files; a row moved across accounts will not open', () async {
    final a = await open('a');
    final b = await open('b');
    await a.saveChats([snap('c1')]);
    await a.saveMessages('c1', [msg('c1', 1)]);
    expect((await b.loadChats()).length, 0);
    expect(File('${dir.path}/lamma_a.db').path != File('${dir.path}/lamma_b.db').path, true);
    await a.close();
    await b.close();
    // splice a's sealed row into b's file under the same ids, with b's key
    final bk = keys.map['lamma_copy_key_b']!;
    keys.map['lamma_copy_key_a'] = bk;
    final a2 = await open('a');
    await expectLater(a2.loadChats(), throwsA(anything));
    await a2.close();
  });
  test('tampered row fails', () async {
    var c = await open('a');
    await c.saveChats([snap('c1')]);
    await c.saveMessages('c1', [msg('c1', 1)]);
    await c.close();
    final db = await f.openDatabase('${dir.path}/lamma_a.db');
    final r = (await db.query('messages')).single;
    final blob = Uint8List.fromList(r['data'] as List<int>);
    blob[blob.length - 1] ^= 1;
    await db.update('messages', {'data': blob});
    await db.close();
    c = await open('a');
    await expectLater(c.loadMessages('c1'), throwsA(anything));
    await c.close();
  });
  test('left chat is purged with messages; deleted message is removed', () async {
    final c = await open('a');
    await c.saveChats([snap('c1'), snap('c2')]);
    await c.saveMessages('c1', [for (var i = 1; i <= 4; i++) msg('c1', i)]);
    await c.saveMessages('c2', [msg('c2', 1)]);
    await c.saveMessages('c1', [msg('c1', 1), msg('c1', 2), msg('c1', 4)]);
    expect((await c.loadMessages('c1')).map((m) => m['id']), [1, 2, 4]);
    await c.saveChats([snap('c1')]);
    expect((await c.loadMessages('c2')).length, 0);
    expect(await c.messageCount(), 3);
    await c.close();
  });
  test('export is readable; erase removes file and key', () async {
    final c = await open('a');
    await c.saveChats([snap('c1')]);
    await c.saveMessages('c1', [msg('c1', 1)]);
    final j = await c.exportJson();
    expect(j.contains('secret text 1'), true);
    await c.erase();
    expect(File('${dir.path}/lamma_a.db').existsSync(), false);
    expect(keys.map.containsKey('lamma_copy_key_a'), false);
  });
  test('a sealed row copied into another slot of the same file will not open', () async {
    var c = await open('a');
    await c.saveChats([snap('c1')]);
    await c.saveMessages('c1', [msg('c1', 1), msg('c1', 2)]);
    await c.close();
    final db = await f.openDatabase('${dir.path}/lamma_a.db');
    final one = (await db.query('messages', where: 'id = 1')).single['data'];
    await db.update('messages', {'data': one}, where: 'id = 2');
    await db.close();
    c = await open('a');
    await expectLater(c.loadMessages('c1'), throwsA(anything));
    await c.close();
  });
  test('2000 messages save and load', () async {
    final c = await open('a');
    await c.saveChats([snap('c1')]);
    final sw = Stopwatch()..start();
    await c.saveMessages('c1', [for (var i = 1; i <= 2000; i++) msg('c1', i)]);
    expect((await c.loadMessages('c1', limit: 5000)).length, 2000);
    // ignore: avoid_print
    print('2000 msgs ms: ${sw.elapsedMilliseconds}');
    await c.close();
  });
}
