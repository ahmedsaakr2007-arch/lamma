/// End-to-end encryption primitives for Lamma. Pure functions only: no network,
/// no storage. The server only ever sees what these functions output.
///
/// - A chat has one random 256-bit key per version.
/// - Messages and files are sealed with AES-256-GCM under that key. The
///   additional data binds each ciphertext to its chat and sender.
/// - The chat key is handed to each member sealed to their X25519 public key
///   (a fresh ephemeral key per wrap, HKDF-SHA256, AES-256-GCM).
/// - A member's private key is backed up on the server only after wrapping it
///   with a key derived from their own passphrase (PBKDF2-HMAC-SHA256).
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

const envelopePrefix = 'e2e1:';
const pbkdf2Iterations = 310000;

final _aes = AesGcm.with256bits();
final _x25519 = X25519();
final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

final _rng = Random.secure();
Uint8List randomBytes(int n) => Uint8List.fromList(List<int>.generate(n, (_) => _rng.nextInt(256)));

String b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
Uint8List unb64(String s) => Uint8List.fromList(base64Url.decode(base64Url.normalize(s)));

/// A parsed message envelope.
class Envelope {
  const Envelope(this.version, this.sealed);
  final int version;
  final Uint8List sealed;

  static bool looksLike(String body) => body.startsWith(envelopePrefix);

  String encode() => '$envelopePrefix$version:${b64(sealed)}';

  static Envelope? parse(String body) {
    if (!looksLike(body)) return null;
    final rest = body.substring(envelopePrefix.length);
    final i = rest.indexOf(':');
    if (i < 1) return null;
    final v = int.tryParse(rest.substring(0, i));
    if (v == null || v < 1) return null;
    try {
      return Envelope(v, unb64(rest.substring(i + 1)));
    } catch (_) {
      return null;
    }
  }
}

/// Context that a ciphertext is bound to. A message copied into another chat or
/// under another sender fails to open.
List<int> messageAad(String conversationId, String senderId) => utf8.encode('lamma1|msg|$conversationId|$senderId');
List<int> fileAad(String conversationId, String senderId) => utf8.encode('lamma1|file|$conversationId|$senderId');

/// Seals bytes under a chat key. Output is nonce(12) + ciphertext + tag(16).
Future<Uint8List> sealBytes(Uint8List key, List<int> plain, List<int> aad) async {
  final box = await _aes.encrypt(plain, secretKey: SecretKey(key), nonce: randomBytes(12), aad: aad);
  return Uint8List.fromList(box.concatenation());
}

Future<Uint8List> openBytes(Uint8List key, Uint8List sealed, List<int> aad) async {
  final box = SecretBox.fromConcatenation(sealed, nonceLength: 12, macLength: 16);
  return Uint8List.fromList(await _aes.decrypt(box, secretKey: SecretKey(key), aad: aad));
}

Future<String> sealText(Uint8List key, int version, String text, String conversationId, String senderId) async =>
    Envelope(version, await sealBytes(key, utf8.encode(text), messageAad(conversationId, senderId))).encode();

/// Returns null when the body is not an envelope, throws when it is one that
/// does not open (wrong key, wrong chat, wrong sender, tampered).
Future<String?> openText(Uint8List Function(int version) keyFor, String body, String conversationId, String senderId) async {
  final env = Envelope.parse(body);
  if (env == null) return null;
  final plain = await openBytes(keyFor(env.version), env.sealed, messageAad(conversationId, senderId));
  return utf8.decode(plain);
}

/// A member's long-term identity: an X25519 key pair.
class Identity {
  Identity(this.privateKey, this.publicKey);
  final Uint8List privateKey; // 32 bytes
  final Uint8List publicKey; // 32 bytes

  String get publicB64 => b64(publicKey);

  static Future<Identity> generate() async {
    final pair = await _x25519.newKeyPair();
    final data = await pair.extract();
    return Identity(Uint8List.fromList(await data.extractPrivateKeyBytes()), Uint8List.fromList(data.publicKey.bytes));
  }

  SimpleKeyPairData get _pair => SimpleKeyPairData(privateKey, publicKey: SimplePublicKey(publicKey, type: KeyPairType.x25519), type: KeyPairType.x25519);
}

Future<SecretKey> _wrapKey(SecretKey shared, List<int> ephPub, List<int> recipientPub) =>
    _hkdf.deriveKey(secretKey: shared, nonce: [...ephPub, ...recipientPub], info: utf8.encode('lamma1|wrap'));

/// Seals a secret (a chat key) to a public key. Output: ephPub(32) + nonce + ct + tag.
Future<String> sealTo(String recipientPublicB64, Uint8List secret, {List<int> aad = const []}) async {
  final recipient = unb64(recipientPublicB64);
  final eph = await _x25519.newKeyPair();
  final ephPub = (await eph.extractPublicKey()).bytes;
  final shared = await _x25519.sharedSecretKey(keyPair: eph, remotePublicKey: SimplePublicKey(recipient, type: KeyPairType.x25519));
  final key = await _wrapKey(shared, ephPub, recipient);
  final box = await _aes.encrypt(secret, secretKey: key, nonce: randomBytes(12), aad: aad);
  return b64([...ephPub, ...box.concatenation()]);
}

Future<Uint8List> openSealedTo(Identity me, String sealedB64, {List<int> aad = const []}) async {
  final all = unb64(sealedB64);
  if (all.length < 32 + 12 + 16) throw const FormatException('sealed key too short');
  final ephPub = all.sublist(0, 32);
  final shared = await _x25519.sharedSecretKey(keyPair: me._pair, remotePublicKey: SimplePublicKey(ephPub, type: KeyPairType.x25519));
  final key = await _wrapKey(shared, ephPub, me.publicKey);
  final box = SecretBox.fromConcatenation(all.sublist(32), nonceLength: 12, macLength: 16);
  return Uint8List.fromList(await _aes.decrypt(box, secretKey: key, aad: aad));
}

/// The identity private key, wrapped with a key derived from a passphrase.
/// This JSON is what the server stores; it is useless without the passphrase.
Future<Map<String, dynamic>> wrapIdentity(Identity id, String passphrase, {int iterations = pbkdf2Iterations}) async {
  final salt = randomBytes(16);
  final key = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256).deriveKeyFromPassword(password: passphrase, nonce: salt);
  final box = await _aes.encrypt(id.privateKey, secretKey: key, nonce: randomBytes(12), aad: id.publicKey);
  return {'v': 1, 'it': iterations, 'salt': b64(salt), 'ct': b64(box.concatenation()), 'pub': id.publicB64};
}

/// Throws when the passphrase is wrong.
Future<Identity> unwrapIdentity(Map<String, dynamic> wrapped, String passphrase) async {
  if (wrapped['v'] != 1) throw const FormatException('unknown backup version');
  final iterations = wrapped['it'] as int;
  if (iterations < 100000 || iterations > 5000000) throw const FormatException('bad iteration count');
  final salt = unb64(wrapped['salt'] as String);
  final pub = unb64(wrapped['pub'] as String);
  final key = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256).deriveKeyFromPassword(password: passphrase, nonce: salt);
  final box = SecretBox.fromConcatenation(unb64(wrapped['ct'] as String), nonceLength: 12, macLength: 16);
  final priv = await _aes.decrypt(box, secretKey: key, aad: pub);
  return Identity(Uint8List.fromList(priv), pub);
}

/// The recovery code: a second, independent wrapping of the same identity key,
/// made under a code the device generates and shows once. 128 bits from the OS
/// RNG, written in Crockford base32 without the letters that read as digits,
/// grouped in fours so a person can copy it off a screen.
///
/// The KDF is deliberately slower than the passphrase's: a code is short enough
/// that guessing it has to be made expensive.
const recoveryIterations = 620000;

const _codeAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

String generateRecoveryCode() {
  final bytes = randomBytes(26);
  final buf = StringBuffer();
  for (var i = 0; i < 26; i++) {
    if (i > 0 && i % 4 == 0) buf.write('-');
    buf.write(_codeAlphabet[bytes[i] % 32]);
  }
  return buf.toString();
}

/// What the KDF sees: upper case, no separators, and the letters that get
/// misread mapped onto the digits they look like, so a code typed back with a
/// stray space or a lower-case i still opens.
String normalizeRecoveryCode(String raw) {
  final up = raw.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
  return up.replaceAll('I', '1').replaceAll('L', '1').replaceAll('O', '0');
}

/// Short code two people can read to each other to check they hold the same
/// public keys (protects against the server swapping a key).
Future<String> safetyCode(String publicA, String publicB) async {
  final pair = [publicA, publicB]..sort();
  final digest = await Sha256().hash(utf8.encode('lamma1|safety|${pair[0]}|${pair[1]}'));
  final bytes = digest.bytes;
  final groups = <String>[];
  for (var i = 0; i < 6; i++) {
    final n = (bytes[i * 2] << 8 | bytes[i * 2 + 1]) % 100000;
    groups.add(n.toString().padLeft(5, '0'));
  }
  return groups.join(' ');
}

/// Passphrase rule: at least 10 characters.
bool passphraseOk(String p) => p.trim().length >= 10;

Uint8List newChatKey() => randomBytes(32);
