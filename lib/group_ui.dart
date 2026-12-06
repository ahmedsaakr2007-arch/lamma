import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show RealtimeChannel;

import 'api.dart';
import 'i18n.dart';
import 'main.dart';


/// A round picture with the first letter of the name as its fallback.
Widget _avatar(BuildContext context, Profile? p, double radius) {
  final scheme = Theme.of(context).colorScheme;
  final name = (p?.name ?? '').trim();
  return AvatarCircle(
    profile: p,
    radius: radius,
    color: scheme.primaryContainer,
    fallback: Text(
      name.isEmpty ? '?' : name.substring(0, 1),
      style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w800),
    ),
  );
}

/// What the new-chat page hands back to the chat list: which of the three
/// creation actions was chosen, or which chat to open.
class NewChatResult {
  const NewChatResult(this.action, {this.id, this.title, this.username});

  /// person | join | group | open
  final String action;
  final String? id;
  final String? title;
  final String? username;
}

/// The whole new-chat screen, opened from the top like WhatsApp's, not a small
/// sheet: search first, the three creation rows under it, then my people and
/// my groups.
class NewChatPage extends StatefulWidget {
  const NewChatPage({super.key, required this.chats});

  final List<Chat> chats;

  @override
  State<NewChatPage> createState() => _NewChatPageState();
}

class _NewChatPageState extends State<NewChatPage> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Profile> get _people {
    final me = AppScope.of(context).api.userId;
    final seen = <String, Profile>{};
    for (final c in widget.chats) {
      if (c.isGroup) continue;
      for (final id in c.memberIds) {
        if (id == me) continue;
        final p = c.members[id];
        if (p != null) seen[id] = p;
      }
    }
    final list = seen.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final scheme = Theme.of(context).colorScheme;
    final q = _query.trim().toLowerCase();
    final people = _people.where((p) {
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) || (p.username ?? '').toLowerCase().contains(q);
    }).toList();
    final groups = widget.chats.where((c) => c.isGroup).where((c) {
      if (q.isEmpty) return true;
      return (c.title ?? '').toLowerCase().contains(q);
    }).toList();
    final direct = <String, Chat>{};
    for (final c in widget.chats) {
      if (c.isGroup) continue;
      for (final id in c.memberIds) {
        if (id == AppScope.of(context).api.userId) continue;
        direct[id] = c;
      }
    }
    final looksLikeName = q.isNotEmpty && RegExp(r'^[a-z0-9_.]{3,20}$').hasMatch(q);
    final canStartTyped = looksLikeName && people.isEmpty;

    return Scaffold(
      appBar: AppBar(title: Text(strings('newChat'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          TextField(
            controller: _search,
            autofocus: false,
            onChanged: (v) => setState(() => _query = v),
            decoration: InputDecoration(
              hintText: strings('searchContacts'),
              prefixIcon: const Icon(Icons.search),
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
            ),
          ),
          const SizedBox(height: 16),
          _pill(context, Icons.person_add_alt_1, strings('addPerson'),
              () => Navigator.pop(context, const NewChatResult('person'))),
          _pill(context, Icons.group_add_outlined, strings('joinGroup'),
              () => Navigator.pop(context, const NewChatResult('join'))),
          _pill(context, Icons.groups_2_outlined, strings('newGroupOption'),
              () => Navigator.pop(context, const NewChatResult('group'))),
          if (canStartTyped) ...[
            const SizedBox(height: 8),
            ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              tileColor: scheme.primaryContainer.withValues(alpha: 0.5),
              leading: CircleAvatar(
                backgroundColor: scheme.primary,
                child: Icon(Icons.person_search, color: scheme.onPrimary),
              ),
              title: Text(strings('startChatWith', {'name': q})),
              onTap: () => Navigator.pop(context, NewChatResult('person', username: q)),
            ),
          ],
          const SizedBox(height: 20),
          if (people.isNotEmpty) ...[
            Text(strings('contacts'), style: TextStyle(fontWeight: FontWeight.w800, color: scheme.onSurface)),
            const SizedBox(height: 6),
            for (final p in people)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: _avatar(context, p, 22),
                title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: p.username == null
                    ? null
                    : Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text('@${p.username}', style: TextStyle(color: scheme.onSurfaceVariant)),
                        ),
                      ),
                onTap: () {
                  final chat = direct[p.id];
                  if (chat == null) return;
                  Navigator.pop(context, NewChatResult('open', id: chat.id, title: p.name));
                },
              ),
            const SizedBox(height: 16),
          ],
          if (groups.isNotEmpty) ...[
            Text(strings('groups'), style: TextStyle(fontWeight: FontWeight.w800, color: scheme.onSurface)),
            const SizedBox(height: 6),
            for (final g in groups)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: scheme.primaryContainer,
                  child: Icon(Icons.groups_2, color: scheme.onPrimaryContainer),
                ),
                title: Text((g.title ?? '').isEmpty ? strings('group') : g.title!),
                subtitle: Text(strings.membersLabel(g.memberIds.length)),
                onTap: () => Navigator.pop(context, NewChatResult('open', id: g.id, title: g.title ?? '')),
              ),
          ],
          if (q.isNotEmpty && people.isEmpty && groups.isEmpty && !canStartTyped)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text(strings('noResults'), style: TextStyle(color: scheme.onSurfaceVariant))),
            ),
        ],
      ),
    );
  }

  Widget _pill(BuildContext context, IconData icon, String label, VoidCallback onTap) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(28),
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: onTap,
          child: Container(
            height: 54,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: Row(
              children: [
                Icon(icon, color: scheme.onPrimaryContainer),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: scheme.onPrimaryContainer),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Pick people by username. Used both for a brand new group and for adding
/// someone to an existing one. A name that does not exist says so instead of
/// disappearing.
class MemberPickerPage extends StatefulWidget {
  const MemberPickerPage({super.key, required this.title, required this.known, this.existing = const {}});

  final String title;
  final List<Profile> known;
  final Map<String, String> existing; // id -> name already in the group

  @override
  State<MemberPickerPage> createState() => _MemberPickerPageState();
}

class _MemberPickerPageState extends State<MemberPickerPage> {
  final _search = TextEditingController();
  final _selected = <String, Profile>{};
  List<Profile> _found = const [];
  bool _busy = false;
  String? _error;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final text = _search.text.trim();
    if (text.length < 2) {
      setState(() {
        _found = const [];
        _error = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rows = await AppScope.of(context).api.searchProfiles(text);
      if (!mounted) return;
      final visible = rows.where((p) => !widget.existing.containsKey(p.id)).toList();
      setState(() {
        _found = visible;
        _busy = false;
        if (visible.isEmpty) {
          _error = AppScope.of(context).strings(rows.isEmpty ? 'noUserFound' : 'alreadyInGroup');
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = AppScope.of(context).strings('somethingWrong');
      });
    }
  }

  void _toggle(Profile p) {
    setState(() {
      if (_selected.containsKey(p.id)) {
        _selected.remove(p.id);
      } else {
        _selected[p.id] = p;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final scheme = Theme.of(context).colorScheme;
    final q = _search.text.trim().toLowerCase();
    final pool = <String, Profile>{
      for (final p in widget.known)
        if (!widget.existing.containsKey(p.id)) p.id: p,
      for (final p in _found) p.id: p,
    }.values.where((p) {
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) || (p.username ?? '').toLowerCase().contains(q);
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          TextButton(
            onPressed: _selected.isEmpty ? null : () => Navigator.pop(context, _selected.values.toList()),
            child: Text(strings('next'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_selected.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in _selected.values)
                    InputChip(
                      label: Text(p.name),
                      avatar: _avatar(context, p, 12),
                      onDeleted: () => _toggle(p),
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _search,
              autocorrect: false,
              textInputAction: TextInputAction.search,
              onChanged: (_) {
                setState(() {});
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 450), _run);
              },
              onSubmitted: (_) => _run(),
              decoration: InputDecoration(
                hintText: strings('searchContacts'),
                prefixIcon: const Icon(Icons.search),
                filled: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
              ),
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: [
                  Icon(Icons.error_outline, size: 18, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_error!, style: TextStyle(color: scheme.error))),
                ],
              ),
            ),
          Expanded(
            child: ListView(
              children: [
                for (final p in pool)
                  ListTile(
                    leading: _avatar(context, p, 22),
                    title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: p.username == null
                        ? null
                        : Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text('@${p.username}'),
                            ),
                          ),
                    trailing: Icon(
                      _selected.containsKey(p.id) ? Icons.check_circle : Icons.radio_button_unchecked,
                      color: _selected.containsKey(p.id) ? scheme.primary : scheme.outlineVariant,
                    ),
                    onTap: () => _toggle(p),
                  ),
                if (pool.isEmpty && _error == null && _search.text.trim().isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(child: Text(strings('searchByUsername'), style: TextStyle(color: scheme.onSurfaceVariant))),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Step two of a new group: the name. Left empty, the group is named after the
/// people in it, the way WhatsApp does it.
class GroupNamePage extends StatefulWidget {
  const GroupNamePage({super.key, required this.members, this.myName});

  final List<Profile> members;
  final String? myName;

  @override
  State<GroupNamePage> createState() => _GroupNamePageState();
}

class _GroupNamePageState extends State<GroupNamePage> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final scheme = Theme.of(context).colorScheme;
    final names = <String>[
      if ((widget.myName ?? '').trim().isNotEmpty) widget.myName!.trim(),
      for (final p in widget.members)
        if (p.name.trim().isNotEmpty) p.name.trim(),
    ];
    final fallback = names.isEmpty ? strings('group') : names.take(3).join('، ');
    return Scaffold(
      appBar: AppBar(title: Text(strings('newGroupOption'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        children: [
          Center(
            child: CircleAvatar(
              radius: 40,
              backgroundColor: scheme.primaryContainer,
              child: Icon(Icons.groups_2, size: 40, color: scheme.onPrimaryContainer),
            ),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _name,
            maxLength: 100,
            textAlign: TextAlign.center,
            decoration: InputDecoration(
              labelText: strings('groupNameOptional'),
              hintText: fallback,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Text(strings.membersLabel(widget.members.length + 1), textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: [
              if ((widget.myName ?? '').trim().isNotEmpty) Chip(label: Text(widget.myName!.trim())),
              for (final p in widget.members) Chip(label: Text(p.name)),
            ],
          ),
          const SizedBox(height: 28),
          FilledButton(
            onPressed: () {
              final typed = _name.text.trim();
              Navigator.pop(context, typed.isEmpty ? fallback : typed);
            },
            child: Text(strings('createGroup')),
          ),
        ],
      ),
    );
  }
}

/// The group info page: opened from the chat header, full page from the top.
/// Every member sees who is an admin; only admins get the manage actions.
class GroupInfoPage extends StatefulWidget {
  const GroupInfoPage({
    super.key,
    required this.chatId,
    required this.title,
    required this.createdBy,
    required this.myRole,
    required this.known,
  });

  final String chatId;
  final String title;
  final String? createdBy;
  final String? myRole;
  final List<Profile> known;

  @override
  State<GroupInfoPage> createState() => _GroupInfoPageState();
}

class _GroupInfoPageState extends State<GroupInfoPage> {
  List<Map<String, dynamic>> _rows = const [];
  List<Map<String, dynamic>> _requests = const [];
  bool _approveMembers = false;
  final _people = <String, Profile>{};
  bool _busy = true;
  bool _changed = false;

  bool get _isCreator => AppScope.of(context).api.userId == widget.createdBy;
  bool get _canModerate => _isCreator || widget.myRole == 'admin';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = AppScope.of(context).api;
    final me = api.userId!;
    final rows = await api.memberRows(widget.chatId);
    if (!_people.containsKey(me)) {
      try {
        _people[me] = await api.profileById(me);
      } catch (_) {
        _people[me] = Profile(id: me, name: '');
      }
    }
    for (final r in rows) {
      final id = r['user_id'] as String;
      if (_people.containsKey(id) || id == me) continue;
      _people[id] = widget.known.firstWhere((p) => p.id == id, orElse: () => Profile(id: id, name: ''));
      if (_people[id]!.name.isEmpty) {
        try {
          _people[id] = await api.profileById(id);
        } catch (_) {
          _people[id] = Profile(id: id, name: id.substring(0, 6));
        }
      }
    }
    var reqs = <Map<String, dynamic>>[];
    var approve = false;
    if (_canModerate) {
      try {
        reqs = await api.pendingRequests(widget.chatId);
      } catch (_) {
        reqs = <Map<String, dynamic>>[];
      }
      try {
        approve = await api.approveMembersOn(widget.chatId);
      } catch (_) {
        approve = false;
      }
    }
    rows.sort((a, b) {
      int rank(String role, String id) => id == widget.createdBy ? 0 : (role == 'admin' ? 1 : 2);
      return rank(a['role'] as String, a['user_id'] as String)
          .compareTo(rank(b['role'] as String, b['user_id'] as String));
    });
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _requests = reqs;
      _approveMembers = approve;
      _busy = false;
    });
  }

  String _nameOf(String id) {
    final me = AppScope.of(context).api.userId;
    if (id == me) return AppScope.of(context).strings('you');
    return _people[id]?.name ?? '';
  }

  Future<void> _manage(String userId, String role) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final name = _nameOf(userId);
    final canPromote = _canModerate && role == 'member';
    final canDemote = _canModerate && role == 'admin' && userId != widget.createdBy;
    final canRemove = _canModerate && userId != widget.createdBy;
    if (!canPromote && !canDemote && !canRemove) return;
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            if (canPromote)
              ListTile(
                leading: const Icon(Icons.shield_outlined),
                title: Text(strings('makeAdmin')),
                onTap: () => Navigator.pop(sheet, 'promote'),
              ),
            if (canDemote)
              ListTile(
                leading: const Icon(Icons.remove_moderator_outlined),
                title: Text(strings('demoteAdmin')),
                onTap: () => Navigator.pop(sheet, 'demote'),
              ),
            if (canRemove)
              ListTile(
                leading: const Icon(Icons.person_remove_outlined),
                title: Text(strings('removeMember')),
                onTap: () => Navigator.pop(sheet, 'remove'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (pick == null || !mounted) return;
    final question = pick == 'promote'
        ? strings('confirmPromote', {'name': name})
        : pick == 'demote'
            ? strings('confirmDemote', {'name': name})
            : strings('confirmRemove', {'name': name});
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        content: Text(question),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(strings('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(strings('confirm'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      if (pick == 'promote') {
        await state.api.setRole(widget.chatId, userId, 'admin');
      } else if (pick == 'demote') {
        await state.api.setRole(widget.chatId, userId, 'member');
      } else {
        await state.api.removeMember(widget.chatId, userId);
      }
      _changed = true;
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
      }
    }
  }

  Future<void> _addMembers() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final existing = {for (final r in _rows) r['user_id'] as String: _nameOf(r['user_id'] as String)};
    final picked = await Navigator.of(context).push<List<Profile>>(MaterialPageRoute(
      builder: (_) => MemberPickerPage(title: strings('addMembers'), known: widget.known, existing: existing),
    ));
    if (picked == null || picked.isEmpty || !mounted) return;
    var failed = 0;
    for (final p in picked) {
      try {
        await state.api.addMember(widget.chatId, p.id);
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    if (failed > 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
    }
    _changed = true;
    await _load();
  }

  Future<void> _exit() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        content: Text(strings('confirmExit')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(strings('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(strings('confirm'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await state.api.leaveGroup(widget.chatId);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
      }
    }
  }

  Future<void> _toggleApprove(bool on) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    setState(() => _approveMembers = on);
    try {
      await state.api.setApproveMembers(widget.chatId, on);
    } catch (_) {
      if (!mounted) return;
      setState(() => _approveMembers = !on);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
    }
  }

  Future<void> _invite() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    try {
      final token = await state.api.createInvite(widget.chatId);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(strings('inviteCode')),
          content: SelectableText(token, textDirection: TextDirection.ltr),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: token));
                Navigator.pop(dialog);
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('copied'))));
              },
              child: Text(strings('copy')),
            ),
            FilledButton(onPressed: () => Navigator.pop(dialog), child: Text(strings('close'))),
          ],
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
      }
    }
  }

  Future<void> _decide(String id, bool approve) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    try {
      await state.api.decideRequest(id, approve);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('requestDecided'))));
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final scheme = Theme.of(context).colorScheme;
    final me = AppScope.of(context).api.userId;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(strings('groupInfo'))),
        body: _busy
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                children: [
                  const SizedBox(height: 12),
                  Center(
                    child: CircleAvatar(
                      radius: 44,
                      backgroundColor: scheme.primaryContainer,
                      child: Icon(Icons.groups_2, size: 44, color: scheme.onPrimaryContainer),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: Text(
                      widget.title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Center(
                    child: Text(
                      strings.membersLabel(_rows.length),
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Divider(height: 1),
                  for (final r in _rows)
                    ListTile(
                      leading: _avatar(context, _people[r['user_id']], 22),
                      title: Text(
                        _nameOf(r['user_id'] as String),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: r['role'] == 'admin'
                          ? Text(strings('admin'), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12))
                          : null,
                      trailing: (r['user_id'] == me || !_canModerate || (r['role'] == 'admin' && r['user_id'] == widget.createdBy))
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.more_vert),
                              onPressed: () => _manage(r['user_id'] as String, r['role'] as String),
                            ),
                    ),
                  if (_canModerate)
                    SwitchListTile(
                      secondary: CircleAvatar(
                        backgroundColor: scheme.primaryContainer,
                        child: Icon(Icons.verified_user, color: scheme.onPrimaryContainer),
                      ),
                      title: Text(strings('approveMembers'), style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(strings('approveMembersHint'), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                      value: _approveMembers,
                      onChanged: _toggleApprove,
                    ),
                  if (_canModerate)
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: scheme.primaryContainer,
                        child: Icon(Icons.person_add_alt_1, color: scheme.onPrimaryContainer),
                      ),
                      title: Text(strings('addMembers'), style: const TextStyle(fontWeight: FontWeight.w700)),
                      onTap: _addMembers,
                    ),
                  if (_canModerate)
                    ListTile(
                      leading: CircleAvatar(
                        backgroundColor: scheme.primaryContainer,
                        child: Icon(Icons.link, color: scheme.onPrimaryContainer),
                      ),
                      title: Text(strings('inviteLink'), style: const TextStyle(fontWeight: FontWeight.w700)),
                      onTap: _invite,
                    ),
                  if (_canModerate && _requests.isNotEmpty) ...[
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(
                        strings('requestsCount', {'n': '${_requests.length}'}),
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                    for (final r in _requests)
                      ListTile(
                        leading: _avatar(
                          context,
                          Profile(id: r['user_id'] as String, name: (r['display_name'] as String?) ?? ''),
                          22,
                        ),
                        title: Text(
                          ((r['display_name'] as String?) ?? '').trim().isNotEmpty
                              ? r['display_name'] as String
                              : '@${(r['username'] as String?) ?? ''}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: ((r['username'] as String?) ?? '').isNotEmpty
                            ? Text('@${r['username']}', textDirection: TextDirection.ltr)
                            : null,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: strings('approve'),
                              icon: Icon(Icons.check, color: scheme.primary),
                              onPressed: () => _decide(r['id'] as String, true),
                            ),
                            IconButton(
                              tooltip: strings('reject'),
                              icon: Icon(Icons.close, color: scheme.error),
                              onPressed: () => _decide(r['id'] as String, false),
                            ),
                          ],
                        ),
                      ),
                  ],
                  const Divider(height: 1),
                  if (!_isCreator)
                    ListTile(
                      leading: LogoutIcon(color: scheme.error),
                      title: Text(strings('exitGroup'), style: TextStyle(color: scheme.error, fontWeight: FontWeight.w700)),
                      onTap: _exit,
                    ),
                  const SizedBox(height: 24),
                ],
              ),
      ),
    );
  }
}

/// Find a group by name and join it.
class JoinGroupPage extends StatefulWidget {
  const JoinGroupPage({super.key, required this.myGroupIds});

  final Set<String> myGroupIds;

  @override
  State<JoinGroupPage> createState() => _JoinGroupPageState();
}

class _JoinGroupPageState extends State<JoinGroupPage> {
  final _search = TextEditingController();
  final _token = TextEditingController();
  List<Map<String, dynamic>> _results = const [];
  bool _busy = false;
  String? _message;

  LammaApi? _api;
  RealtimeChannel? _watch;
  String? _pendingConv;
  bool _approved = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumePending());
  }

  @override
  void dispose() {
    final watch = _watch;
    if (watch != null) _api?.unwatch(watch);
    _search.dispose();
    _token.dispose();
    super.dispose();
  }

  /// Comes back to a request this person already sent and keeps listening to it.
  Future<void> _resumePending() async {
    if (!mounted) return;
    final state = AppScope.of(context);
    _api = state.api;
    try {
      final conv = await state.api.pendingJoinConv();
      if (!mounted || conv == null) return;
      _pendingConv = conv;
      setState(() => _message = state.strings('requestSent'));
      _listen(conv);
    } catch (_) {}
  }

  /// Watches this person's own request; an admin's answer lands here live.
  void _listen(String conversationId) {
    final watch = _watch;
    if (watch != null) _api?.unwatch(watch);
    _watch = _api?.watchJoinRequests(conversationId, _checkRequest);
  }

  Future<void> _checkRequest() async {
    final conv = _pendingConv;
    final api = _api;
    if (conv == null || api == null || !mounted) return;
    final status = await api.myRequestStatus(conv);
    if (!mounted || status == null) return;
    if (status == 'approved') {
      setState(() {
        _approved = true;
        _message = AppScope.of(context).strings('requestApproved');
      });
    } else if (status == 'rejected') {
      setState(() {
        _approved = false;
        _message = AppScope.of(context).strings('requestRejected');
      });
    }
  }

  /// Joins with a pasted invite code: straight in, or a request an admin approves.
  Future<void> _joinToken() async {
    final token = _token.text.trim();
    final state = AppScope.of(context);
    final strings = state.strings;
    if (token.isEmpty) {
      // Pressing with an empty field used to do nothing at all. Say why.
      setState(() => _message = strings('errInviteEmpty'));
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    final res = await state.api.joinByToken(token);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res == 'joined') {
      Navigator.pop(context, const NewChatResult('refresh'));
      return;
    }
    if (res == 'pending') {
      setState(() => _message = strings('requestSent'));
      _api = state.api;
      try {
        final conv = await state.api.pendingJoinConv();
        if (!mounted) return;
        if (conv != null) {
          _pendingConv = conv;
          _listen(conv);
        }
      } catch (_) {}
      return;
    }
    setState(() => _message = _joinError(res, strings));
  }

  /// Server errors arrive as short codes; people get a sentence.
  String _joinError(String code, Strings strings) {
    switch (code) {
      case 'invite_not_found':
        return strings('errInviteNotFound');
      case 'invite_expired':
        return strings('errInviteExpired');
      case 'invite_revoked':
        return strings('errInviteRevoked');
      case 'invite_exhausted':
        return strings('errInviteExhausted');
      case 'already_member':
        return strings('alreadyMember');
      case 'request_pending':
        return strings('errRequestPending');
      case 'group_full':
        return strings('errGroupFull');
      case 'group_closed':
        return strings('errGroupClosed');
      default:
        return strings('somethingWrong');
    }
  }

  Future<void> _run() async {
    final text = _search.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final rows = await AppScope.of(context).api.searchGroups(text);
      if (!mounted) return;
      setState(() {
        _results = rows;
        _busy = false;
        if (rows.isEmpty) _message = AppScope.of(context).strings('noGroupsFound');
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = AppScope.of(context).strings('somethingWrong');
      });
    }
  }

  Future<void> _join(Map<String, dynamic> row) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final id = row['id'] as String;
    final title = (row['title'] as String?) ?? '';
    if (row['is_member'] == true || widget.myGroupIds.contains(id)) {
      setState(() => _message = strings('alreadyMember'));
      return;
    }
    setState(() => _busy = true);
    try {
      final status = await state.api.joinGroup(id);
      if (!mounted) return;
      if (status != 'joined') {
        setState(() {
          _busy = false;
          _message = status == 'already' ? strings('alreadyMember') : strings('somethingWrong');
        });
        return;
      }
      Navigator.pop(context, NewChatResult('open', id: id, title: title));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = strings('somethingWrong');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(strings('joinGroup'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        children: [
          TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _run(),
            decoration: InputDecoration(
              hintText: strings('searchGroupHint'),
              prefixIcon: const Icon(Icons.search),
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: _busy ? null : _run, child: Text(strings('search'))),
          const SizedBox(height: 20),
          const Divider(height: 1),
          const SizedBox(height: 12),
          Text(strings('joinWithInvite'), style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          TextField(
            controller: _token,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              hintText: strings('inviteHint'),
              prefixIcon: const Icon(Icons.link),
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _busy ? null : _joinToken, child: Text(strings('join'))),
          const SizedBox(height: 8),
          if (_busy) const Padding(
            padding: EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(),
          ),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 18, color: _approved ? scheme.primary : scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _message!,
                      style: TextStyle(color: _approved ? scheme.primary : scheme.error),
                    ),
                  ),
                ],
              ),
            ),
          if (_approved)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: FilledButton(
                onPressed: () => Navigator.pop(context, const NewChatResult('refresh')),
                child: Text(strings('openGroup')),
              ),
            ),
          for (final r in _results)
            InkWell(
              onTap: _busy ? null : () => _join(r),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: scheme.primaryContainer,
                      child: Icon(Icons.groups_2, color: scheme.onPrimaryContainer),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        (r['title'] as String?) ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      strings.membersLabel((r['member_count'] as num?)?.toInt() ?? 0),
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                    const SizedBox(width: 10),
                    if (r['is_member'] == true)
                      Text(strings('joinedGroup'), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12))
                    else ...[
                      Text(strings('join'), style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700)),
                      const SizedBox(width: 2),
                      Icon(Icons.chevron_right, size: 18, color: scheme.primary),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Pending join requests for one group, as a full page like WhatsApp's.
class JoinRequestsPage extends StatefulWidget {
  const JoinRequestsPage({super.key, required this.chatId});

  final String chatId;

  @override
  State<JoinRequestsPage> createState() => _JoinRequestsPageState();
}

class _JoinRequestsPageState extends State<JoinRequestsPage> {
  List<Map<String, dynamic>> _rows = const [];
  bool _busy = true;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final strings = AppScope.of(context).strings;
    try {
      final rows = await AppScope.of(context).api.pendingRequests(widget.chatId);
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
    }
  }

  Future<void> _decide(String id, bool approve) async {
    final strings = AppScope.of(context).strings;
    try {
      await AppScope.of(context).api.decideRequest(id, approve);
      _changed = true;
      await _load();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(strings('joinRequests'))),
        body: _busy
            ? const Center(child: CircularProgressIndicator())
            : _rows.isEmpty
                ? Center(
                    child: Text(strings('noRequests'), style: TextStyle(color: scheme.onSurfaceVariant)),
                  )
                : ListView.separated(
                    itemCount: _rows.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final r = _rows[i];
                      final name = ((r['display_name'] as String?) ?? '').trim();
                      final username = (r['username'] as String?) ?? '';
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: scheme.primaryContainer,
                          child: Text(
                            name.isNotEmpty ? name.substring(0, 1) : '?',
                            style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w800),
                          ),
                        ),
                        title: Text(
                          name.isNotEmpty ? name : '@$username',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: username.isNotEmpty ? Text('@$username', textDirection: TextDirection.ltr) : null,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: strings('approve'),
                              icon: Icon(Icons.check, color: scheme.primary),
                              onPressed: () => _decide(r['id'] as String, true),
                            ),
                            IconButton(
                              tooltip: strings('reject'),
                              icon: Icon(Icons.close, color: scheme.error),
                              onPressed: () => _decide(r['id'] as String, false),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
      ),
    );
  }
}
