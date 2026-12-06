/// A private, encrypted copy of one account's own chats on the phone.
///
/// Holds only what the signed-in user could already read from the server. One
/// file per account id; rows are sealed with AES-256-GCM using a random key kept
/// in the platform key store (not derived from the password). Each row is bound
/// to its account, table and id, so a row cannot be moved to another account or
/// slot without failing to open. The app never writes this file on the web.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqflite_common/utils/utils.dart' as sqlutil;

abstract class KeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureKeyStore implements KeyStore {
  final _s = const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

class MemoryKeyStore implements KeyStore {
  final map = <String, String>{};
  @override
  Future<String?> read(String key) async => map[key];
  @override
  Future<void> write(String key, String value) async => map[key] = value;
  @override
  Future<void> delete(String key) async => map.remove(key);
}

class LocalCopy {
  LocalCopy._(this.userId, this._db, this._key, this._keys, this._factory, this._path);

  final String userId;
  final Database _db;
  final SecretKey _key;
  final KeyStore _keys;
  final DatabaseFactory _factory;
  final String _path;
  static final _aes = AesGcm.with256bits();
  static const schemaVersion = 1;

  static String fileNameFor(String userId) => 'lamma_$userId.db';
  static String _keyName(String userId) => 'lamma_copy_key_$userId';

  static Future<LocalCopy> open({
    required String userId,
    required DatabaseFactory factory,
    required String path,
    required KeyStore keys,
  }) async {
    var stored = await keys.read(_keyName(userId));
    if (stored == null) {
      final r = Random.secure();
      stored = base64Encode(Uint8List.fromList(List<int>.generate(32, (_) => r.nextInt(256))));
      await keys.write(_keyName(userId), stored);
    }
    final db = await factory.openDatabase(path,
        options: OpenDatabaseOptions(
          version: schemaVersion,
          onCreate: (d, v) async {
            await d.execute('create table chats(id text primary key, data blob not null)');
            await d.execute('create table messages(conv text not null, id integer not null, data blob not null, primary key(conv, id))');
          },
        ));
    return LocalCopy._(userId, db, SecretKey(base64Decode(stored)), keys, factory, path);
  }

  List<int> _aad(String table, String id) => utf8.encode('$userId|$table|$id');

  Future<Uint8List> _seal(String table, String id, Object json) async {
    final box = await _aes.encrypt(utf8.encode(jsonEncode(json)), secretKey: _key, aad: _aad(table, id));
    return Uint8List.fromList(box.concatenation());
  }

  Future<dynamic> _open(String table, String id, List<int> blob) async {
    final box = SecretBox.fromConcatenation(blob, nonceLength: 12, macLength: 16);
    final clear = await _aes.decrypt(box, secretKey: _key, aad: _aad(table, id));
    return jsonDecode(utf8.decode(clear));
  }

  /// Replaces the chat list. Chats the user no longer belongs to are dropped
  /// together with their messages.
  Future<void> saveChats(List<Map<String, dynamic>> snaps) async {
    final sealed = <String, Uint8List>{};
    for (final s in snaps) {
      final id = s['conv']['id'] as String;
      sealed[id] = await _seal('chats', id, s);
    }
    await _db.transaction((t) async {
      final keep = sealed.keys.toList();
      final marks = List.filled(keep.length, '?').join(',');
      if (keep.isEmpty) {
        await t.delete('chats');
        await t.delete('messages');
      } else {
        await t.delete('chats', where: 'id not in ($marks)', whereArgs: keep);
        await t.delete('messages', where: 'conv not in ($marks)', whereArgs: keep);
      }
      for (final e in sealed.entries) {
        await t.insert('chats', {'id': e.key, 'data': e.value}, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<List<Map<String, dynamic>>> loadChats() async {
    final rows = await _db.query('chats');
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      out.add(Map<String, dynamic>.from(await _open('chats', r['id'] as String, r['data'] as List<int>) as Map));
    }
    return out;
  }

  /// Stores the newest page of a chat. Local rows inside the fetched range that
  /// the server no longer returns (deleted for everyone) are removed.
  Future<void> saveMessages(String conv, List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final ids = rows.map((r) => r['id'] as int).toList();
    final lowest = ids.reduce(min);
    final sealed = <int, Uint8List>{};
    for (final r in rows) {
      final id = r['id'] as int;
      sealed[id] = await _seal('messages', '$conv/$id', r);
    }
    await _db.transaction((t) async {
      final marks = List.filled(ids.length, '?').join(',');
      await t.delete('messages', where: 'conv = ? and id >= ? and id not in ($marks)', whereArgs: [conv, lowest, ...ids]);
      for (final e in sealed.entries) {
        await t.insert('messages', {'conv': conv, 'id': e.key, 'data': e.value}, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<List<Map<String, dynamic>>> loadMessages(String conv, {int limit = 60}) async {
    final rows = await _db.query('messages', where: 'conv = ?', whereArgs: [conv], orderBy: 'id desc', limit: limit);
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      out.add(Map<String, dynamic>.from(await _open('messages', '$conv/${r['id']}', r['data'] as List<int>) as Map));
    }
    return out.reversed.toList();
  }

  Future<int> messageCount() async => sqlutil.firstIntValue(await _db.rawQuery('select count(*) from messages')) ?? 0;

  /// Everything in the copy as one readable JSON text, for the Export button.
  Future<String> exportJson() async {
    final chats = await loadChats();
    final out = <Map<String, dynamic>>[];
    for (final c in chats) {
      final id = c['conv']['id'] as String;
      out.add({...c, 'messages': await loadMessages(id, limit: 1 << 30)});
    }
    return const JsonEncoder.withIndent('  ').convert({'account': userId, 'exported_at': DateTime.now().toUtc().toIso8601String(), 'chats': out});
  }

  Future<void> close() => _db.close();

  /// Deletes the file and the key. Irreversible.
  Future<void> erase() async {
    await _db.close();
    await _factory.deleteDatabase(_path);
    await _keys.delete(_keyName(userId));
  }
}
