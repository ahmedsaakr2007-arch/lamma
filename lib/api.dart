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

import 'package:supabase_flutter/supabase_flutter.dart';

const supabaseUrl = 'https://ihrpcuwryvsozqrgzvsf.supabase.co';
const supabaseAnonKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImlocnBjdXdyeXZzb3pxcmd6dnNmIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTYyMTkyMTUsImV4cCI6MjExMTc5NTIxNX0.tqoGY_W31ovjWbV0Y5cJVPC56eG3MV17-slTAMztGu4';

/// Largest attachment the free storage plan will take per file.
const maxAttachmentBytes = 25 * 1024 * 1024;

Future<void> initServer() async {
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

String emailForPhone(String phoneE164) => '${phoneE164.replaceAll('+', '')}@phone.lamma.app';

class Profile {
  Profile({required this.id, required this.phone, required this.name, this.avatarUrl, this.statusText, this.lastSeenAt});

  final String id;
  final String phone;
  final String name;
  final String? avatarUrl;
  final String? statusText;
  final DateTime? lastSeenAt;

  factory Profile.fromMap(Map<String, dynamic> m) => Profile(
        id: m['id'] as String,
        phone: m['phone_e164'] as String,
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
    this.readBy = const {},
    this.reactions = const {},
  });

  final int id;
  final String conversationId;
  final String senderId;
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
  final Set<String> readBy;
  final Map<String, Set<String>> reactions; // emoji -> user ids

  bool get isMedia => const {'image', 'video', 'voice', 'file'}.contains(kind);

  factory ChatMessage.fromMap(Map<String, dynamic> m) => ChatMessage(
        id: m['id'] as int,
        conversationId: m['conversation_id'] as String,
        senderId: m['sender_id'] as String,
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

class LammaApi {
  LammaApi(this._db);

  final SupabaseClient _db;

  String? get userId => _db.auth.currentUser?.id;

  // ---------- accounts ----------

  Future<void> signUp({required String phone, required String name, required String password}) async {
    final e164 = normalisePhone(phone);
    final res = await _db.auth.signUp(email: emailForPhone(e164), password: password);
    final id = res.user?.id;
    if (id == null) throw Exception('signup_failed');
    await _db.from('profiles').upsert({
      'id': id,
      'phone_e164': e164,
      'display_name': name.trim(),
    });
  }

  Future<void> signIn({required String phone, required String password}) async {
    await _db.auth.signInWithPassword(email: emailForPhone(normalisePhone(phone)), password: password);
  }

  Future<void> signOut() => _db.auth.signOut();

  Future<Profile?> myProfile() async {
    final id = userId;
    if (id == null) return null;
    final row = await _db.from('profiles').select().eq('id', id).maybeSingle();
    return row == null ? null : Profile.fromMap(row);
  }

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
  Future<Profile?> findByPhone(String phone) async {
    final row = await _db.from('profiles').select().eq('phone_e164', normalisePhone(phone)).maybeSingle();
    return row == null ? null : Profile.fromMap(row);
  }

  Future<Profile> profileById(String id) async {
    final row = await _db.from('profiles').select().eq('id', id).single();
    return Profile.fromMap(row);
  }

  // ---------- conversations ----------

  Future<List<Chat>> loadChats() async {
    final me = userId;
    if (me == null) return const [];
    final memberRows = await _db.from('conversation_members').select().eq('user_id', me);
    if (memberRows.isEmpty) return const [];
    final ids = memberRows.map((r) => r['conversation_id'] as String).toList();

    final both = await Future.wait([
      _db.from('conversations').select().inFilter('id', ids),
      _db.from('conversation_members').select().inFilter('conversation_id', ids),
    ]);
    final convRows = both[0];
    final allMembers = both[1];
    final profileIds = allMembers.map((r) => r['user_id'] as String).toSet().toList();
    final profiles = profileIds.isEmpty
        ? <Map<String, dynamic>>[]
        : await _db.from('profiles').select().inFilter('id', profileIds);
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
    final results = await Future.wait([
      _db.from('messages').select().eq('conversation_id', chat.id).order('id', ascending: false).limit(1),
      _db.from('messages').select('id').eq('conversation_id', chat.id).gt('id', lastRead).neq('sender_id', myId),
    ]);
    if (results[0].isNotEmpty) chat.last = ChatMessage.fromMap(results[0].first);
    chat.unread = results[1].length;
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
  }

  // ---------- messages ----------

  Future<List<ChatMessage>> messages(String conversationId, {int limit = 60}) async {
    final rows = await _db
        .from('messages')
        .select()
        .eq('conversation_id', conversationId)
        .order('id', ascending: false)
        .limit(limit);
    return rows.map(ChatMessage.fromMap).toList().reversed.toList();
  }

  // ---------- games ----------

  /// Starts a game row. The whole game state lives in one jsonb column so both
  /// players read the same object and realtime keeps them in step.
  Future<Map<String, dynamic>> createGame(String conversationId, String kind, Map<String, dynamic> state) async {
    final row = await _db.from('games').insert({
      'conversation_id': conversationId,
      'kind': kind,
      'state': state,
      'created_by': userId,
    }).select().single();
    return Map<String, dynamic>.from(row);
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

  Future<void> saveGame(String gameId, Map<String, dynamic> state, {String? turnUser, bool clearTurn = false, String? status}) async {
    final patch = <String, dynamic>{
      'state': state,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    if (clearTurn) {
      patch['turn_user'] = null;
    } else if (turnUser != null) {
      patch['turn_user'] = turnUser;
    }
    if (status != null) patch['status'] = status;
    await _db.from('games').update(patch).eq('id', gameId);
  }

  Future<void> addGameMove(String gameId, Map<String, dynamic> payload) async {
    await _db.from('game_moves').insert({'game_id': gameId, 'user_id': userId, 'payload': payload});
  }

  /// The private answer of a guessing game. Only the player who set it can read
  /// this row; the other player's read comes back empty.
  Future<Map<String, dynamic>?> gameSecret(String gameId) async {
    final rows = await _db.from('game_secrets').select().eq('game_id', gameId).limit(1);
    if (rows.isEmpty) return null;
    return Map<String, dynamic>.from((rows.first['payload'] as Map?) ?? const {});
  }

  Future<void> setGameSecret(String gameId, Map<String, dynamic> payload) async {
    await _db.from('game_secrets').upsert({'game_id': gameId, 'owner': userId, 'payload': payload});
  }

  /// A guess is checked on the server, because the answer never reaches the
  /// guesser's phone. Returns the new game state.
  Future<Map<String, dynamic>> gameGuess(String gameId, Object choice) async {
    final res = await _db.rpc('game_guess', params: {'p_game': gameId, 'p_choice': choice});
    return Map<String, dynamic>.from(res as Map);
  }

  /// Realtime feed for one conversation: any insert, update or delete.
  Stream<List<Map<String, dynamic>>> watchMessages(String conversationId) {
    return _db.from('messages').stream(primaryKey: ['id']).eq('conversation_id', conversationId).order('id');
  }

  Future<ChatMessage> sendText(String conversationId, String body, {int? replyTo, String? forwardedFrom}) async {
    final row = await _db.from('messages').insert({
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': 'text',
      'body': body,
      'reply_to_id': replyTo,
      'forwarded_from': forwardedFrom,
    }).select().single();
    return ChatMessage.fromMap(row);
  }

  Future<ChatMessage> sendGame(String conversationId, String gameId) async {
    final row = await _db.from('messages').insert({
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': 'game',
      'body': gameId,
    }).select().single();
    return ChatMessage.fromMap(row);
  }

  Future<ChatMessage> sendSticker(String conversationId, String code, {String? forwardedFrom}) async {
    final row = await _db.from('messages').insert({
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': 'sticker',
      'body': code,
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
    final row = await _db.from('messages').insert({
      'forwarded_from': forwardedFrom,
      'conversation_id': conversationId,
      'sender_id': userId,
      'kind': kind,
      'body': body,
      'media_path': path,
      'media_mime': mime,
      'media_bytes': bytes,
      'duration_ms': durationMs,
    }).select().single();
    return ChatMessage.fromMap(row);
  }

  Future<String> uploadMedia(String conversationId, Uint8List bytes, String extension, String mime) async {
    final path = '$conversationId/${DateTime.now().microsecondsSinceEpoch}.$extension';
    await _db.storage.from('media').uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime));
    return path;
  }

  Future<String> signedMediaUrl(String path) => _db.storage.from('media').createSignedUrl(path, 3600);

  /// Reads a stored file back, used when forwarding media into another chat so
  /// the copy gets a path inside the receiving conversation.
  Future<Uint8List> downloadMedia(String path) => _db.storage.from('media').download(path);

  /// Removes a stored file. Only the uploader can do this; failures are ignored
  /// because the message row is already gone for everyone.
  Future<void> deleteMedia(String path) async {
    try {
      await _db.storage.from('media').remove([path]);
    } catch (_) {}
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
    await _db.from('messages').update({'deleted_for_all': true, 'body': '', 'media_path': null}).eq('id', messageId);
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
