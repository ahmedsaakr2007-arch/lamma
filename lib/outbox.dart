/// A durable, sealed outbox for messages the server has not accepted yet.
///
/// Why sealed: an unsent message is still a private message. The text is sealed
/// with AES-256-GCM under a random key kept in the platform key store, the same
/// primitives the private local copy uses, so nothing readable from this outbox
/// ever reaches browser storage or a plain file. The caveat is deliberate: the
/// key sits in the same key store as the rest of the app's keys, so this
/// protects the text at rest, not from someone who already holds that key.
///
/// Two states, because they mean different things to the person waiting:
///  * retrying - the send may still succeed: no answer, a timeout, 429, a 5xx,
///    or keys that have not loaded yet. The retry loop keeps trying.
///  * notSent  - the server refused it in a way a retry cannot fix (a 4xx, or
///    the encryption trigger rejecting the body). Retrying forever would be the
///    app pretending to work, so the loop stops and offers a resend.
library;

import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'local_copy.dart' show KeyStore;

enum OutboxState { retrying, notSent }

class OutboxItem {
  OutboxItem({
    required this.id,
    required this.conversationId,
    required this.text,
    required this.state,
    required this.createdAt,
    this.replyTo,
  });

  final String id;
  final String conversationId;
  final String text;
  final int? replyTo;
  final DateTime createdAt;
  OutboxState state;

  Map<String, dynamic> toMap() => {
        'id': id,
        'c': conversationId,
        't': text,
        'r': replyTo,
        's': state.name,
        'at': createdAt.toIso8601String(),
      };

  static OutboxItem fromMap(Map<String, dynamic> m) => OutboxItem(
        id: m['id'] as String,
        conversationId: m['c'] as String,
        text: m['t'] as String,
        replyTo: m['r'] as int?,
        state: OutboxState.values.firstWhere((s) => s.name == m['s'], orElse: () => OutboxState.retrying),
        createdAt: DateTime.tryParse(m['at'] as String? ?? '') ?? DateTime.now(),
      );
}

/// Where the sealed blob is kept. The web keeps it in browser storage, the
/// phone in the platform key store; both only ever see ciphertext.
abstract class OutboxBackend {
  Future<String?> read();
  Future<void> write(String? value);
}

/// Which state a failed send belongs in. Kept pure so it can be tested without
/// a server.
OutboxState stateForFailure({int? httpStatus, bool rateLimited = false, bool cannotEncrypt = false}) {
  if (rateLimited) return OutboxState.retrying; // the server named its own wait
  if (cannotEncrypt) return OutboxState.retrying; // keys may arrive when it unlocks
  if (httpStatus == null) return OutboxState.retrying; // no answer at all: offline
  if (httpStatus == 408 || httpStatus == 429) return OutboxState.retrying;
  if (httpStatus >= 500) return OutboxState.retrying;
  if (httpStatus >= 400) return OutboxState.notSent;
  return OutboxState.retrying;
}

class SealedOutbox {
  SealedOutbox(this._backend, this._keys, {this.account = ''});

  final OutboxBackend _backend;
  final KeyStore _keys;
  /// Which account's queue this is; one queue per account, never shared.
  final String account;
  final _aes = AesGcm.with256bits();

  /// True when the last [load] had to throw away a queue it could not open.
  bool _lostOnOpen = false;

  /// Hands the "your queued messages were lost" notice to the screen once.
  /// The caller says it with the same words as a message that could not be
  /// sent, so nothing disappears without the person being told.
  bool takeLostNotice() {
    final v = _lostOnOpen;
    _lostOnOpen = false;
    return v;
  }
  final _rand = Random.secure();

  String get _keyName => 'lamma_outbox_key:$account';

  Future<SecretKey> _key() async {
    final existing = await _keys.read(_keyName);
    if (existing != null && existing.isNotEmpty) {
      return SecretKey(base64Decode(existing));
    }
    final fresh = await _aes.newSecretKey();
    final bytes = await fresh.extractBytes();
    await _keys.write(_keyName, base64Encode(bytes));
    return fresh;
  }

  Future<List<OutboxItem>> load() async {
    final blob = await _backend.read();
    if (blob == null || blob.isEmpty) return [];
    try {
      final outer = jsonDecode(blob) as Map<String, dynamic>;
      final box = SecretBox(
        base64Decode(outer['c'] as String),
        nonce: base64Decode(outer['n'] as String),
        mac: Mac(base64Decode(outer['m'] as String)),
      );
      final clear = await _aes.decrypt(box, secretKey: await _key());
      final list = jsonDecode(utf8.decode(clear)) as List;
      return list.map((e) => OutboxItem.fromMap(Map<String, dynamic>.from(e as Map))).toList();
    } catch (_) {
      // A blob that cannot be opened is not worth keeping: it can only be a key
      // that is gone, and showing a wrong message would be worse. Dropping it
      // in silence would be the same fault one layer down, so the screen is
      // told once, in the same words as any other lost send.
      _lostOnOpen = true;
      await _backend.write(null);
      return [];
    }
  }

  Future<void> _save(List<OutboxItem> items) async {
    if (items.isEmpty) {
      await _backend.write(null);
      return;
    }
    final clear = utf8.encode(jsonEncode(items.map((e) => e.toMap()).toList()));
    final box = await _aes.encrypt(clear, secretKey: await _key());
    await _backend.write(jsonEncode({
      'v': 1,
      'n': base64Encode(box.nonce),
      'c': base64Encode(box.cipherText),
      'm': base64Encode(box.mac.bytes),
    }));
  }

  Future<List<OutboxItem>> add(OutboxItem item) async {
    final items = await load();
    items.add(item);
    await _save(items);
    return items;
  }

  Future<List<OutboxItem>> markNotSent(String id) async {
    final items = await load();
    for (final it in items) {
      if (it.id == id) it.state = OutboxState.notSent;
    }
    await _save(items);
    return items;
  }

  Future<List<OutboxItem>> remove(String id) async {
    final items = await load();
    items.removeWhere((it) => it.id == id);
    await _save(items);
    return items;
  }

  /// Retry hands the item back to the loop after a person asked for it.
  Future<List<OutboxItem>> retry(String id) async {
    final items = await load();
    for (final it in items) {
      if (it.id == id) it.state = OutboxState.retrying;
    }
    await _save(items);
    return items;
  }

  String newId() {
    final n = DateTime.now().microsecondsSinceEpoch;
    // 2^31-1: the largest bound nextInt accepts on every platform, the web
    // included. A wider bound throws there and the queue would lose the send.
    final r = _rand.nextInt(0x7fffffff).toRadixString(16);
    return '$n-$r';
  }
}

/// The sealed queue kept in the platform key store, one slot per account.
///
/// On the web that store is browser storage wrapped by the browser's own
/// crypto, and on the phone it is the Android keystore, so the ciphertext is
/// the only thing either of them ever holds.
class KeyStoreOutboxBackend implements OutboxBackend {
  KeyStoreOutboxBackend(this._keys, {this.account = ''});

  final KeyStore _keys;
  final String account;

  String get _slot => 'lamma_outbox:$account';

  @override
  Future<String?> read() => _keys.read(_slot);

  @override
  Future<void> write(String? value) async {
    if (value == null || value.isEmpty) {
      await _keys.delete(_slot);
    } else {
      await _keys.write(_slot, value);
    }
  }
}
