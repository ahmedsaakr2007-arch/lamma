import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthState, AuthChangeEvent;

import 'api.dart';
import 'game.dart';
import 'i18n.dart';
import 'theme.dart';

/// Lamma: a phone-first chat with games inside the conversation.
/// Stage 1: accounts by phone number, direct chats and groups, sending and
/// receiving through the server, read receipts, typing, last seen, search,
/// archive, pin and mute.

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initServer();
  runApp(const LammaApp());
}

class AppState extends ChangeNotifier {
  AppState(this.api);

  final LammaApi api;
  bool arabic = true;
  ThemeMode themeMode = ThemeMode.system;
  String paletteId = 'b'; // locked: berry and apricot
  Profile? me;
  bool ready = false;

  Palette get palette => paletteById(paletteId);
  Strings get strings => Strings(arabic);

  Future<void> boot() async {
    if (api.userId != null) {
      me = await api.myProfile();
      if (me != null) await api.touchLastSeen();
    }
    ready = true;
    notifyListeners();
  }

  void signedOut() {
    me = null;
    notifyListeners();
  }

  Future<void> refreshProfile() async {
    me = await api.myProfile();
    notifyListeners();
  }

  void setArabic(bool value) {
    arabic = value;
    notifyListeners();
  }

  void setThemeMode(ThemeMode mode) {
    themeMode = mode;
    notifyListeners();
  }

  void setPalette(String id) {
    paletteId = id;
    notifyListeners();
  }

  Future<void> signOut() async {
    await api.signOut();
    me = null;
    notifyListeners();
  }
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}

class LammaApp extends StatefulWidget {
  const LammaApp({super.key});

  @override
  State<LammaApp> createState() => _LammaAppState();
}

class _LammaAppState extends State<LammaApp> {
  late final AppState state = AppState(LammaApi(sb));

  @override
  void initState() {
    super.initState();
    state.boot().then((_) => _autoSignInForDemo());


    sb.auth.onAuthStateChange.listen((AuthState change) {
      if (change.event == AuthChangeEvent.signedOut) {
        state.signedOut();
      } else if (change.event == AuthChangeEvent.signedIn) {
        state.refreshProfile();
      }
    });
  }

  /// Web only: ?phone=...&password=... signs in straight away. Used by the
  /// screenshot and smoke-test runs; the phone build never reads it.
  Future<void> _autoSignInForDemo() async {
    if (!kIsWeb) return;
    final params = Uri.base.queryParameters;
    final phone = params['phone'];
    final password = params['password'];
    if (phone == null || password == null) return;
    try {
      await state.api.signIn(phone: phone, password: password);
      await state.refreshProfile();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: AnimatedBuilder(
        animation: state,
        builder: (context, _) {
          final strings = state.strings;
          return MaterialApp(
            title: strings('app'),
            debugShowCheckedModeBanner: false,
            locale: Locale(strings.locale),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: buildTheme(state.palette, Brightness.light),
            darkTheme: buildTheme(state.palette, Brightness.dark),
            themeMode: state.themeMode,
            builder: (context, child) => StringsScope(
              strings: strings,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ),
            home: !state.ready
                ? const Scaffold(body: Center(child: CircularProgressIndicator()))
                : state.me == null
                    ? const AuthScreen()
                    : const HomeScreen(),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------- auth

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _phone = TextEditingController();
  final _name = TextEditingController();
  final _password = TextEditingController();
  bool _signUp = false;
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    if (_phone.text.trim().isEmpty || _password.text.length < 6) {
      setState(() => _error = strings('shortPassword'));
      return;
    }
    if (_signUp && _name.text.trim().isEmpty) {
      setState(() => _error = strings('missingName'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_signUp) {
        await state.api.signUp(phone: _phone.text, name: _name.text, password: _password.text);
      } else {
        await state.api.signIn(phone: _phone.text, password: _password.text);
      }
      await state.refreshProfile();
      if (state.me == null && state.api.userId != null) {
        // Signed in but the profile row is missing (for example a half finished
        // signup): create it now so the account is usable.
        await state.api.updateProfile(name: _name.text.trim().isEmpty ? _phone.text : _name.text.trim());
        await state.refreshProfile();
      }
      FocusManager.instance.primaryFocus?.unfocus();
      _phone.clear();
      _name.clear();
      _password.clear();
    } catch (e) {
      setState(() => _error = strings('wrongCredentials'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
    final palette = state.palette;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: IconButton(
                      tooltip: strings('language'),
                      onPressed: () => state.setArabic(!state.arabic),
                      icon: const Icon(Icons.translate),
                    ),
                  ),
                  Container(
                    width: 88,
                    height: 88,
                    decoration: BoxDecoration(color: palette.seed, borderRadius: BorderRadius.circular(26)),
                    child: Center(
                      child: Text(
                        strings('app').characters.first,
                        style: const TextStyle(color: Colors.white, fontSize: 44, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(strings('app'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Text(strings('tagline'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 26),
                  TextField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                    decoration: InputDecoration(labelText: strings('phone'), hintText: strings('phoneHint')),
                  ),
                  const SizedBox(height: 12),
                  if (_signUp) ...[
                    TextField(
                      controller: _name,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(labelText: strings('name')),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: _password,
                    obscureText: true,
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(labelText: strings('password')),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(strings(_signUp ? 'createAccount' : 'enter')),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () => setState(() => _signUp = !_signUp),
                    child: Text(strings(_signUp ? 'haveAccount' : 'signUp')),
                  ),
                  const SizedBox(height: 20),
                  Text(strings('aboutBody'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- chat list

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<Chat> _chats = const [];
  bool _loading = true;
  bool _autoOpened = false;
  bool _showArchived = false;
  Timer? _refresh;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _refresh = Timer.periodic(const Duration(seconds: 15), (_) => _load());
    var firstEvent = true;
    final me = AppScope.of(context).api.userId;
    if (me != null) {
      // Any new message in any conversation I belong to refreshes the list.
      _sub = sb
          .from('messages')
          .stream(primaryKey: ['id'])
          .listen((_) {
            // The stream replays current rows on subscribe; that first event
            // would only repeat the load that is already running.
            if (firstEvent) {
              firstEvent = false;
              return;
            }
            _load();
          })
        ..onError((_) {});
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  bool _loadingNow = false;

  Future<void> _load() async {
    if (_loadingNow) return;
    _loadingNow = true;
    try {
      await _loadOnce();
    } finally {
      _loadingNow = false;
    }
  }

  Future<void> _loadOnce() async {
    final state = AppScope.of(context);
    final me = state.api.userId;
    if (me == null) return;
    final chats = await state.api.loadChats();
    await Future.wait(chats.map((c) => state.api.hydrateChat(c, me)));
    chats.sort((a, b) {
      final pin = (b.mine?.pinned ?? false ? 1 : 0) - (a.mine?.pinned ?? false ? 1 : 0);
      if (pin != 0) return pin;
      return (b.last?.createdAt ?? DateTime(2000)).compareTo(a.last?.createdAt ?? DateTime(2000));
    });
    if (!mounted) return;
    setState(() {
      _chats = chats;
      _loading = false;
    });
    if (kIsWeb && !_autoOpened && chats.isNotEmpty) {
      final q = Uri.base.queryParameters;
      final want = q['chat'];
      if (want != null) {
        _autoOpened = true;
        final target = chats.where((c) => c.id == want);
        if (target.isNotEmpty) {
          await _openChat(target.first.id, target.first.titleFor(me, ''));
        }
      } else if (q['open'] == '1') {
        _autoOpened = true;
        final first = chats.first;
        await _openChat(first.id, first.titleFor(me, ''));
      }
    }
  }

  Future<void> _openChat(String id, String title) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(conversationId: id, title: title)));
    await _load();
  }

  Future<void> _startByNumber() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final controller = TextEditingController();
    final phone = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings('addByNumber')),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.phone,
          decoration: InputDecoration(hintText: strings('phoneHint')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(strings('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: Text(strings('ok'))),
        ],
      ),
    );
    if (phone == null || phone.isEmpty) return;
    final profile = await state.api.findByPhone(phone);
    if (!mounted) return;
    if (profile == null) {
      final link = 'https://ahmedsakr94.pythonanywhere.com/lamma';
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(strings('inviteTitle')),
          content: SelectableText(strings('inviteText', {'link': link})),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: strings('inviteText', {'link': link})));
                if (context.mounted) Navigator.pop(context);
              },
              child: Text(strings('copy')),
            ),
          ],
        ),
      );
      return;
    }
    if (profile.id == state.api.userId) return;
    final id = await state.api.openDirectWith(profile);
    await _openChat(id, profile.name);
  }

  Future<void> _newGroup() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final name = TextEditingController();
    final numbers = TextEditingController();
    final created = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings('newGroup')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: InputDecoration(labelText: strings('groupName'))),
            const SizedBox(height: 12),
            TextField(
              controller: numbers,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(labelText: strings('members'), hintText: strings('phoneHint')),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(strings('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(strings('ok'))),
        ],
      ),
    );
    if (created != true || name.text.trim().isEmpty) return;
    final ids = <String>[];
    final unknown = <String>[];
    for (final raw in numbers.text.split(RegExp(r'[,،\n ]'))) {
      final value = raw.trim();
      if (value.isEmpty) continue;
      final profile = await state.api.findByPhone(value);
      if (profile == null) {
        unknown.add(normalisePhone(value));
      } else if (profile.id != state.api.userId) {
        ids.add(profile.id);
      }
    }
    if (unknown.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings('notRegistered', {'numbers': unknown.join(' , ')}))),
      );
    }
    final id = await state.api.createGroup(name.text.trim(), ids);
    if (!mounted) return;
    await _openChat(id, name.text.trim());
  }

  String _stamp(BuildContext context, DateTime? at) {
    if (at == null) return '';
    final now = DateTime.now();
    final sameDay = at.year == now.year && at.month == now.month && at.day == now.day;
    if (sameDay) return TimeOfDay.fromDateTime(at).format(context);
    return '${at.day}/${at.month}';
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
    final palette = state.palette;
    final brightness = Theme.of(context).brightness;
    final me = state.api.userId ?? '';
    final visible = _chats.where((c) => (c.mine?.archived ?? false) == _showArchived).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(strings('app')),
        actions: [
          IconButton(
            tooltip: strings('archived'),
            onPressed: () => setState(() => _showArchived = !_showArchived),
            icon: Icon(_showArchived ? Icons.chat_bubble_outline : Icons.archive_outlined),
          ),
          IconButton(
            tooltip: strings('theme'),
            onPressed: () {
              final next = brightness == Brightness.dark ? ThemeMode.light : ThemeMode.dark;
              state.setThemeMode(next);
            },
            icon: Icon(brightness == Brightness.dark ? Icons.light_mode : Icons.dark_mode),
          ),
          IconButton(
            tooltip: strings('settings'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
            icon: const Icon(Icons.settings),
          ),
        ],
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton.small(
            heroTag: 'group',
            onPressed: _newGroup,
            child: const Icon(Icons.group_add_outlined),
          ),
          const SizedBox(height: 10),
          FloatingActionButton.extended(
            heroTag: 'chat',
            onPressed: _startByNumber,
            icon: const Icon(Icons.chat_bubble_outline),
            label: Text(strings('newChat')),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: visible.isEmpty
                  ? ListView(children: [
                      const SizedBox(height: 120),
                      Center(child: Text(strings(_showArchived ? 'archived' : 'noChats'))),
                    ])
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 120),
                      itemCount: visible.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final chat = visible[index];
                        final title = chat.titleFor(me, strings('app'));
                        final color = palette.seed;
                        return ListTile(
                          onTap: () => _openChat(chat.id, title),
                          leading: CircleAvatar(
                            radius: 26,
                            backgroundColor: chat.isGroup ? palette.accent : color,
                            child: chat.isGroup
                                ? const Icon(Icons.groups, color: Colors.white, size: 26)
                                : Text(title.characters.first, style: const TextStyle(color: Colors.white, fontSize: 18)),
                          ),
                          title: Row(
                            children: [
                              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
                              if (chat.mine?.pinned ?? false) const Icon(Icons.push_pin, size: 15),
                              if (chat.mine?.muted ?? false) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.notifications_off_outlined, size: 15)),
                            ],
                          ),
                          subtitle: Text(
                            chat.last == null
                                ? ''
                                : chat.last!.deletedForAll
                                    ? '—'
                                    : chat.last!.kind == 'text'
                                        ? chat.last!.body
                                        : strings(chat.last!.kind),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(_stamp(context, chat.last?.createdAt), style: Theme.of(context).textTheme.bodySmall),
                              const SizedBox(height: 4),
                              if (chat.unread > 0 && !(chat.mine?.muted ?? false))
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(color: palette.accent, borderRadius: BorderRadius.circular(10)),
                                  child: Text('${chat.unread}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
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

// ---------------------------------------------------------------- conversation

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.conversationId, required this.title});

  final String conversationId;
  final String title;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  List<ChatMessage> _messages = const [];
  Set<int> _hidden = {};
  List<String> _typing = const [];
  Map<String, Profile> _people = {};
  bool _loading = true;
  bool _searching = false;
  String _query = '';
  Timer? _typingTimer;
  Timer? _presence;
  StreamSubscription? _sub;
  bool _sentTyping = false;
  final List<String> _pending = [];
  Map<String, int> _reads = {};
  bool _isGroup = false;
  bool _pinned = false;
  bool _muted = false;
  final ScrollController _scroll = ScrollController();
  int _lastCount = 0;
  Timer? _flush;

  @override
  void initState() {
    super.initState();
    _load();
    _flush = Timer.periodic(const Duration(seconds: 3), (_) => _flushPending());
    _sub = AppScope.of(context).api.watchMessages(widget.conversationId).listen(_onRows)..onError((_) {});
    _presence = Timer.periodic(const Duration(seconds: 5), (_) async {
      try {
        if (!mounted) return;
        final api = AppScope.of(context).api;
        await api.touchLastSeen();
        final typing = await api.typingUsers(widget.conversationId);
        final reads = await api.memberReads(widget.conversationId);
        final fresh = <String, Profile>{};
        for (final id in _people.keys) {
          fresh[id] = await api.profileById(id);
        }
        if (mounted) {
          setState(() {
            _typing = typing;
            _reads = reads;
            if (fresh.isNotEmpty) _people = fresh;
          });
        }
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _typingTimer?.cancel();
    _presence?.cancel();
    _flush?.cancel();
    _scroll.dispose();
    _sub?.cancel();
    AppScope.of(context).api.setTyping(widget.conversationId, false);
    super.dispose();
  }

  void _onRows(List<Map<String, dynamic>> rows) {
    final api = AppScope.of(context).api;
    final messages = rows.map(ChatMessage.fromMap).toList();
    messages.sort((a, b) => a.id.compareTo(b.id));
    if (!mounted) return;
    setState(() {
      _messages = messages;
      _loading = false;
    });
    if (messages.isNotEmpty) api.markRead(widget.conversationId, messages.last.id);
  }

  Future<void> _load() async {
    final state = AppScope.of(context);
    final api = state.api;
    final messages = await api.messages(widget.conversationId);
    final hidden = await api.hiddenMessageIds(widget.conversationId);
    final me = api.userId!;
    final chats = await api.loadChats();
    final chat = chats.where((c) => c.id == widget.conversationId).firstOrNull;
    final people = <String, Profile>{};
    if (chat != null) {
      for (final id in chat.memberIds) {
        people[id] = chat.members[id] ?? await api.profileById(id);
      }
    }
    final reads = await api.memberReads(widget.conversationId);
    if (!mounted) return;
    setState(() {
      _messages = messages;
      _hidden = hidden;
      _people = people;
      _loading = false;
      _me = me;
      _reads = reads;
      _isGroup = chat?.isGroup ?? false;
      _pinned = chat?.mine?.pinned ?? false;
      _muted = chat?.mine?.muted ?? false;
    });
    if (messages.isNotEmpty) await api.markRead(widget.conversationId, messages.last.id);
  }

  String _me = '';

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final api = AppScope.of(context).api;
    _input.clear();
    // Offline queue: keep the text and retry until the server accepts it.
    if (_pending.isNotEmpty) {
      setState(() => _pending.add(text));
      await _flushPending();
      return;
    }
    try {
      await api.sendText(widget.conversationId, text);
    } catch (_) {
      if (mounted) setState(() => _pending.add(text));
    }
    try {
      await api.setTyping(widget.conversationId, false);
    } catch (_) {}
    _sentTyping = false;
  }

  bool _flushing = false;

  Future<void> _flushPending() async {
    if (_flushing || _pending.isEmpty || !mounted) return;
    _flushing = true;
    final api = AppScope.of(context).api;
    try {
      while (_pending.isNotEmpty) {
        await api.sendText(widget.conversationId, _pending.first);
        if (!mounted) return;
        setState(() => _pending.removeAt(0));
      }
    } catch (_) {
      // still offline: try again on the next tick
    } finally {
      _flushing = false;
    }
  }

  void _onChanged(String value) {
    final api = AppScope.of(context).api;
    if (!_sentTyping) {
      api.setTyping(widget.conversationId, true);
      _sentTyping = true;
    }
    _typingTimer?.cancel();
    _typingTimer = Timer(const Duration(seconds: 4), () {
      api.setTyping(widget.conversationId, false);
      _sentTyping = false;
    });
  }

  Future<void> _menu(String action) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    switch (action) {
      case 'search':
        setState(() => _searching = !_searching);
      case 'pin':
        await state.api.setMemberFlags(widget.conversationId, pinned: true);
        if (mounted) setState(() => _pinned = true);
        _snack(strings('pin'));
      case 'unpin':
        await state.api.setMemberFlags(widget.conversationId, pinned: false);
        if (mounted) setState(() => _pinned = false);
        _snack(strings('unpin'));
      case 'mute':
        await state.api.setMemberFlags(widget.conversationId, muted: true);
        if (mounted) setState(() => _muted = true);
        _snack(strings('mute'));
      case 'unmute':
        await state.api.setMemberFlags(widget.conversationId, muted: false);
        if (mounted) setState(() => _muted = false);
        _snack(strings('unmute'));
      case 'archive':
        await state.api.setMemberFlags(widget.conversationId, archived: true);
        if (mounted) Navigator.of(context).pop();
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _time(DateTime at) => TimeOfDay.fromDateTime(at).format(context);

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
    final palette = state.palette;
    final brightness = Theme.of(context).brightness;
    final total = _messages.length + _pending.length;
    if (total != _lastCount) {
      _lastCount = total;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
    final shown = _messages
        .where((m) => !_hidden.contains(m.id))
        .where((m) => _query.isEmpty || m.body.toLowerCase().contains(_query.toLowerCase()))
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title),
            if (_typing.isNotEmpty)
              Text(strings('typing'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w400))
            else if (_isGroup)
              Text(strings('memberCount', {'n': '${_people.length}'}), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w400))
            else
              Builder(builder: (context) {
                final other = _people.entries.where((e) => e.key != _me).map((e) => e.value).firstOrNull;
                if (other?.lastSeenAt == null) return const SizedBox.shrink();
                final minutes = DateTime.now().difference(other!.lastSeenAt!).inMinutes;
                return Text(
                  minutes < 2 ? strings('online') : strings('lastSeen', {'when': _time(other.lastSeenAt!)}),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w400),
                );
              }),
          ],
        ),
        actions: [
          IconButton(tooltip: strings('searchInChat'), onPressed: () => _menu('search'), icon: const Icon(Icons.search)),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (context) => [
              PopupMenuItem(value: _pinned ? 'unpin' : 'pin', child: Text(strings(_pinned ? 'unpin' : 'pin'))),
              PopupMenuItem(value: _muted ? 'unmute' : 'mute', child: Text(strings(_muted ? 'unmute' : 'mute'))),
              PopupMenuItem(value: 'archive', child: Text(strings('archive'))),
            ],
          ),
        ],
        bottom: _searching
            ? PreferredSize(
                preferredSize: const Size.fromHeight(56),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: TextField(
                    autofocus: true,
                    onChanged: (value) => setState(() => _query = value),
                    decoration: InputDecoration(hintText: strings('searchInChat'), isDense: true),
                  ),
                ),
              )
            : null,
      ),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : (shown.isEmpty && _pending.isEmpty)
                    ? Center(child: Text(_query.isEmpty ? '' : strings('noResults')))
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
                        itemCount: shown.length + _pending.length,
                        itemBuilder: (context, index) {
                          if (index >= shown.length) {
                            return Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Container(
                                margin: const EdgeInsets.symmetric(vertical: 3),
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: palette.accent.withValues(alpha: 0.55),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(child: Text(_pending[index - shown.length], style: const TextStyle(color: Colors.white))),
                                    const SizedBox(width: 8),
                                    const Icon(Icons.schedule, size: 14, color: Colors.white),
                                  ],
                                ),
                              ),
                            );
                          }
                          final m = shown[index];
                          final mine = m.senderId == _me;
                          return Align(
                            alignment: mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
                            child: _bubble(m, mine, palette, brightness, strings),
                          );
                        },
                      ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      onChanged: _onChanged,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(hintText: strings('typeMessage')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(onPressed: _send, icon: const Icon(Icons.send), tooltip: strings('send')),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(ChatMessage m, bool mine, Palette palette, Brightness brightness, Strings strings) {
    final bg = mine ? palette.bubbleMine(brightness) : palette.bubbleTheirs(brightness);
    final fg = mine ? Colors.white : Theme.of(context).colorScheme.onSurface;
    final sender = _people[m.senderId];

    if (m.kind == 'game') {
      return Container(
        constraints: const BoxConstraints(maxWidth: 300),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(strings('ticTacToe'), style: TextStyle(color: fg, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            TicTacToeBoard(
              board: (m.body.isEmpty ? emptyBoard() : m.body),
              myMark: 'x',
              interactive: false,
              onTap: (_) {},
              mineColor: palette.seed,
              theirsColor: palette.accent,
              onSurface: fg,
            ),
          ],
        ),
      );
    }

    return Container(
      constraints: const BoxConstraints(maxWidth: 300),
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: mine ? null : Border.all(color: Colors.black.withValues(alpha: 0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!mine && widget.title.isEmpty && sender != null)
            Text(sender.name, style: TextStyle(fontSize: 12, color: palette.seed, fontWeight: FontWeight.w700)),
          Text(
            m.deletedForAll ? '—' : m.body,
            textDirection: directionOf(m.body),
            style: TextStyle(color: fg, fontSize: 16),
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_time(m.createdAt), style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 11)),
              if (mine) ...[
                const SizedBox(width: 4),
                Builder(builder: (context) {
                  final others = _people.keys.where((id) => id != _me);
                  final read = others.isNotEmpty && others.every((id) => (_reads[id] ?? 0) >= m.id);
                  return Icon(
                    read ? Icons.done_all : Icons.done,
                    size: 14,
                    color: read ? const Color(0xFF7FE0FF) : fg.withValues(alpha: 0.7),
                  );
                }),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- settings

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;

    return Scaffold(
      appBar: AppBar(title: Text(strings('settings'))),
      body: ListView(
        children: [
          ListTile(
            leading: CircleAvatar(
              backgroundColor: state.palette.seed,
              child: Text((state.me?.name ?? '?').characters.first, style: const TextStyle(color: Colors.white)),
            ),
            title: Text(state.me?.name ?? ''),
            subtitle: Text('\u200E${state.me?.phone ?? ''}\u200E\n${state.me?.statusText ?? ''}'),
            isThreeLine: true,
          ),
          const Divider(),
          ListTile(
            title: Text(strings('language')),
            trailing: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('AR')),
                ButtonSegment(value: false, label: Text('EN')),
              ],
              selected: {state.arabic},
              onSelectionChanged: (value) => state.setArabic(value.first),
            ),
          ),
          ListTile(
            title: Text(strings('theme')),
            trailing: SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(value: ThemeMode.system, icon: const Icon(Icons.brightness_auto)),
                ButtonSegment(value: ThemeMode.light, icon: const Icon(Icons.light_mode)),
                ButtonSegment(value: ThemeMode.dark, icon: const Icon(Icons.dark_mode)),
              ],
              selected: {state.themeMode},
              onSelectionChanged: (value) => state.setThemeMode(value.first),
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text(strings('palette'), style: Theme.of(context).textTheme.titleSmall),
          ),
          ...palettes.map((p) => RadioListTile<String>(
                value: p.id,
                groupValue: state.paletteId,
                onChanged: (value) => state.setPalette(value ?? 'b'),
                title: Row(
                  children: [
                    Container(width: 18, height: 18, decoration: BoxDecoration(color: p.seed, shape: BoxShape.circle)),
                    const SizedBox(width: 8),
                    Container(width: 18, height: 18, decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle)),
                    const SizedBox(width: 12),
                    Text(strings(p.nameKey)),
                  ],
                ),
              )),
          const Divider(),
          ListTile(
            title: Text(strings('about')),
            subtitle: Text(strings('aboutBody')),
          ),
          ListTile(
            leading: const Icon(Icons.logout),
            title: Text(strings('signOut')),
            onTap: () {
              state.signOut();
              Navigator.of(context).popUntil((route) => route.isFirst);
            },
          ),
        ],
      ),
    );
  }
}


/// Direction of a message from its first letter, so an English message in an
/// Arabic app reads left to right and the other way round.
TextDirection directionOf(String text) {
  for (final rune in text.runes) {
    if ((rune >= 0x0590 && rune <= 0x08FF) || (rune >= 0xFB1D && rune <= 0xFEFF)) return TextDirection.rtl;
    if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) return TextDirection.ltr;
  }
  return TextDirection.rtl;
}
