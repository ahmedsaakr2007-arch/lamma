/// Lamma server client.
///
/// The backend is Supabase (Postgres + Auth + Realtime + Storage). The app talks
/// to it with the public anon key; row level security on the server decides what
/// each account may read or write.
///
/// Identity: a phone number typed by the user, normalised to E.164. It is not
/// verified by SMS, because SMS costs money and this project stays on free tiers.
/// The number is the identity, not a proof of ownership.
library;

import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:supabase_flutter/supabase_flutter.dart';

import 'db_impl_native.dart' if (dart.library.js_interop) 'db_impl_web.dart' as dbimpl;
import 'e2e.dart' show envelopePrefix;
import 'e2e_session.dart';
import 'local_copy.dart';
import 'diagnostics.dart';
import 'env_guard.dart';

/// Which project this build talks to comes from --dart-define with no
/// defaults; the values and their compile-time guard are in env_guard.dart, so
/// a copy of the tree carries no hardcoded database of its own.
///
/// A deploy must pass both defines; the values and their compile-time guard
/// live in env_guard.dart, and the served bundle is checked for the project ref
/// before anyone signs in.

/// Largest attachment the free storage plan will take per file.
const maxAttachmentBytes = 25 * 1024 * 1024;

Future<void> initServer() async {
  // Referenced so nothing can tree-shake the compile-time guard away.
  envGuard;
  // Second line of defence: if the compile-time guard ever stops failing the
  // build, refuse to connect rather than fall back to any project.
  final missing = <String>[
    if (supabaseUrl.isEmpty) 'SUPABASE_URL',
    if (supabaseAnonKey.isEmpty) 'SUPABASE_ANON_KEY',
  ];
  if (missing.isNotEmpty) {
    throw StateError(
      'No Supabase environment declared: ${missing.join(' and ')} '
      '${missing.length == 1 ? 'is' : 'are'} missing. '
      'Pass --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co and '
      '--dart-define=SUPABASE_ANON_KEY=<that project anon key>.',
    );
  }
  await Supabase.initialize(url: supabaseUrl, anonKey: supabaseAnonKey);
}

SupabaseClient get sb => Supabase.instance.client;

/// Egypt by default (the app is for his classmates), anything already in
/// international form is kept as typed.
String normalisePhone(String raw) {
  final digits = raw.replaceAll(RegExp(r'[^0-9+]'), '');
  if (digits.startsWith('+')) return digits;
  if (digits.startsWith('00')) return '+${digits.substring(2)}';
  if (digits.startsWith('0')) return '+20${digits.substring(1)}';
  if (digits.startsWith('20')) return '+$digits';
  return '+$digits';
}

/// Columns clients may read from public.profiles. phone_e164, username and
/// public_key are no longer granted to the client: the signed-in user's own
/// full row comes from profiles_me, and other people's usernames come from the
/// find_by_username and search_profiles functions.
const profileCols = 'id,display_name,avatar_url,status_text,last_seen_at,created_at';

/// Other people's rows come from this view: the table itself no longer grants
/// phone_e164, username or public_key to the client.
const publicProfileTable = 'profiles_public';

/// Everything profiles_me returns for the signed-in user.
const myProfileCols = 'id,phone_e164,display_name,avatar_url,status_text,last_seen_at,created_at,username,public_key';

final usernamePattern = RegExp(r'^[a-z0-9_]{3,20}$');

String emailForPhone(String phoneE164) => '${phoneE164.replaceAll('+', '')}@phone.lamma.app';

/// Raised when an emailed sign-in code is wrong, carrying how many tries are
/// left so the screen can count down instead of showing a bare error.
class BadCodeException implements Exception {
  BadCodeException(this.left);
  final int left;
}

class Profile {
  Profile({required this.id, this.phone, this.username, required this.name, this.avatarUrl, this.statusText, this.lastSeenAt});

  final String id;
  final String? phone;
  final String? username;
  final String name;
  final String? avatarUrl;
  final String? statusText;
  final DateTime? lastSeenAt;

  factory Profile.fromMap(Map<String, dynamic> m) => Profile(
        id: m['id'] as String,
        phone: m['phone_e164'] as String?,
        username: m['username'] as String?,
        name: (m['display_name'] as String?) ?? '',
        avatarUrl: m['avatar_url'] as String?,
        statusText: m['status_text'] as String?,
        lastSeenAt: m['last_seen_at'] == null ? null : DateTime.tryParse(m['last_seen_at'] as String)?.toLocal(),
      );
}

class Member {
  Member({required this.userId, required this.role, required this.lastRead, required this.muted, required this.pinned, required this.archived});

  final String userId;
  final String role;
  final int lastRead;
  final bool muted;
  final bool pinned;
  final bool archived;

  bool get isAdmin => role == 'admin';

  factory Member.fromMap(Map<String, dynamic> m) => Member(
        userId: m['user_id'] as String,
        role: (m['role'] as String?) ?? 'member',
        lastRead: (m['last_read_message_id'] as int?) ?? 0,
        muted: (m['muted'] as bool?) ?? false,
        pinned: (m['pinned'] as bool?) ?? false,
        archived: (m['archived'] as bool?) ?? false,
      );
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.conversationId,
    required this.senderId,
    required this.kind,
    required this.body,
    required this.createdAt,
    this.mediaPath,
    this.mediaMime,
    this.mediaBytes,
    this.durationMs,
    this.replyToId,
    this.forwardedFrom,
    this.deletedForAll = false,
    this.locked = false,
    this.readBy = const {},
    this.reactions = const {},
    this.system,
  });

  final int id;
  final String conversationId;
  final String? senderId;
  final String kind;
  final String body;
  final DateTime createdAt;
  final String? mediaPath;
  final String? mediaMime;
  final int? mediaBytes;
  final int? durationMs;
  final int? replyToId;
  final String? forwardedFrom;
  final bool deletedForAll;

  /// Server-written system line payload (membership events). Null on normal messages.
  final Map<String, dynamic>? system;

  /// True when the content is sealed and this device has no key for it yet.
  final bool locked;
  final Set<String> readBy;
  final Map<String, Set<String>> reactions; // emoji -> user ids

  bool get isMedia => const {'image', 'video', 'voice', 'file'}.contains(kind);

  factory ChatMessage.fromMap(Map<String, dynamic> m) => ChatMessage(
        id: m['id'] as int,
        conversationId: m['conversation_id'] as String,
        senderId: m['sender_id'] as String?,
        kind: (m['kind'] as String?) ?? 'text',
        body: (m['body'] as String?) ?? '',
        createdAt: DateTime.parse(m['created_at'] as String).toLocal(),
        mediaPath: m['media_path'] as String?,
        mediaMime: m['media_mime'] as String?,
        mediaBytes: m['media_bytes'] as int?,
        durationMs: m['duration_ms'] as int?,
        replyToId: m['reply_to_id'] as int?,
        forwardedFrom: m['forwarded_from'] as String?,
        deletedForAll: (m['deleted_for_all'] as bool?) ?? false,
        locked: m['_e2e'] == 'locked',
        system: (m['system'] as Map?)?.cast<String, dynamic>(),
      );
}

class Chat {
  Chat({required this.id, required this.kind, this.title, required this.memberIds, required this.members, this.last, this.unread = 0, this.mine, this.createdBy, this.closedAt, this.roles = const {}});

  final String id;
  final String kind;
  final String? title;
  final List<String> memberIds;
  final Map<String, Profile> members;
  ChatMessage? last;
  int unread;
  Member? mine;
  final String? createdBy;
  final DateTime? closedAt;
  final Map<String, String> roles;

  bool get isGroup => kind == 'group';
  bool get isClosed => closedAt != null;
  bool isCreator(String me) => createdBy == me;
  /// Creator, or an admin of this chat. Only these can moderate.
  bool canModerate(String me) => isCreator(me) || roles[me] == 'admin';
  /// Only the creator may promote or demote admins.
  bool canChangeRoles(String me) => isCreator(me);

  String titleFor(String myId, String fallback) {
    if (isGroup) return (title == null || title!.isEmpty) ? fallback : title!;
    final other = memberIds.firstWhere((id) => id != myId, orElse: () => myId);
    return members[other]?.name ?? fallback;
  }

  Profile? otherProfile(String myId) {
    if (isGroup) return null;
    final other = memberIds.firstWhere((id) => id != myId, orElse: () => myId);
    return members[other];
  }
}

/// The server said "too many requests" and named how long to wait. Nothing in
/// the app retries before then: the wait is the server's, not a guess.
class RateLimited implements Exception {
  const RateLimited(this.wait);
  final Duration wait;

  /// Whole seconds, never below one, so a message can say a real number.
  int get seconds => wait.inSeconds < 1 ? 1 : wait.inSeconds;

  @override
  String toString() => 'RateLimited(${wait.inSeconds}s)';
}

class LammaApi {

  /// Until this moment the app must not call the server again.
  DateTime? _coolUntil;

  Duration get cooldownLeft {
    final until = _coolUntil;
    if (until == null) return Duration.zero;
    final left = until.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// Records a rate limit. Keeps the longest wait the server has given us.
  void _noteRateLimit(Duration wait) {
    final until = DateTime.now().add(wait);
    if (_coolUntil == null || until.isAfter(_coolUntil!)) _coolUntil = until;
    LamLog.instance.record('rate-limit', 'server asked for ${wait.inSeconds}s');
  }

  /// Fails fast, without a request, while the server's wait is still running.
  void _throwIfCooling() {
    final left = cooldownLeft;
    if (left > Duration.zero) throw RateLimited(left);
  }

  /// Pulls a Retry-After style number out of whatever the error carries.
  /// The client library does not expose response headers, so this reads the
  /// body/details when the server put the interval there, and otherwise uses
  /// the documented default for that surface.
  static Duration? _retryAfter(Object? details, {Duration? fallback}) {
    Object? raw = details;
    if (details is Map) {
      raw = details['retry_after'] ?? details['retryAfter'] ?? details['retry'] ?? details['message'];
    }
    if (raw != null) {
      final m = RegExp(r'([0-9]+)').firstMatch('$raw');
      if (m != null) {
        final secs = int.tryParse(m.group(1)!);
        if (secs != null && secs > 0 && secs <= 3600) return Duration(seconds: secs);
      }
    }
    return fallback;
  }

  /// Recognises the rate-limit shape of a PostgREST error.
  void noteIfRateLimited(Object e) {
    if (e is RateLimited) return;
    if (e is PostgrestException) {
      final code = e.code ?? '';
      final looksLimited = code == '429' || e.message.toLowerCase().contains('rate limit') || e.message.toLowerCase().contains('too many');
      if (looksLimited) _noteRateLimit(_retryAfter(e.details, fallback: const Duration(seconds: 30))!);
    }
  }

  LammaApi(this._db, {KeyStore? keyStore}) : _keyStore = keyStore ?? SecureKeyStore();

  final SupabaseClient _db;
  final KeyStore _keyStore;

  /// Keys and sealing for chat content. The server only ever sees ciphertext.
  late final E2eeSession e2ee = E2eeSession(_db, _keyStore);

  String? get userId => _db.auth.currentUser?.id;

  // ---------- accounts ----------

  /// Returns true when the project signed the user in straight away (email
  /// confirmation off). With confirmation on it returns false: the user has to
  /// open the link in the mail first.
  Future<bool> signUp({required String email, required String name, required String password}) async {
    final res = await _db.auth.signUp(
      email: email.trim().toLowerCase(),
      password: password,
      data: {'name': name.trim()},
      emailRedirectTo: kIsWeb ? Uri.base.origin : null,
    );
    if (res.user == null) throw Exception('signup_failed');
    return res.session != null;
  }

  // ---- passwordless sign-up: page 1 = email code, page 2 = complete the account ----

  Map<String, dynamic> get meta => Map<String, dynamic>.from(_db.auth.currentUser?.userMetadata ?? const {});
  String get authEmail => _db.auth.currentUser?.email ?? '';
  bool get hasPlaceholderEmail => authEmail.endsWith('@phone.lamma.app');

  /// Page 1: mails a 6 digit code to the address. The phone is typed, not
  /// verified; it travels in the user metadata and the sign-up trigger saves it.
  Future<void> sendSignupCode({required String email, required String phone}) async {
    await _codeCall({'action': 'request', 'purpose': 'signup', 'email': email.trim().toLowerCase(), 'phone': normalisePhone(phone)});
  }

  /// Calls the code function. The server keeps the code (hashed), counts wrong
  /// tries and kills the code at 5; the app only ever sees the outcome.
  Future<Map<String, dynamic>> _codeCall(Map<String, dynamic> body) async {
    _throwIfCooling();
    try {
      final res = await _db.functions.invoke('auth-code', body: body);
      return Map<String, dynamic>.from((res.data as Map?) ?? const {});
    } on FunctionException catch (e) {
      if (e.status == 429) _noteRateLimit(_retryAfter(e.details, fallback: const Duration(seconds: 60))!);
      final code = switch (e.status) {
        429 => 'over_email_send_rate_limit',
        409 => 'email_exists',
        400 => 'email_address_invalid',
        _ => 'send_failed',
      };
      throw AuthException('code_call_failed', statusCode: '${e.status}', code: code);
    }
  }

  AuthException? _codeStatus(Map<String, dynamic> r) {
    switch (r['status']) {
      case 'ok':
        return null;
      case 'locked':
        return AuthException('locked', code: 'code_locked');
      case 'expired':
        return AuthException('expired', code: 'otp_expired');
      case 'email_exists':
        return AuthException('exists', code: 'email_exists');
      default:
        return AuthException('bad', code: 'bad_code');
    }
  }

  /// Signs in with the code from the mail. Nothing arrives for a wrong address.
  Future<void> verifyEmailCode(String email, String code) async {
    final r = await _codeCall({'action': 'verify', 'email': email.trim().toLowerCase(), 'code': code.trim()});
    final bad = _codeStatus(r);
    if (bad != null) throw bad;
    await _db.auth.verifyOTP(tokenHash: r['token_hash'] as String, type: OtpType.magiclink);
  }

  /// Sets a new password for the signed-in account (used after a reset code).
  Future<void> setPassword(String password) async {
    await _db.auth.updateUser(UserAttributes(password: password));
  }

  /// Settings: checks the current password first, then sets the new one.
  Future<bool> changePassword(String current, String next) async {
    final email = _db.auth.currentUser?.email;
    if (email == null) return false;
    try {
      await _db.auth.signInWithPassword(email: email, password: current);
    } on AuthException {
      return false;
    }
    await _db.auth.updateUser(UserAttributes(password: next));
    return true;
  }

  /// Mails a code to an existing account (confirms an unconfirmed address).
  Future<void> sendConfirmCode(String email) async {
    await _codeCall({'action': 'request', 'purpose': 'login', 'email': email.trim().toLowerCase()});
  }

  /// Page 2. Returns false when the username is taken (nothing else changes).
  Future<bool> completeAccount({required String name, required String username, required String password}) async {
    final clean = username.trim().toLowerCase();
    if (await findByUsername(clean) != null) return false;
    await _db.auth.updateUser(UserAttributes(password: password, data: {'pw_set': true, 'email_ok': true, 'name': name.trim()}));
    await updateProfile(name: name.trim());
    return setUsername(clean);
  }

  /// Old phone accounts: attach a real email. A code goes to the new address.
  Future<void> startAddEmail(String email) async {
    await _codeCall({'action': 'request', 'purpose': 'email_change', 'email': email.trim().toLowerCase()});
  }

  Future<void> confirmAddEmail(String email, String code) async {
    final r = await _codeCall({'action': 'verify', 'email': email.trim().toLowerCase(), 'code': code.trim()});
    final bad = _codeStatus(r);
    if (bad != null) throw bad;
    await _db.auth.refreshSession();
    await _db.auth.updateUser(UserAttributes(data: {'email_ok': true}));
  }

  Future<void> markEmailOk() async {
    await _db.auth.updateUser(UserAttributes(data: {'email_ok': true}));
  }

  /// Creates the profile row only when the sign-up trigger has not already.
  Future<void> createProfileIfMissing(String name) async {
    final id = userId;
    if (id == null) return;
    await _db.from('profiles').upsert({'id': id, 'display_name': name.trim()}, ignoreDuplicates: true);
  }

  /// Accounts made before email sign-up: the phone number maps to a placeholder email.
  Future<void> signInPhone({required String phone, required String password}) async {
    await _db.auth.signInWithPassword(email: emailForPhone(normalisePhone(phone)), password: password);
  }

  /// Old phone+password sign-up, kept for the live build while the email-code
  /// sign-up waits for a mail sender. The phone maps to a placeholder address.
  Future<void> signUpLegacy({required String phone, required String name, required String password}) async {
    final e164 = normalisePhone(phone);
    final res = await _db.auth.signUp(email: emailForPhone(e164), password: password, data: {'phone': e164, 'name': name.trim()});
    final id = res.user?.id;
    if (id == null) throw Exception('signup_failed');
    await _db.from('profiles').upsert({'id': id, 'display_name': name.trim()}, ignoreDuplicates: false);
  }

  Future<void> signIn({required String email, required String password}) async {
    await _db.auth.signInWithPassword(email: email.trim().toLowerCase(), password: password);
  }

  Future<void> signOut() async {
    await closeLocalCopy();
    final uid = userId;
    if (uid != null) {
      try {
        await _keyStore.delete('lamma_e2e_identity_$uid');
      } catch (e, st) { LamLog.instance.record('api', e, st); }
    }
    e2ee.clear();
    await _db.auth.signOut();
  }

  Future<Profile?> myProfile() async {
    final id = userId;
    if (id == null) return null;
    final row = await _db.from('profiles_me').select(myProfileCols).eq('id', id).maybeSingle();
    return row == null ? null : Profile.fromMap(row);
  }

  // NOTE for anyone adding a write here: on TEST, authenticated holds only
  // column-level grants on public.profiles, so a PATCH that asks for the row
  // back (Prefer: return=representation, i.e. .update(...).select()) returns
  // 403 permission denied for table profiles. Updates without .select() work.
  Future<void> updateProfile({String? name, String? status, String? avatarUrl}) async {
    final id = userId;
    if (id == null) return;
    final patch = <String, dynamic>{};
    if (name != null) patch['display_name'] = name;
    if (status != null) patch['status_text'] = status;
    if (avatarUrl != null) patch['avatar_url'] = avatarUrl;
    if (patch.isEmpty) return;
    await _db.from('profiles').update(patch).eq('id', id);
  }

  Future<void> touchLastSeen() async {
    final id = userId;
    if (id == null) return;
    await _db.from('profiles').update({'last_seen_at': DateTime.now().toUtc().toIso8601String()}).eq('id', id);
  }

  /// Anyone registered can be found by number, because this is for a class.
  /// Exact username match only; no browsing, no email or phone search.
  Future<Profile?> findByUsername(String raw) async {
    final name = raw.trim().toLowerCase().replaceFirst('@', '');
    if (!usernamePattern.hasMatch(name)) return null;
    final rows = await _db.rpc('find_by_username', params: {'name': name}) as List;
    return rows.isEmpty ? null : Profile.fromMap(Map<String, dynamic>.from(rows.first as Map));
  }

  /// Returns false when the name is taken.
  Future<bool> setUsername(String raw) async {
    final id = userId;
    if (id == null) return false;
    final name = raw.trim().toLowerCase();
    try {
      await _db.from('profiles').update({'username': name}).eq('id', id);
      return true;
    } on PostgrestException catch (e) {
      if (e.code == '23505') return false;
      rethrow;
    }
  }

  Future<Profile> profileById(String id) async {
    final row = await _db.from(publicProfileTable).select(profileCols).eq('id', id).single();
    return Profile.fromMap(row);
  }

  // ---------- conversations ----------

  // ---------- private copy on the phone (app only, never on the web) ----------

  LocalCopy? _copy;
  String? _copyFor;
  Future<LocalCopy?>? _opening;
  String? _openingFor;

  /// One open at a time: concurrent callers share the same pending open, so two
  /// handles never exist for one file.
  Future<LocalCopy?> _localCopy() {
    final me = userId;
    if (kIsWeb || me == null) return Future.value(null);
    if (_copy != null && _copyFor == me) return Future.value(_copy);
    if (_opening != null && _openingFor == me) return _opening!;
    _openingFor = me;
    final f = _doOpen(me);
    if (_openingFor == me) _opening = f;
    return f;
  }

  Future<LocalCopy?> _doOpen(String me) async {
    try {
      await _copy?.close();
      _copy = null;
      _copy = await LocalCopy.open(
        userId: me,
        factory: dbimpl.factory,
        path: await dbimpl.dbPath(LocalCopy.fileNameFor(me)),
        keys: SecureKeyStore(),
      );
      _copyFor = me;
    } catch (e, st) {
      LamLog.instance.record('api', e, st);
      _copy = null;
    } finally {
      // Only clear the marker if it is still ours; another account may have
      // started its own open while this one was running.
      if (_openingFor == me) {
        _opening = null;
        _openingFor = null;
      }
    }
    return _copy;
  }

  /// Closes the open copy (sign out or account switch). The file stays, locked.
  Future<void> closeLocalCopy() async {
    try {
      await _opening;
      await _copy?.close();
    } catch (e, st) { LamLog.instance.record('api', e, st); }
    _copy = null;
    _copyFor = null;
  }

  /// Deletes this account's copy and its key from the phone.
  Future<void> eraseLocalCopy() async {
    final c = await _localCopy();
    if (c != null) await c.erase();
    _copy = null;
    _copyFor = null;
  }

  Future<String?> exportLocalCopy() async => (await _localCopy())?.exportJson();

  Future<int> localMessageCount() async => (await _localCopy())?.messageCount() ?? 0;

  Future<List<Chat>> loadChats() async {
    final me = userId;
    if (me == null) return <Chat>[];
    List<Map<String, dynamic>> convRows, allMembers, profiles;
    try {
      final memberRows = await _db.from('conversation_members').select().eq('user_id', me);
      if (memberRows.isEmpty) {
        try {
          await (await _localCopy())?.saveChats([]);
        } catch (e, st) { LamLog.instance.record('api', e, st); }
        return <Chat>[];
      }
      final ids = memberRows.map((r) => r['conversation_id'] as String).toList();
      final both = await Future.wait([
        _db.from('conversations').select().inFilter('id', ids),
        _db.from('conversation_members').select().inFilter('conversation_id', ids),
      ]);
      convRows = both[0];
      allMembers = both[1];
      final profileIds = allMembers.map((r) => r['user_id'] as String).toSet().toList();
      profiles = profileIds.isEmpty
          ? <Map<String, dynamic>>[]
          : await _db.from(publicProfileTable).select(profileCols).inFilter('id', profileIds);
      try {
        final snaps = [
          for (final c in convRows)
            {
              'conv': c,
              'members': allMembers.where((m) => m['conversation_id'] == c['id']).toList(),
              'profiles': profiles,
            }
        ];
        await (await _localCopy())?.saveChats(snaps);
      } catch (e, st) { LamLog.instance.record('api', e, st); }
    } catch (e) {
      // Offline or server down: show the private copy when there is one.
      final c = await _localCopy();
      final snaps = c == null ? <Map<String, dynamic>>[] : await c.loadChats();
      if (snaps.isEmpty) rethrow;
      convRows = [for (final s in snaps) Map<String, dynamic>.from(s['conv'] as Map)];
      allMembers = [for (final s in snaps) for (final m in s['members'] as List) Map<String, dynamic>.from(m as Map)];
      final seen = <String, Map<String, dynamic>>{};
      for (final s in snaps) {
        for (final pr in s['profiles'] as List) {
          seen[(pr as Map)['id'] as String] = Map<String, dynamic>.from(pr);
        }
      }
      profiles = seen.values.toList();
    }
    final byId = {for (final p in profiles) p['id'] as String: Profile.fromMap(p)};

    final chats = <Chat>[];
    for (final row in convRows) {
      final id = row['id'] as String;
      final members = allMembers.where((m) => m['conversation_id'] == id).toList();
      final mineRow = members.firstWhere((m) => m['user_id'] == me);
      chats.add(Chat(
        id: id,
        kind: (row['kind'] as String?) ?? 'direct',
        title: row['title'] as String?,
        memberIds: members.map((m) => m['user_id'] as String).toList(),
        members: byId,
        mine: Member.fromMap(mineRow),
        createdBy: row['created_by'] as String?,
        closedAt: row['closed_at'] == null ? null : DateTime.tryParse(row['closed_at'] as String),
        roles: {for (final m in members) m['user_id'] as String: ((m['role'] as String?) ?? 'member')},
      ));
    }
    return chats;
  }

  /// Last message and unread count for one chat. Called for the visible list.
  Future<void> hydrateChat(Chat chat, String myId) async {
    final lastRead = chat.mine?.lastRead ?? 0;
    try {
      final results = await Future.wait([
        _db.from('messages').select().eq('conversation_id', chat.id).order('id', ascending: false).limit(1),
        _db.from('messages').select('id').eq('conversation_id', chat.id).gt('id', lastRead).neq('sender_id', myId),
      ]);
      if (results[0].isNotEmpty) chat.last = ChatMessage.fromMap(await e2ee.openRow(Map<String, dynamic>.from(results[0].first)));
      chat.unread = results[1].length;
    } catch (e, st) {
      LamLog.instance.record('api', e, st);
      final c = await _localCopy();
      final local = c == null ? <Map<String, dynamic>>[] : await c.loadMessages(chat.id, limit: 1);
      if (local.isEmpty) rethrow;
      chat.last = ChatMessage.fromMap(local.last);
      chat.unread = 0;
    }
  }

  /// Last-read message id for every member of one conversation.
  Future<Map<String, int>> memberReads(String conversationId) async {
    final rows = await _db.from('conversation_members').select('user_id,last_read_message_id').eq('conversation_id', conversationId);
    return {for (final r in rows) r['user_id'] as String: (r['last_read_message_id'] as int?) ?? 0};
  }

  Future<String> openDirectWith(Profile other) async {
    final me = userId!;
    final mine = await _db.from('conversation_members').select('conversation_id').eq('user_id', me);
    final ids = mine.map((r) => r['conversation_id'] as String).toList();
    if (ids.isNotEmpty) {
      final theirMemberships = await _db.from('conversation_members').select('conversation_id').eq('user_id', other.id).inFilter('conversation_id', ids);
      if (theirMemberships.isNotEmpty) {
        final convIds = theirMemberships.map((r) => r['conversation_id'] as String).toList();
        final direct = await _db.from('conversations').select().inFilter('id', convIds).eq('kind', 'direct').limit(1);
        if (direct.isNotEmpty) return direct.first['id'] as String;
      }
    }
    final conv = await _db.from('conversations').insert({'kind': 'direct', 'created_by': me}).select().single();
    final id = conv['id'] as String;
    await _db.from('conversation_members').insert([
      {'conversation_id': id, 'user_id': me, 'role': 'admin'},
      {'conversation_id': id, 'user_id': other.id, 'role': 'member'},
    ]);
    await _prepareKeys(id);
    return id;
  }

  Future<String> createGroup(String title, List<String> memberIds) async {
    final me = userId!;
    final conv = await _db.from('conversations').insert({'kind': 'group', 'title': title, 'created_by': me}).select().single();
    final id = conv['id'] as String;
    await _db.from('conversation_members').insert([
      {'conversation_id': id, 'user_id': me, 'role': 'admin'},
      for (final m in memberIds) {'conversation_id': id, 'user_id': m, 'role': 'member'},
    ]);
    await _prepareKeys(id);
    return id;
  }

  Future<void> setMemberFlags(String conversationId, {bool? muted, bool? pinned, bool? archived}) async {
    final patch = <String, dynamic>{};
    if (muted != null) patch['muted'] = muted;
    if (pinned != null) patch['pinned'] = pinned;
    if (archived != null) patch['archived'] = archived;
    if (patch.isEmpty) return;
    await _db.from('conversation_members').update(patch).eq('conversation_id', conversationId).eq('user_id', userId!);
  }

  Future<void> setRole(String conversationId, String memberId, String role) async {
    await _db.from('conversation_members').update({'role': role}).eq('conversation_id', conversationId).eq('user_id', memberId);
  }

  /// Member rows for the group-info sheet, so the UI can show each role.
  Future<List<Map<String, dynamic>>> memberRows(String conversationId) async {
    final rows = await _db
        .from('conversation_members')
        .select()
        .eq('conversation_id', conversationId);
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  /// Closing a group stops new messages for everyone until it is reopened.
  Future<void> setClosed(String conversationId, bool closed) async {
    await _db.from('conversations').update({
      'closed_at': closed ? DateTime.now().toUtc().toIso8601String() : null,
      'closed_by': closed ? userId : null,
    }).eq('id', conversationId);
  }

  Future<void> removeMember(String conversationId, String memberId) async {
    await _db.from('conversation_members').delete().eq('conversation_id', conversationId).eq('user_id', memberId);
    // The removed person must not read what comes next: make a new chat key.
    if (memberId != userId) await _prepareKeys(conversationId, force: true);
  }

  /// Groups whose title matches [query], so a person can find one to join.
  Future<List<Map<String, dynamic>>> searchGroups(String query) async {
    final rows = await _db.rpc('search_groups', params: {'q': query.trim()}) as List;
    return rows.map((r) => Map<String, dynamic>.from(r as Map)).toList();
  }

  /// Joining a group is done by a server function because the member table only
  /// lets admins add people. Returns joined, already or notfound.
  Future<String> joinGroup(String conversationId) async {
    final res = await _db.rpc('join_group', params: {'conv': conversationId});
    final status = (res as String?) ?? '';
    if (status == 'joined') await _prepareKeys(conversationId);
    return status;
  }

  Future<void> addMember(String conversationId, String memberId) async {
    await _db.from('conversation_members').insert({
      'conversation_id': conversationId,
      'user_id': memberId,
      'role': 'member',
    });
    await _prepareKeys(conversationId, force: true);
  }

  /// People whose username contains [query], so a picker can find someone to
  /// add without knowing the exact name first.
  Future<List<Profile>> searchProfiles(String query) async {
    final name = query.trim().toLowerCase().replaceFirst('@', '');
    if (name.length < 2) return <Profile>[];
    final rows = await _db.rpc('search_profiles', params: {'q': name}) as List;
    return [for (final r in rows) Profile.fromMap(Map<String, dynamic>.from(r as Map))];
  }

  /// Leaving is just dropping your own member row; the chat stays for the rest.
  Future<void> leaveGroup(String conversationId) async {
    await _db.from('conversation_members').delete().eq('conversation_id', conversationId).eq('user_id', userId!);
  }

  /// Best effort: the key is also made on the first send or the next open.
  Future<void> _prepareKeys(String conversationId, {bool force = false}) async {
    try {
      if (e2ee.ready) await e2ee.ensureKeys(conversationId, force: force);
    } catch (e, st) { LamLog.instance.record('api', e, st); }
  }

  // ---------- messages ----------

  /// The newest [limit] messages, or the [limit] messages just older than
  /// [before] (a message id) when paging back. Ids are bigint and increase with
  /// time, so the id is the cursor: no offsets, nothing skipped or repeated
  /// while new messages arrive.
  Future<List<ChatMessage>> messages(String conversationId, {int limit = 60, int? before}) async {
    try {
      var query = _db.from('messages').select().eq('conversation_id', conversationId);
      if (before != null) query = query.lt('id', before);
      final rows = await query.order('id', ascending: false).limit(limit);
      final opened = await e2ee.openRows(rows.map((r) => Map<String, dynamic>.from(r)).toList());
      try {
        // The phone's own copy is sealed by this device's key, so it keeps the
        // opened text; rows that could not be opened yet are not saved.
        await (await _localCopy())?.saveMessages(conversationId, opened.where((r) => r['_e2e'] != 'locked').toList());
      } catch (e, st) { LamLog.instance.record('api', e, st); }
      return opened.map(ChatMessage.fromMap).toList().reversed.toList();
    } catch (e) {
      final c = await _localCopy();
      final local = c == null ? <Map<String, dynamic>>[] : await c.loadMessages(conversationId, limit: limit);
      if (local.isEmpty) rethrow;
      return local.map(ChatMessage.fromMap).toList();
    }
  }

  // ---------- games ----------

  /// Starts a game on the server. The server builds the opening state, picks
  /// the content and keeps the answer; the players only ever send moves.
  Future<Map<String, dynamic>> createGame(String conversationId, String kind, {List<String>? players}) async {
    final params = <String, dynamic>{'p_conversation': conversationId, 'p_kind': kind};
    if (players != null) params['p_players'] = players;
    final res = await _db.rpc('game_start', params: params);
    final row = res is List ? res.first : res;
    return Map<String, dynamic>.from(row as Map);
  }

  /// One-shot read of a game row. The realtime stream takes a moment to send
  /// its first event, and without this the card sits empty in the meantime.
  Future<Map<String, dynamic>?> gameById(String gameId) async {
    final rows = await _db.from('games').select().eq('id', gameId).limit(1);
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from(rows.first);
  }

  Stream<Map<String, dynamic>?> watchGame(String gameId) => _db
      .from('games')
      .stream(primaryKey: ['id'])
      .eq('id', gameId)
      .map((rows) => rows.isEmpty ? null : Map<String, dynamic>.from(rows.first));

  /// Sends one move. The server checks whose turn it is, applies the rules and
  /// returns the new state; nothing the client sends is trusted as state.
  Future<Map<String, dynamic>> gameMove(String gameId, Map<String, dynamic> action) async {
    final res = await _db.rpc('game_move', params: {'p_game': gameId, 'p_action': action});
    return Map<String, dynamic>.from(res as Map);
  }


  /// The private answer of a guessing game. Only the player who set it can read
  /// this row; the other player's read comes back empty.
  Future<Map<String, dynamic>?> gameSecret(String gameId) async {
    final rows = await _db.from('game_secrets').select().eq('game_id', gameId).limit(1);
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from((rows.first['payload'] as Map?) ?? const {});
  }

  /// A guess is checked on the server, because the answer never reaches the
  /// guesser's phone. Returns the new game state.
  Future<Map<String, dynamic>> gameGuess(String gameId, Object choice) async {
    final res = await _db.rpc('game_guess', params: {'p_game': gameId, 'p_choice': choice});
    return Map<String, dynamic>.from(res as Map);
  }

  /// Realtime feed for one conversation: any insert, update or delete.
  /// Live rows for a conversation, from [sinceId] onward.
  ///
  /// The window matters: the stream re-reads and re-decrypts every matching row
  /// on each change, so an unbounded subscription on a long chat costs the whole
  /// history on every message. The caller passes the oldest id it has loaded,
  /// which keeps the window equal to what is on screen, and widens it as older
  /// pages are fetched.
  Stream<List<Map<String, dynamic>>> watchMessages(String conversationId, {int? sinceId}) {
    var query = _db.from('messages').stream(primaryKey: ['id']).eq('conversation_id', conversationId);
    if (sinceId != null) query = query.gte('id', sinceId);
    return query.order('id').asyncMap((rows) => e2ee.openRows(rows));
  }

  Future<ChatMessage> sendText(String conversationId, String body, {int? replyTo, String? forwardedFrom}) async {
    _throwIfCooling();
    final sealed = await e2ee.encryptText(conversationId, userId!, body);
    final row = await _db.from('messages').insert({
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': 'text',
      'body': sealed,
      'reply_to_id': replyTo,
      'forwarded_from': forwardedFrom,
    }).select().single();
    return ChatMessage.fromMap(row);
  }

  Future<ChatMessage> sendGame(String conversationId, String gameId) async {
    _throwIfCooling();
    final row = await _db.from('messages').insert({
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': 'game',
      'body': gameId,
    }).select().single();
    return ChatMessage.fromMap(row);
  }

  Future<ChatMessage> sendSticker(String conversationId, String code, {String? forwardedFrom}) async {
    _throwIfCooling();
    final sealed = await e2ee.encryptText(conversationId, userId!, code);
    final row = await _db.from('messages').insert({
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': 'sticker',
      'body': sealed,
      'forwarded_from': forwardedFrom,
    }).select().single();
    return ChatMessage.fromMap(row);
  }

  Future<ChatMessage> sendMedia({
    required String conversationId,
    required String kind,
    required String path,
    required String mime,
    required int bytes,
    String body = '',
    int? durationMs,
    String? forwardedFrom,
  }) async {
    _throwIfCooling();
    final sealedBody = body.isEmpty ? '' : await e2ee.encryptText(conversationId, userId!, body);
    final row = await _db.from('messages').insert({
      'forwarded_from': forwardedFrom,
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': kind,
      'body': sealedBody,
      'media_path': path,
      'media_mime': mime,
      'media_bytes': bytes,
      'duration_ms': durationMs,
    }).select().single();
    return ChatMessage.fromMap(row);
  }

  Future<String> uploadMedia(String conversationId, Uint8List bytes, String extension, String mime) async {
    // Profile pictures are shown to everyone and stay readable. Chat files are
    // sealed on the device first: the stored file is random-looking bytes.
    if (conversationId == 'avatars') {
      // Paths are per user so the storage policy can scope writes to the owner.
      final path = 'avatars/${userId ?? ''}/${DateTime.now().microsecondsSinceEpoch}.$extension';
      await _db.storage.from('media').uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime));
      return path;
    }
    final sealed = await e2ee.encryptFile(conversationId, userId!, bytes);
    final path = '$conversationId/${DateTime.now().microsecondsSinceEpoch}.enc';
    await _db.storage.from('media').uploadBinary(path, sealed, fileOptions: const FileOptions(contentType: 'application/octet-stream'));
    return path;
  }

  // ---- group membership: invites and join requests ----

  /// Pending join requests for a group. Admins and the creator only.
  Future<List<Map<String, dynamic>>> pendingRequests(String conversationId) async {
    final rows = await _db.rpc('group_pending_requests', params: {'conv': conversationId});
    return ((rows as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<String> decideRequest(String requestId, bool approve) async {
    final res = await _db.rpc('group_join_decide', params: {'request_id': requestId, 'approve': approve});
    return (res as String?) ?? '';
  }

  Future<String> cancelRequest(String requestId) async {
    final res = await _db.rpc('group_join_cancel', params: {'request_id': requestId});
    return (res as String?) ?? '';
  }

  /// Whether new joiners need an admin's approval in this group.
  Future<bool> approveMembersOn(String conversationId) async {
    final row = await _db
        .from('conversations')
        .select('approve_members')
        .eq('id', conversationId)
        .maybeSingle();
    return row?['approve_members'] == true;
  }

  /// Admins only: the conversations update policy enforces that server side.
  Future<void> setApproveMembers(String conversationId, bool on) async {
    await _db.from('conversations').update({'approve_members': on}).eq('id', conversationId);
  }

  Future<String> createInvite(String conversationId) async {
    final res = await _db.rpc('group_invite_create', params: {'conv': conversationId});
    return (res as String?) ?? '';
  }

  /// Joins with an invite token. Returns 'joined', 'pending' or the server's
  /// named error (invite_not_found, group_full, request_pending, ...).
  Future<String> joinByToken(String token) async {
    try {
      final res = await _db.rpc('group_join_request', params: {'token_in': token.trim()});
      return (res as String?) ?? '';
    } on PostgrestException catch (e) {
      return e.message;
    }
  }

  /// The group this person's newest join request is still waiting on, if any.
  Future<String?> pendingJoinConv() async {
    final rows = await _db
        .from('group_join_requests')
        .select('conversation_id')
        .eq('user_id', userId!)
        .eq('status', 'pending')
        .order('requested_at', ascending: false)
        .limit(1);
    return rows.isEmpty ? null : rows.first['conversation_id'] as String?;
  }

  /// This person's newest request state in one group: pending, approved,
  /// rejected or canceled. Null when there is none.
  Future<String?> myRequestStatus(String conversationId) async {
    final rows = await _db
        .from('group_join_requests')
        .select('status')
        .eq('conversation_id', conversationId)
        .eq('user_id', userId!)
        .order('requested_at', ascending: false)
        .limit(1);
    return rows.isEmpty ? null : rows.first['status'] as String?;
  }

  /// Fires whenever a join request for this chat changes.
  RealtimeChannel watchJoinRequests(String conversationId, void Function() onChange) {
    return _db
        .channel('join-requests:$conversationId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'group_join_requests',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'conversation_id',
            value: conversationId,
          ),
          callback: (_) => onChange(),
        )
        .subscribe();
  }

  void unwatch(RealtimeChannel channel) => _db.removeChannel(channel);

  Future<String> signedMediaUrl(String path) => _db.storage.from('media').createSignedUrl(path, 3600);

  /// Reads a stored file back, used when forwarding media into another chat so
  /// the copy gets a path inside the receiving conversation.
  Future<Uint8List> downloadMedia(String path) => _db.storage.from('media').download(path);

  final Map<String, Future<Uint8List>> _opened = {};

  /// A chat file, downloaded and opened on this device. Kept in memory for the
  /// session so scrolling does not fetch it again.
  Future<Uint8List> openMedia(ChatMessage m) {
    final path = m.mediaPath;
    if (path == null) return Future.error(StateError('no file'));
    return _opened.putIfAbsent(path, () async {
      try {
        return await e2ee.decryptFile(m.conversationId, m.senderId ?? '', await downloadMedia(path));
      } catch (e, st) {
        LamLog.instance.record('api', e, st);
        _opened.remove(path);
        rethrow;
      }
    });
  }

  /// Removes a stored file. Only the uploader can do this; failures are ignored
  /// because the message row is already gone for everyone.
  Future<void> deleteMedia(String path) async {
    try {
      await _db.storage.from('media').remove([path]);
    } catch (e, st) { LamLog.instance.record('api', e, st); }
  }

  /// Moves this person's own plain messages (written before encryption) into
  /// the chat keys: the text is sealed, and each stored file is replaced by a
  /// sealed copy. Only the sender can do this, so each person's app does its
  /// own. Returns how many messages were moved.
  Future<int> migratePlainMessages() async {
    if (!e2ee.ready) return 0;
    final me = userId!;
    final byId = <int, Map<String, dynamic>>{};
    final texts = await _db.from('messages').select().eq('sender_id', me).eq('deleted_for_all', false).inFilter('kind', sealedKinds.toList()).neq('body', '').not('body', 'like', 'e2e1:%');
    for (final r in texts) {
      byId[r['id'] as int] = Map<String, dynamic>.from(r);
    }
    final files = await _db.from('messages').select().eq('sender_id', me).eq('deleted_for_all', false).not('media_path', 'is', null).not('media_path', 'like', '%.enc');
    for (final r in files) {
      byId[r['id'] as int] = Map<String, dynamic>.from(r);
    }
    var moved = 0;
    for (final row in byId.values) {
      try {
        final conv = row['conversation_id'] as String;
        if (await e2ee.ensureKeys(conv) == 0) continue;
        final patch = <String, dynamic>{};
        final body = (row['body'] as String?) ?? '';
        if (body.isNotEmpty && !body.startsWith(envelopePrefix)) {
          patch['body'] = await e2ee.encryptText(conv, me, body);
        }
        final oldPath = row['media_path'] as String?;
        String? newPath;
        if (oldPath != null && !oldPath.endsWith('.enc')) {
          final data = await downloadMedia(oldPath);
          final plain = await e2ee.decryptFile(conv, me, data);
          newPath = await uploadMedia(conv, plain, 'bin', (row['media_mime'] as String?) ?? 'application/octet-stream');
          patch['media_path'] = newPath;
        }
        if (patch.isEmpty) continue;
        await _db.from('messages').update(patch).eq('id', row['id'] as int);
        if (oldPath != null && newPath != null) {
          final stillUsed = await _db.from('messages').select('id').eq('media_path', oldPath).limit(1);
          if (stillUsed.isEmpty) await deleteMedia(oldPath);
        }
        moved++;
      } catch (e, st) { LamLog.instance.record('api', e, st); }
    }
    return moved;
  }

  Future<void> markRead(String conversationId, int messageId) async {
    final me = userId!;
    await _db.from('conversation_members').update({'last_read_message_id': messageId}).eq('conversation_id', conversationId).eq('user_id', me);
    await _db.from('message_receipts').upsert(
      {'message_id': messageId, 'user_id': me, 'read_at': DateTime.now().toUtc().toIso8601String()},
      onConflict: 'message_id,user_id',
    );
  }

  Future<void> setTyping(String conversationId, bool typing) async {
    final me = userId!;
    if (typing) {
      await _db.from('typing').upsert({'conversation_id': conversationId, 'user_id': me, 'updated_at': DateTime.now().toUtc().toIso8601String()});
    } else {
      await _db.from('typing').delete().eq('conversation_id', conversationId).eq('user_id', me);
    }
  }

  Future<List<String>> typingUsers(String conversationId) async {
    final since = DateTime.now().toUtc().subtract(const Duration(seconds: 6)).toIso8601String();
    final rows = await _db.from('typing').select().eq('conversation_id', conversationId).gte('updated_at', since);
    return rows.map((r) => r['user_id'] as String).where((id) => id != userId).toList();
  }

  Future<void> deleteForEveryone(int messageId) async {
    final rows = await _db.from('messages').select('media_path').eq('id', messageId).limit(1);
    final path = rows.isEmpty ? null : rows.first['media_path'] as String?;
    await _db.from('messages').update({'deleted_for_all': true, 'body': '', 'media_path': null, 'media_mime': null, 'media_bytes': null}).eq('id', messageId);
    if (path != null && path.isNotEmpty) {
      final stillUsed = await _db.from('messages').select('id').eq('media_path', path).limit(1);
      if (stillUsed.isEmpty) await deleteMedia(path);
    }
  }

  Future<void> deleteForMe(int messageId) async {
    await _db.from('deleted_messages').upsert({'message_id': messageId, 'user_id': userId});
  }

  Future<Set<int>> hiddenMessageIds(String conversationId) async {
    final rows = await _db.from('deleted_messages').select('message_id').eq('user_id', userId!);
    return rows.map((r) => r['message_id'] as int).toSet();
  }

  Future<void> react(int messageId, String emoji) async {
    await _db.from('reactions').upsert({'message_id': messageId, 'user_id': userId, 'emoji': emoji});
  }

  Future<void> unreact(int messageId, String emoji) async {
    await _db.from('reactions').delete().eq('message_id', messageId).eq('user_id', userId!).eq('emoji', emoji);
  }

  Future<List<Map<String, dynamic>>> reactionsFor(List<int> messageIds) async {
    if (messageIds.isEmpty) return const [];
    return _db.from('reactions').select().inFilter('message_id', messageIds);
  }
}
