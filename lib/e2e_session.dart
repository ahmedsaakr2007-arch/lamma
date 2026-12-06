/// Holds the signed-in user's keys and applies [e2e.dart] to chats.
///
/// States: [E2eeState.needsSetup] (no passphrase yet), [E2eeState.locked] (a
/// backup exists but this device does not hold the key), [E2eeState.ready].
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'diagnostics.dart';
import 'e2e.dart';
import 'local_copy.dart' show KeyStore;

enum E2eeState { unknown, needsSetup, locked, ready }

/// Thrown when a message cannot be sealed because this device has no key yet.
class E2eeNotReady implements Exception {
  const E2eeNotReady([this.why = 'not ready']);
  final String why;
  @override
  String toString() => 'E2eeNotReady($why)';
}

/// Message kinds whose text is sealed. Games stay readable by the server.
const sealedKinds = {'text', 'sticker', 'image', 'video', 'voice', 'file'};
const mediaKinds = {'image', 'video', 'voice', 'file'};

final _fileMagic = utf8.encode('LE2E');

/// Wraps file bytes: magic + key version (4 bytes) + sealed bytes.
Future<Uint8List> sealFile(Uint8List key, int version, Uint8List plain, String conv, String sender) async {
  final sealed = await sealBytes(key, plain, fileAad(conv, sender));
  final out = BytesBuilder()
    ..add(_fileMagic)
    ..add([version >> 24 & 255, version >> 16 & 255, version >> 8 & 255, version & 255])
    ..add(sealed);
  return out.toBytes();
}

/// Version of a sealed file, or null when the bytes are not one.
int? sealedFileVersion(Uint8List data) {
  if (data.length < 8 + 28) return null;
  for (var i = 0; i < 4; i++) {
    if (data[i] != _fileMagic[i]) return null;
  }
  return data[4] << 24 | data[5] << 16 | data[6] << 8 | data[7];
}

Future<Uint8List> openFile(Uint8List key, Uint8List data, String conv, String sender) =>
    openBytes(key, Uint8List.sublistView(data, 8), fileAad(conv, sender));

List<int> _wrapAad(String conv, int version, String user) => utf8.encode('lamma1|ck|$conv|$version|$user');

class E2eeSession {
  E2eeSession(this._db, this._store);

  final SupabaseClient _db;
  final KeyStore _store;

  E2eeState state = E2eeState.unknown;
  Identity? _id;
  String? _uid;

  /// conversation -> version -> key
  final Map<String, Map<int, Uint8List>> _keys = {};
  final Map<int, MapEntry<String, String>> _plain = {}; // message id -> (ciphertext, plaintext)

  /// One log line per conversation and key version per session: a group with
  /// many older messages would otherwise fill the whole 120-entry log on a
  /// single open and push out the errors worth reading.
  final _loggedGaps = <String>{};
  final Map<String, int> _current = {};
  final Map<String, DateTime> _ensuredAt = {};
  final Map<String, Future<int>> _ensuring = {};
  final Map<String, DateTime> _loadedAt = {};

  String? get myPublicKey => _id?.publicB64;
  bool get ready => state == E2eeState.ready;

  /// Forget when keys were last fetched, so the next open looks again at once.
  void refreshKeys() => _loadedAt.clear();

  String _storeKey(String uid) => 'lamma_e2e_identity_$uid';

  void clear() {
    _id = null;
    _uid = null;
    _keys.clear();
    _plain.clear();
    _current.clear();
    _ensuredAt.clear();
    _loadedAt.clear();
    state = E2eeState.unknown;
  }

  /// Looks at the account and this device and returns where things stand.
  Future<E2eeState> init() async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) {
      clear();
      return state;
    }
    if (_uid != uid) clear();
    _uid = uid;
    final backup = await _db.from('key_backups').select('wrapped').eq('user_id', uid).maybeSingle();
    final serverPub = (await _pubKeys([uid]))[uid];
    if (backup == null || serverPub == null) {
      state = E2eeState.needsSetup;
      return state;
    }
    final stored = await _store.read(_storeKey(uid));
    if (stored != null) {
      try {
        final map = jsonDecode(stored) as Map<String, dynamic>;
        final id = Identity(unb64(map['priv'] as String), unb64(map['pub'] as String));
        if (id.publicB64 == serverPub) {
          _id = id;
          state = E2eeState.ready;
          return state;
        }
      } catch (_) {}
      await _store.delete(_storeKey(uid));
    }
    state = E2eeState.locked;
    return state;
  }

  Future<void> _remember(Identity id) => _store.write(_storeKey(_uid!), jsonEncode({'priv': b64(id.privateKey), 'pub': id.publicB64}));

  Future<void> _publish(Identity id, String passphrase, {String? recoveryCode}) async {
    final wrapped = await wrapIdentity(id, passphrase);
    final row = <String, dynamic>{
      'user_id': _uid,
      'wrapped': wrapped,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    if (recoveryCode != null) {
      // A second, independent wrapping of the same identity under the code the
      // device generated. The server holds both and can open neither.
      row['recovery'] = await wrapIdentity(id, normalizeRecoveryCode(recoveryCode), iterations: recoveryIterations);
    }
    await _db.from('key_backups').upsert(row);
    await _db.from('profiles').update({'public_key': id.publicB64}).eq('id', _uid!);
    _id = id;
    await _remember(id);
    state = E2eeState.ready;
  }

  /// First time: makes the identity, stores it wrapped by the passphrase, and
  /// adds the recovery wrapping. Returns the code, which the caller shows once
  /// and never sends anywhere: losing it costs nothing until the passphrase is
  /// forgotten, and then it is the only way back to the same identity.
  Future<String> setup(String passphrase) async {
    if (!passphraseOk(passphrase)) throw ArgumentError('passphrase too short');
    if (_uid == null) throw const E2eeNotReady('signed out');
    final code = generateRecoveryCode();
    await _publish(await Identity.generate(), passphrase, recoveryCode: code);
    return code;
  }

  /// A new device: opens the backup. Throws when the passphrase is wrong.
  Future<void> unlock(String passphrase) async {
    final uid = _uid ?? (throw const E2eeNotReady('signed out'));
    final row = await _db.from('key_backups').select('wrapped').eq('user_id', uid).single();
    final id = await unwrapIdentity(Map<String, dynamic>.from(row['wrapped'] as Map), passphrase);
    _id = id;
    await _remember(id);
    state = E2eeState.ready;
  }

  /// Passphrase forgotten: a new identity replaces the old one. Messages that
  /// only the old key could open stay closed to this account until another
  /// member seals the chat keys to the new key (it happens when they open the
  /// chat).
  Future<String> reset(String newPassphrase) async {
    if (!passphraseOk(newPassphrase)) throw ArgumentError('passphrase too short');
    final uid = _uid ?? (throw const E2eeNotReady('signed out'));
    await _db.from('conversation_keys').delete().eq('user_id', uid);
    _keys.clear();
    _plain.clear();
    _current.clear();
    _ensuredAt.clear();
    // A new identity, so the old recovery wrapping is replaced: an old code must
    // never be able to bring back a key this account has abandoned.
    final code = generateRecoveryCode();
    await _publish(await Identity.generate(), newPassphrase, recoveryCode: code);
    return code;
  }

  /// Whether this account has a recovery wrapping at all, so the screen that
  /// offers recovery can stay out of the way when there is nothing to recover
  /// with. A read that fails answers false: no option is better than a dead one.
  Future<bool> hasRecoveryCode() async {
    final uid = _uid;
    if (uid == null) return false;
    try {
      final row = await _db.from('key_backups').select('recovery').eq('user_id', uid).maybeSingle();
      return row?['recovery'] != null;
    } catch (_) {
      return false;
    }
  }

  /// Passphrase forgotten, recovery code in hand: the same identity comes back,
  /// so every message sealed to this device before the reset opens again. The
  /// recovery wrapping stays as it was, so the same code keeps working.
  Future<void> recoverWithCode(String code, String newPassphrase) async {
    if (!passphraseOk(newPassphrase)) throw ArgumentError('passphrase too short');
    final uid = _uid ?? (throw const E2eeNotReady('signed out'));
    final row = await _db.from('key_backups').select('recovery').eq('user_id', uid).single();
    final rec = row['recovery'];
    if (rec == null) throw const E2eeNotReady('no recovery code was made for this account');
    final id = await unwrapIdentity(Map<String, dynamic>.from(rec as Map), normalizeRecoveryCode(code));
    await _publish(id, newPassphrase);
  }

  Future<void> changePassphrase(String oldPassphrase, String newPassphrase) async {
    if (!passphraseOk(newPassphrase)) throw ArgumentError('passphrase too short');
    final uid = _uid ?? (throw const E2eeNotReady('signed out'));
    final row = await _db.from('key_backups').select('wrapped').eq('user_id', uid).single();
    final id = await unwrapIdentity(Map<String, dynamic>.from(row['wrapped'] as Map), oldPassphrase);
    await _db.from('key_backups').update({'wrapped': await wrapIdentity(id, newPassphrase), 'updated_at': DateTime.now().toUtc().toIso8601String()}).eq('user_id', uid);
  }

  // ---------- chat keys ----------

  Future<void> _loadMyKeys(String conv) async {
    final id = _id;
    final uid = _uid;
    if (id == null || uid == null) return;
    _loadedAt[conv] = DateTime.now();
    final rows = await _db.from('conversation_keys').select('version,sealed').eq('conversation_id', conv).eq('user_id', uid);
    final map = _keys.putIfAbsent(conv, () => {});
    for (final r in rows) {
      final v = r['version'] as int;
      if (map.containsKey(v)) continue;
      try {
        map[v] = await openSealedTo(id, r['sealed'] as String, aad: _wrapAad(conv, v, uid));
      } catch (_) {
        // sealed to an older identity of mine: cannot open, skip
      }
    }
  }

  Future<Uint8List?> keyFor(String conv, int version, {bool refresh = true}) async {
    final have = _keys[conv]?[version];
    if (have != null) return have;
    if (!refresh) return null;
    final at = _loadedAt[conv];
    if (at != null && DateTime.now().difference(at) < const Duration(seconds: 5)) return null;
    await _loadMyKeys(conv);
    return _keys[conv]?[version];
  }

  Future<void> _wrapFor(String conv, int version, Uint8List key, Iterable<String> users, Map<String, String> pubs) async {
    final rows = <Map<String, dynamic>>[];
    for (final u in users) {
      final pub = pubs[u];
      if (pub == null) continue;
      rows.add({'conversation_id': conv, 'version': version, 'user_id': u, 'sealed': await sealTo(pub, key, aad: _wrapAad(conv, version, u))});
    }
    if (rows.isNotEmpty) await _db.from('conversation_keys').insert(rows);
  }

  /// Makes sure the chat has a key this device can use, creating, replacing or
  /// handing out keys as needed. Returns the version to send with (0 = none).
  ///
  /// - No key yet: make version 1 for every member that has set up.
  /// - A member was removed: make a new version without them.
  /// - A member joined after the current version was made: make a new version
  ///   and seal it to everyone, so a newcomer reads only new messages. Handing
  ///   them older history is just sealing the older versions to them too
  ///   ([shareHistoryWith]).
  /// - A member who was there when the key was made lacks it (late setup, or a
  ///   reset): seal the versions this device holds to them.
  Future<int> ensureKeys(String conv, {bool force = false}) {
    final last = _ensuredAt[conv];
    final cached = _current[conv] ?? 0;
    if (!force && cached > 0 && last != null && DateTime.now().difference(last) < const Duration(seconds: 20)) {
      return Future.value(cached);
    }
    return _ensuring.putIfAbsent(conv, () async {
      try {
        return await _ensure(conv);
      } finally {
        _ensuring.remove(conv);
      }
    });
  }

  Future<int> _ensure(String conv) async {
    if (_id == null || _uid == null) throw const E2eeNotReady('locked');
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final st = await _db.rpc('chat_key_status', params: {'conv': conv});
        final row = Map<String, dynamic>.from((st is List ? st.first : st) as Map);
        final cur = row['current_version'] as int;
        final missing = ((row['missing'] as List?) ?? const []).cast<String>();
        final stale = row['stale'] == true;
        await _loadMyKeys(conv);
        final members = await _db.from('conversation_members').select('user_id,joined_at').eq('conversation_id', conv);
        final ids = members.map((m) => m['user_id'] as String).toList();
        final pubs = await _pubKeys(ids);

        if (cur == 0) {
          final key = newChatKey();
          await _wrapFor(conv, 1, key, ids, pubs);
          _keys.putIfAbsent(conv, () => {})[1] = key;
          _current[conv] = 1;
        } else if (_keys[conv]?[cur] == null) {
          // I hold no key for the current version: another member has to hand it over.
          _current[conv] = 0;
          _ensuredAt[conv] = DateTime.now();
          return 0;
        } else {
          final madeAt = DateTime.tryParse((row['current_at'] ?? '') as String)?.toUtc();
          final joined = {for (final m in members) m['user_id'] as String: DateTime.tryParse(m['joined_at'] as String)?.toUtc()};
          final newcomers = missing.where((u) => madeAt != null && joined[u] != null && joined[u]!.isAfter(madeAt)).toList();
          if (stale || newcomers.isNotEmpty) {
            final key = newChatKey();
            final v = cur + 1;
            await _wrapFor(conv, v, key, ids, pubs);
            _keys.putIfAbsent(conv, () => {})[v] = key;
            _current[conv] = v;
          } else {
            _current[conv] = cur;
            for (final u in missing) {
              await _sealHeld(conv, u, pubs);
            }
          }
        }
        _ensuredAt[conv] = DateTime.now();
        return _current[conv] ?? 0;
      } on PostgrestException {
        // Another member made the same key first: read again and use theirs.
        if (attempt == 1) rethrow;
        _ensuredAt.remove(conv);
      }
    }
    return 0;
  }

  Future<void> _sealHeld(String conv, String userId, Map<String, String> pubs) async {
    if (pubs[userId] == null) return;
    for (final e in (_keys[conv] ?? {}).entries) {
      // A member cannot see rows sealed to others, so try and skip what exists.
      try {
        await _wrapFor(conv, e.key, e.value, [userId], pubs);
      } on PostgrestException catch (err) {
        if (err.code != '23505') rethrow;
      }
    }
  }

  /// Public keys as the server holds them: my own from profiles_me, everyone
  /// else from profiles_public (the table itself no longer grants public_key).
  /// A refused read yields no keys instead of failing the whole call.
  Future<Map<String, String>> _pubKeys(List<String> ids) async {
    if (ids.isEmpty) return const {};
    final out = <String, String>{};
    final me = _db.auth.currentUser?.id;
    if (me != null && ids.contains(me)) {
      try {
        final row = await _db.from('profiles_me').select('id,public_key').eq('id', me).maybeSingle();
        final mine = row?['public_key'] as String?;
        if (mine != null) out[me] = mine;
      } catch (e, st) {
        LamLog.instance.record('e2ee pubkey own row', e, st);
      }
    }
    var rest = ids.where((id) => !out.containsKey(id)).toList();
    // profiles_public is the intended source; the table itself is a fallback so
    // the client works whichever of the two the server currently grants.
    for (final table in const ['profiles_public', 'profiles']) {
      if (rest.isEmpty) break;
      try {
        final rows = await _db.from(table).select('id,public_key').inFilter('id', rest);
        for (final p in rows) {
          if (p['public_key'] != null) out[p['id'] as String] = p['public_key'] as String;
        }
        rest = rest.where((id) => !out.containsKey(id)).toList();
      } catch (e, st) {
        LamLog.instance.record('e2ee pubkey from $table', e, st);
      }
    }
    return out;
  }

  /// The "share history" choice for one member: seals every older version to them.
  Future<void> shareHistoryWith(String conv, String userId) async {
    await _loadMyKeys(conv);
    final pubs = await _pubKeys([userId]);
    await _sealHeld(conv, userId, pubs);
  }

  // ---------- messages ----------

  Future<({Uint8List key, int version})> _sendKey(String conv) async {
    if (!ready) throw const E2eeNotReady('locked');
    final v = await ensureKeys(conv);
    final key = v == 0 ? null : await keyFor(conv, v);
    if (key == null) throw const E2eeNotReady('no chat key yet');
    return (key: key, version: v);
  }

  Future<String> encryptText(String conv, String sender, String text) async {
    final k = await _sendKey(conv);
    return sealText(k.key, k.version, text, conv, sender);
  }

  Future<Uint8List> encryptFile(String conv, String sender, Uint8List bytes) async {
    final k = await _sendKey(conv);
    return sealFile(k.key, k.version, bytes, conv, sender);
  }

  Future<Uint8List> decryptFile(String conv, String sender, Uint8List data) async {
    final v = sealedFileVersion(data);
    if (v == null) return data; // stored before encryption existed
    final key = await keyFor(conv, v);
    if (key == null) throw const E2eeNotReady('no key for this file');
    return openFile(key, data, conv, sender);
  }

  /// Returns the row with its text opened. A row that cannot be opened keeps an
  /// empty body and is marked `_e2e: locked`.
  Future<Map<String, dynamic>> openRow(Map<String, dynamic> row) async {
    final kind = row['kind'] as String? ?? 'text';
    final body = (row['body'] as String?) ?? '';
    if (!sealedKinds.contains(kind) || !Envelope.looksLike(body)) return row;
    final id = row['id'];
    if (id is int) {
      final c = _plain[id];
      if (c != null && c.key == body) return {...row, 'body': c.value};
    }
    final env = Envelope.parse(body);
    final conv = row['conversation_id'] as String;
    final sender = (row['sender_id'] as String?) ?? '';
    if (env != null && _id != null) {
      try {
        final key = await keyFor(conv, env.version);
        if (key != null) {
          final text = utf8.decode(await openBytes(key, env.sealed, messageAad(conv, sender)));
          if (id is int) _plain[id] = MapEntry(body, text);
          return {...row, 'body': text};
        }
      } catch (e, st) {
        LamLog.instance.record('e2ee open failed', e, st);
      }
    }
    // Locked means this device holds no key for that version, which is either a
    // version never sealed to us (a member who joined later, until someone
    // shares history) or a gap worth knowing about. Name it in the log so the
    // mirror is not silent about a message that will not open.
    final gap = '$conv|${env?.version}';
    if (_loggedGaps.add(gap)) {
      LamLog.instance.record('e2ee no key version', 'conv=$conv version=${env?.version} id=$id');
    }
    return {...row, 'body': '', '_e2e': 'locked'};
  }

  Future<List<Map<String, dynamic>>> openRows(List<Map<String, dynamic>> rows) async {
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      out.add(await openRow(Map<String, dynamic>.from(r)));
    }
    return out;
  }

  /// A person's public key as the server holds it, for the safety code.
  Future<String?> publicKeyOf(String userId) async {
    return (await _pubKeys([userId]))[userId];
  }
}
