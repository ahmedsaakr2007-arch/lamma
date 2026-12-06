import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show Directory;

import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:record/record.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthState, AuthChangeEvent, AuthException;

import 'api.dart';
import 'legacy_auth.dart';
import 'e2e_ui.dart';
import 'game.dart';
import 'i18n.dart';
import 'theme.dart';
import 'update_check.dart';
import 'account_flow.dart';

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
    try {
      if (api.userId != null) {
        me = await api.myProfile();
        if (me != null) await api.touchLastSeen();
      }
    } catch (_) {
      me = null;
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
    state.boot();


    sb.auth.onAuthStateChange.listen((AuthState change) {
      if (change.event == AuthChangeEvent.signedOut) {
        state.signedOut();
      } else if (change.event == AuthChangeEvent.signedIn) {
        state.refreshProfile();
      }
    });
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
                    ? (legacySignup ? const LegacyAuthScreen() : const AuthScreen())
                    : gateFor(state),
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
  final _email = TextEditingController();
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _phone = TextEditingController();
  final _code = TextEditingController();
  bool _codeSent = false;
  bool _signUp = false;
  bool _old = false;
  bool _busy = false;
  String? _error;
  String? _notice;

  Future<void> _submit() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    if (_old ? _email.text.trim().length < 6 : (!_email.text.contains('@') || _email.text.trim().length < 5)) {
      setState(() => _error = strings('badEmail'));
      return;
    }
    if (_signUp && !_codeSent && _phone.text.replaceAll(RegExp(r'[^0-9]'), '').length < 8) {
      setState(() => _error = strings('badPhone'));
      return;
    }
    if (_signUp && _codeSent && _code.text.trim().length < 6) {
      setState(() => _error = strings('badCode'));
      return;
    }
    if (!_signUp && _password.text.isEmpty) {
      setState(() => _error = strings('wrongCredentials'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      if (_signUp) {
        if (!_codeSent) {
          // page 1: a code goes to the email; a wrong address receives nothing
          await state.api.sendSignupCode(email: _email.text, phone: _phone.text);
          if (mounted) {
            setState(() {
              _codeSent = true;
              _notice = strings('codeSent', {'email': _email.text.trim()});
            });
          }
          return;
        }
        await state.api.verifyEmailCode(_email.text, _code.text);
      } else {
        if (_old) {
          await state.api.signInPhone(phone: _email.text, password: _password.text);
        } else {
          await state.api.signIn(email: _email.text, password: _password.text);
        }
      }
      await state.refreshProfile();
      if (state.me == null && state.api.userId != null) {
        // Signed in but the profile row is missing (for example a half finished
        // signup): create it now so the account is usable.
        await state.api.createProfileIfMissing(_name.text.trim().isEmpty ? _email.text.split('@').first : _name.text.trim());
        await state.refreshProfile();
      }
      FocusManager.instance.primaryFocus?.unfocus();
      _email.clear();
      _name.clear();
      _password.clear();
      _phone.clear();
      _code.clear();
      _codeSent = false;
    } catch (e) {
      final code = e is AuthException ? (e.code ?? '') : '';
      final key = switch (code) {
        'user_already_exists' || 'email_exists' => 'emailTaken',
        'weak_password' => 'shortPassword',
        'email_not_confirmed' => 'confirmFirst',
        'over_email_send_rate_limit' || 'over_request_rate_limit' || 'over_sms_send_rate_limit' => 'tryLater',
        'email_address_invalid' || 'validation_failed' => 'badEmail',
        'otp_expired' => 'codeExpired',
        _ => _signUp ? (_codeSent ? 'badCode' : 'tryLater') : 'wrongCredentials',
      };
      setState(() => _error = strings(key));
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
                    key: ValueKey(_old ? 'login-phone' : 'login-email'),
                    controller: _email,
                    enabled: !(_signUp && _codeSent),
                    keyboardType: _old ? TextInputType.phone : TextInputType.emailAddress,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    inputFormatters: _old ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))] : null,
                    decoration: InputDecoration(labelText: strings(_old ? 'phone' : 'email'), hintText: _old ? strings('phoneHint') : 'name@example.com'),
                  ),
                  const SizedBox(height: 12),
                  if (_signUp) ...[
                    TextField(
                      key: const ValueKey('signup-phone'),
                      controller: _phone,
                      enabled: !_codeSent,
                      keyboardType: TextInputType.phone,
                      textDirection: TextDirection.ltr,
                      textInputAction: _codeSent ? TextInputAction.next : TextInputAction.done,
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]'))],
                      onSubmitted: (_) => _codeSent ? null : _submit(),
                      decoration: InputDecoration(labelText: strings('phone'), hintText: strings('phoneHint')),
                    ),
                    if (_codeSent) ...[
                      const SizedBox(height: 12),
                      TextField(
                        key: const ValueKey('signup-code'),
                        controller: _code,
                        autofocus: true,
                        keyboardType: TextInputType.number,
                        textDirection: TextDirection.ltr,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(8)],
                        onSubmitted: (_) => _submit(),
                        decoration: InputDecoration(labelText: strings('codeLabel')),
                      ),
                    ],
                  ] else
                    TextField(
                      controller: _password,
                      obscureText: true,
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(labelText: strings('password')),
                    ),
                  if (_notice != null) ...[
                    const SizedBox(height: 12),
                    Text(_notice!, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600)),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(strings(_signUp ? (_codeSent ? 'confirmCode' : 'sendCode') : 'enter')),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () => setState(() {
                      _signUp = !_signUp;
                      _old = false;
                      _error = null;
                      _notice = null;
                      _codeSent = false;
                      _code.clear();
                    }),
                    child: Text(strings(_signUp ? 'haveAccount' : 'signUp')),
                  ),
                  if (!_signUp)
                    TextButton(
                      onPressed: () => setState(() {
                        _old = !_old;
                        _email.clear();
                        _error = null;
                      }),
                      child: Text(strings(_old ? 'emailAccount' : 'oldAccount')),
                    ),
                  if (kIsWeb)
                    TextButton.icon(
                      onPressed: () => launchUrl(Uri.parse(androidDownloadUrl), mode: LaunchMode.externalApplication),
                      icon: const Icon(Icons.android),
                      label: Text(strings('installApp')),
                    ),
                  if (kIsWeb)
                    TextButton(
                      onPressed: () => launchUrl(Uri.base.resolve('/about.html'), mode: LaunchMode.externalApplication),
                      child: Text(strings('aboutLink')),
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

/// The Android app is hosted with the site, so the button downloads the APK itself.
String get androidDownloadUrl => Uri.base.resolve('/Lamma.apk').toString();

class UsernameScreen extends StatefulWidget {
  const UsernameScreen({super.key});

  @override
  State<UsernameScreen> createState() => _UsernameScreenState();
}

class _UsernameScreenState extends State<UsernameScreen> {
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final value = _name.text.trim().toLowerCase();
    if (!usernamePattern.hasMatch(value)) {
      setState(() => _error = strings('badUsername'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await state.api.setUsername(value);
      if (!ok) {
        if (mounted) setState(() => _error = strings('usernameTaken'));
        return;
      }
      await state.refreshProfile();
    } catch (_) {
      if (mounted) setState(() => _error = strings('loadFailed'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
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
                  Text(strings('pickUsername'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Text(strings('usernameRules'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _name,
                    autofocus: true,
                    autocorrect: false,
                    textDirection: TextDirection.ltr,
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_]')), LengthLimitingTextInputFormatter(20)],
                    onSubmitted: (_) => _save(),
                    decoration: const InputDecoration(prefixText: '@'),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _busy ? null : _save,
                    child: _busy
                        ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(strings('ok')),
                  ),
                  TextButton(onPressed: () => state.signOut(), child: Text(strings('signOut'))),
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
  bool _loadFailed = false;
  bool _autoOpened = false;
  bool _showArchived = false;
  Timer? _refresh;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _askForUpdate();
    _e2eeGate();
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

  /// Asks for the passphrase when needed, then moves this person's own old
  /// plain messages into the chat keys.
  Future<void> _e2eeGate() async {
    try {
      final state = AppScope.of(context);
      await runE2eeGate(context, state.api, state.strings);
      if (!mounted || !state.api.e2ee.ready) return;
      final moved = await state.api.migratePlainMessages();
      if (moved > 0 && mounted) _load();
    } catch (_) {}
  }

  Future<void> _askForUpdate() async {
    final info = await checkForUpdate();
    if (info == null || !mounted) return;
    final strings = AppScope.of(context).strings;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings('updateTitle')),
        content: Text(strings('updateBody')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(strings('later'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(strings('updateNow'))),
        ],
      ),
    );
    if (go == true) await launchUrl(Uri.parse(info.url), mode: LaunchMode.externalApplication);
  }

  Future<void> _load() async {
    if (_loadingNow) return;
    _loadingNow = true;
    try {
      await _loadOnce();
      if (mounted && _loadFailed) setState(() => _loadFailed = false);
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      }
    } finally {
      _loadingNow = false;
    }
  }

  Future<void> _loadOnce() async {
    final state = AppScope.of(context);
    final me = state.api.userId;
    if (me == null) {
      await state.signOut();
      return;
    }
    final chats = List<Chat>.of(await state.api.loadChats());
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
          autocorrect: false,
          decoration: InputDecoration(hintText: strings('usernameHint')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(strings('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: Text(strings('ok'))),
        ],
      ),
    );
    if (phone == null || phone.isEmpty) return;
    final profile = await state.api.findByUsername(phone);
    if (!mounted) return;
    if (profile == null) {
      final link = 'https://lamma-chat-3ny.pages.dev';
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
              autocorrect: false,
              decoration: InputDecoration(labelText: strings('members'), hintText: strings('usernamesHint')),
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
      final profile = await state.api.findByUsername(value);
      if (profile == null) {
        unknown.add(value.toLowerCase());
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
          : _loadFailed && _chats.isEmpty
          ? Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(strings('loadFailed')),
                const SizedBox(height: 12),
                FilledButton(onPressed: () {
                  setState(() => _loading = true);
                  _load();
                }, child: Text(strings('retry'))),
              ]),
            )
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
                          leading: AvatarCircle(
                            profile: chat.otherProfile(me),
                            radius: 26,
                            color: chat.isGroup ? palette.accent : color,
                            fallback: chat.isGroup
                                ? Icon(Icons.groups, color: palette.onAccent, size: 26)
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
                            chat.last == null ? '' : messageSnippet(chat.last!, strings),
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
                                  child: Text('${chat.unread}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: palette.onAccent)),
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

/// One line that says what a message is, in the reader's language. The chat
/// list and the reply preview both use this, so a media or game message can
/// never fall back to its raw English kind.
String messageSnippet(ChatMessage m, Strings strings) {
  if (m.locked) return strings('cannotOpen');
  if (m.deletedForAll) return strings('messageDeleted');
  switch (m.kind) {
    case 'image':
      return strings('photo');
    case 'sticker':
      return strings('stickers');
    case 'voice':
      return strings('voiceNote');
    case 'video':
      return strings('video');
    case 'file':
      return m.body.isEmpty ? strings('file') : m.body;
    case 'game':
      final name = strings(m.body);
      return name == m.body ? strings('game') : strings('gameSnippet', {'name': name});
    default:
      return m.body;
  }
}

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
  String? _createdBy;
  Map<String, String> _roles = const {};
  DateTime? _closedAt;
  bool get _isCreator => _createdBy != null && _createdBy == _me;
  bool get _canModerate => _isCreator || _roles[_me] == 'admin';
  bool get _isClosed => _closedAt != null;
  final ScrollController _scroll = ScrollController();
  int _lastCount = 0;
  Timer? _flush;
  bool _uploading = false;
  static const stickerCodes = ['1f600', '1f602', '1f60d', '1f60e', '1f970', '1f62d', '1f621', '1f631', '1f914', '1f973', '1f44d', '1f44f', '1f64f', '1f4aa', '2764_fe0f', '1f525', '1f389', '1f381', '1f31f', '1f355'];

  /// A plain emoji set for the composer panel. Emoji are typed into the
  /// message box, stickers are sent as their own message.
  static const emojiSet = <String>[
    '\u{1F600}','\u{1F603}','\u{1F604}','\u{1F601}','\u{1F606}','\u{1F605}','\u{1F602}','\u{1F923}','\u{1F642}','\u{1F643}','\u{1F609}','\u{1F60A}','\u{1F60D}','\u{1F970}','\u{1F618}','\u{1F617}',
    '\u{1F61A}','\u{1F619}','\u{1F61B}','\u{1F61D}','\u{1F61C}','\u{1F92A}','\u{1F928}','\u{1F9D0}','\u{1F913}','\u{1F60E}','\u{1F973}','\u{1F612}','\u{1F614}','\u{1F61E}','\u{1F623}','\u{1F616}',
    '\u{1F62B}','\u{1F629}','\u{1F97A}','\u{1F622}','\u{1F62D}','\u{1F624}','\u{1F620}','\u{1F621}','\u{1F92C}','\u{1F92F}','\u{1F633}','\u{1F975}','\u{1F976}','\u{1F631}','\u{1F628}','\u{1F630}',
    '\u{1F625}','\u{1F613}','\u{1F917}','\u{1F914}','\u{1F92D}','\u{1F92B}','\u{1F925}','\u{1F610}','\u{1F611}','\u{1F62C}','\u{1F644}','\u{1F62F}','\u{1F626}','\u{1F627}','\u{1F62E}','\u{1F632}',
    '\u{1F971}','\u{1F634}','\u{1F924}','\u{1F62A}','\u{1F635}','\u{1F910}','\u{1F974}','\u{1F922}','\u{1F92E}','\u{1F927}','\u{1F637}','\u{1F912}','\u{1F915}','\u{1F911}','\u{1F920}','\u{1F608}',
    '\u{1F47F}','\u{1F47B}','\u{1F480}','\u{1F47D}','\u{1F916}','\u{1F4A9}','\u{1F63A}','\u{1F638}',
    '\u{1F44D}','\u{1F44E}','\u{1F44C}','\u{270C}\u{FE0F}','\u{1F91E}','\u{1F91F}','\u{1F918}','\u{1F919}','\u{1F448}','\u{1F449}','\u{1F446}','\u{1F447}','\u{261D}\u{FE0F}','\u{270B}','\u{1F91A}','\u{1F590}\u{FE0F}',
    '\u{1F44B}','\u{1F91D}','\u{1F64F}','\u{1F4AA}','\u{1F44F}','\u{1F64C}','\u{1F450}','\u{1F932}',
    '\u{2764}\u{FE0F}','\u{1F9E1}','\u{1F49B}','\u{1F49A}','\u{1F499}','\u{1F49C}','\u{1F5A4}','\u{1F90D}','\u{1F494}','\u{1F495}','\u{1F49E}','\u{1F493}','\u{1F497}','\u{1F496}','\u{1F498}','\u{1F49D}',
    '\u{1F4AF}','\u{1F525}','\u{2B50}','\u{1F31F}','\u{2728}','\u{1F389}','\u{1F38A}','\u{1F381}','\u{1F339}','\u{1F338}','\u{1F33B}','\u{1F308}','\u{2600}\u{FE0F}','\u{1F319}','\u{26C5}','\u{1F327}\u{FE0F}',
    '\u{1F355}','\u{1F354}','\u{1F35F}','\u{1F32E}','\u{1F36B}','\u{1F369}','\u{2615}','\u{1F375}','\u{26BD}','\u{1F3C0}','\u{1F3AE}','\u{1F3A7}','\u{1F3B5}','\u{1F4F7}','\u{1F4F1}','\u{1F4BB}',
    '\u{1F4DA}','\u{270F}\u{FE0F}','\u{1F697}','\u{2708}\u{FE0F}','\u{1F680}','\u{1F3E0}','\u{1F30D}','\u{23F0}',
  ];

  /// Put the emoji where the cursor is, not at the end of the message.
  void _insertEmoji(String emoji) {
    final sel = _input.selection;
    final text = _input.text;
    if (!sel.isValid) {
      _input.text = text + emoji;
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
    } else {
      final start = sel.start.clamp(0, text.length);
      final end = sel.end.clamp(0, text.length);
      _input.text = text.replaceRange(start, end, emoji);
      _input.selection = TextSelection.collapsed(offset: start + emoji.length);
    }
    _onChanged(_input.text);
  }

  Future<void> _openEmojiPanel() async {
    final strings = AppScope.of(context).strings;
    final palette = AppScope.of(context).palette;
    final surface = Theme.of(context).colorScheme.surface;
    final sticker = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: surface,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheetState) => DefaultTabController(
          length: 2,
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.45,
            child: Column(
              children: [
                TabBar(
                  labelColor: palette.seed,
                  indicatorColor: palette.seed,
                  tabs: [Tab(text: strings('emoji')), Tab(text: strings('stickers'))],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      GridView.count(
                        padding: const EdgeInsets.all(8),
                        crossAxisCount: 8,
                        mainAxisSpacing: 2,
                        crossAxisSpacing: 2,
                        children: [
                          for (final e in emojiSet)
                            InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () {
                                _insertEmoji(e);
                                setSheetState(() {});
                              },
                              child: Center(child: Text(e, style: const TextStyle(fontSize: 22))),
                            ),
                        ],
                      ),
                      GridView.count(
                        padding: const EdgeInsets.all(12),
                        childAspectRatio: 1.15,
                        crossAxisCount: 5,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        children: [
                          for (final c in stickerCodes)
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => Navigator.pop(sheet, c),
                              child: Padding(padding: const EdgeInsets.all(6), child: Image.asset('assets/stickers/s_$c.webp')),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 8, 4),
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _input.text.isEmpty ? strings('typeMessage') : _input.text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.rtl,
                        ),
                      ),
                      TextButton(onPressed: () => Navigator.pop(sheet), child: Text(strings('done'))),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (sticker == null || !mounted) return;
    try {
      await AppScope.of(context).api.sendSticker(widget.conversationId, sticker);
    } catch (_) {
      _snack(strings('uploadFailed'));
    }
  }
  final AudioRecorder _recorder = AudioRecorder();
  bool _recording = false;
  DateTime? _recordStart;
  Timer? _recordTicker;

  Future<void> _toggleRecording() async {
    final strings = AppScope.of(context).strings;
    final api = AppScope.of(context).api;
    if (!_recording) {
      if (!await _recorder.hasPermission()) {
        _snack(strings('micDenied'));
        return;
      }
      final path = kIsWeb ? '' : '${Directory.systemTemp.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _recorder.start(RecordConfig(encoder: kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc), path: path);
      _recordStart = DateTime.now();
      _recordTicker = Timer.periodic(const Duration(milliseconds: 500), (_) => mounted ? setState(() {}) : null);
      setState(() => _recording = true);
      return;
    }
    _recordTicker?.cancel();
    final ms = DateTime.now().difference(_recordStart ?? DateTime.now()).inMilliseconds;
    final out = await _recorder.stop();
    setState(() => _recording = false);
    if (out == null || ms < 600) return;
    setState(() => _uploading = true);
    try {
      final bytes = await XFile(out).readAsBytes();
      final ext = kIsWeb ? 'webm' : 'm4a';
      final mime = kIsWeb ? 'audio/webm' : 'audio/mp4';
      if (bytes.length > maxUploadBytes) {
        _snack(strings('tooBig', {'size': (bytes.length / 1048576).toStringAsFixed(1)}));
        return;
      }
      final path = await api.uploadMedia(widget.conversationId, bytes, ext, mime);
      await api.sendMedia(conversationId: widget.conversationId, kind: 'voice', path: path, mime: mime, bytes: bytes.length, durationMs: ms);
    } catch (_) {
      _snack(strings('uploadFailed'));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  static const int maxUploadBytes = 25 * 1024 * 1024;

  Future<void> _attach() async {
    final strings = AppScope.of(context).strings;
    final api = AppScope.of(context).api;
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty || !mounted) return;
    final file = picked.first;
    final size = (await file.length()) ?? 0;
    if (size > maxUploadBytes) {
      _snack(strings('tooBig', {'size': (size / 1048576).toStringAsFixed(1)}));
      return;
    }
    setState(() => _uploading = true);
    try {
      final bytes = await file.xFile.readAsBytes();
      final ext = (file.extension ?? 'bin').toLowerCase();
      final mime = mimeForExtension(ext);
      final kind = mime.startsWith('image/') ? 'image' : mime.startsWith('video/') ? 'video' : mime.startsWith('audio/') ? 'voice' : 'file';
      final path = await api.uploadMedia(widget.conversationId, bytes, ext, mime);
      await api.sendMedia(conversationId: widget.conversationId, kind: kind, path: path, mime: mime, bytes: size, body: file.name);
    } catch (_) {
      _snack(strings('uploadFailed'));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Widget _mediaView(ChatMessage m, Color fg) {
    final path = m.mediaPath;
    if (path == null) return const SizedBox.shrink();
    final strings = AppScope.of(context).strings;
    final api = AppScope.of(context).api;
    if (m.locked) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.lock_outline, color: fg, size: 20),
          const SizedBox(width: 6),
          Flexible(child: Text(strings('cannotOpen'), style: TextStyle(color: fg, fontStyle: FontStyle.italic))),
        ]),
      );
    }
    if (m.kind == 'voice') {
      return FutureBuilder<Uint8List>(
        future: api.openMedia(m),
        builder: (context, snap) => VoiceBubble(bytes: snap.data, mime: m.mediaMime ?? 'audio/mp4', durationMs: m.durationMs ?? 0, color: fg),
      );
    }
    final sizeText = m.mediaBytes == null ? '' : formatBytes(m.mediaBytes!);
    if (m.kind == 'image') {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: FutureBuilder<Uint8List>(
            future: api.openMedia(m),
            builder: (context, snap) => snap.hasData
                ? Image.memory(snap.data!, width: 260, fit: BoxFit.cover, frameBuilder: (context, child, frame, sync) {
                    if (frame != null) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (_scroll.hasClients && _scroll.position.maxScrollExtent - _scroll.position.pixels < 600) {
                          _scroll.jumpTo(_scroll.position.maxScrollExtent);
                        }
                      });
                    }
                    return child;
                  }, errorBuilder: (_, __, ___) => const SizedBox(width: 260, height: 80, child: Icon(Icons.broken_image)))
                : const SizedBox(width: 260, height: 160, child: Center(child: CircularProgressIndicator())),
          ),
        ),
      );
    }
    return InkWell(
      onTap: () async {
        try {
          final bytes = await api.openMedia(m);
          await FilePicker.saveFile(fileName: m.body.isEmpty ? 'lamma-file' : m.body, bytes: bytes, mimeType: m.mediaMime ?? 'application/octet-stream');
        } catch (_) {
          _snack(strings('e2eFail'));
        }
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: fg.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(m.kind == 'video' ? Icons.play_circle_outline : Icons.insert_drive_file_outlined, color: fg, size: 30),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.body.isEmpty ? '' : m.body, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
                  Text('\u2066$sizeText\u2069', style: TextStyle(color: fg.withValues(alpha: 0.75), fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  ChatMessage? _replyTo;
  Map<int, Map<String, Set<String>>> _reacts = {};

  Future<void> _loadReactions() async {
    try {
      final ids = _messages.map((m) => m.id).toList();
      final rows = await AppScope.of(context).api.reactionsFor(ids);
      final map = <int, Map<String, Set<String>>>{};
      for (final r in rows) {
        map.putIfAbsent(r['message_id'] as int, () => {}).putIfAbsent(r['emoji'] as String, () => {}).add(r['user_id'] as String);
      }
      if (mounted) setState(() => _reacts = map);
    } catch (_) {}
  }

  Future<void> _toggleReaction(ChatMessage m, String emoji) async {
    final api = AppScope.of(context).api;
    final has = _reacts[m.id]?[emoji]?.contains(_me) ?? false;
    setState(() {
      final byEmoji = _reacts.putIfAbsent(m.id, () => {});
      final users = byEmoji.putIfAbsent(emoji, () => {});
      has ? users.remove(_me) : users.add(_me);
      if (users.isEmpty) byEmoji.remove(emoji);
    });
    try {
      has ? await api.unreact(m.id, emoji) : await api.react(m.id, emoji);
    } catch (_) {
      await _loadReactions();
    }
  }

  Future<void> _showActions(ChatMessage m, bool mine) async {
    final strings = AppScope.of(context).strings;
    if (m.deletedForAll) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => ConstrainedBox(
        // The sheet gets an explicit height and scrolls. Without this the
        // content's painted height and its hit boxes drift apart, so a tap on
        // one row fired the row above it.
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.62),
        child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 16, 12, 8),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                children: [
                  for (final e in const ['👍', '❤️', '😂', '😮', '😢', '🙏'])
                    InkWell(
                      borderRadius: BorderRadius.circular(24),
                      onTap: () => Navigator.pop(sheet, 'react:$e'),
                      child: Padding(padding: const EdgeInsets.all(8), child: Text(e, style: const TextStyle(fontSize: 28))),
                    ),
                ],
              ),
            ),
            ListTile(leading: const Icon(Icons.reply), title: Text(strings('reply')), onTap: () => Navigator.pop(sheet, 'reply')),
            ListTile(leading: const Icon(Icons.forward), title: Text(strings('forward')), onTap: () => Navigator.pop(sheet, 'forward')),
            ListTile(leading: const Icon(Icons.visibility_off_outlined), title: Text(strings('deleteForMe')), onTap: () => Navigator.pop(sheet, 'delme')),
            if (mine || _canModerate)
              ListTile(leading: const Icon(Icons.delete_outline), title: Text(strings('deleteForEveryone')), onTap: () => Navigator.pop(sheet, 'delall')),
            const SizedBox(height: 8),
          ],
        ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    final api = AppScope.of(context).api;
    if (choice.startsWith('react:')) {
      await _toggleReaction(m, choice.substring(6));
    } else if (choice == 'forward') {
      await _forward(m);
    } else if (choice == 'reply') {
      setState(() => _replyTo = m);
    } else if (choice == 'delme') {
      setState(() => _hidden = {..._hidden, m.id});
      await api.deleteForMe(m.id);
    } else if (choice == 'delall') {
      await api.deleteForEveryone(m.id);
    }
  }

  Future<void> _forward(ChatMessage m) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final me = state.api.userId!;
    final chats = await state.api.loadChats();
    if (!mounted) return;
    final target = await showDialog<Chat>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(strings('forwardTo')),
        children: [
          for (final c in chats.where((c) => c.id != widget.conversationId))
            SimpleDialogOption(onPressed: () => Navigator.pop(dialog, c), child: Text(c.titleFor(me, strings('app')))),
        ],
      ),
    );
    if (target == null) return;
    try {
      final api = state.api;
      if (m.kind == 'text') {
        await api.sendText(target.id, m.body, forwardedFrom: m.senderId);
      } else if (m.kind == 'sticker') {
        await api.sendSticker(target.id, m.body, forwardedFrom: m.senderId);
      } else if (m.mediaPath != null) {
        // Copy the file into the receiving chat: each message owns its own
        // stored file, so deleting the original for everyone does not take the
        // forwarded copy with it, and the copy stays readable by that chat only.
        final bytes = await api.openMedia(m);
        final dot = m.mediaPath!.lastIndexOf('.');
        final ext = dot >= 0 ? m.mediaPath!.substring(dot + 1) : 'bin';
        final mime = m.mediaMime ?? 'application/octet-stream';
        final newPath = await api.uploadMedia(target.id, bytes, ext, mime);
        await api.sendMedia(conversationId: target.id, kind: m.kind, path: newPath, mime: mime, bytes: bytes.length, body: m.body, durationMs: m.durationMs, forwardedFrom: m.senderId);
      }
      _snack(strings('forwarded'));
    } catch (_) {
      _snack(strings('uploadFailed'));
    }
  }

  String _snippet(ChatMessage m, Strings strings) => messageSnippet(m, strings);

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
        if (api.e2ee.ready) {
          await api.e2ee.ensureKeys(widget.conversationId);
          if (_messages.any((m) => m.locked)) {
            api.e2ee.refreshKeys();
            await _load();
          }
        }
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
          _loadReactions();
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
    _recordTicker?.cancel();
    _recorder.dispose();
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
    _loadReactions();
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
      _createdBy = chat?.createdBy;
      _roles = chat?.roles ?? const {};
      _closedAt = chat?.closedAt;
    });
    if (messages.isNotEmpty) await api.markRead(widget.conversationId, messages.last.id);
  }

  String _me = '';

  Future<void> _send() async {
    if (_isClosed) {
      _snack(AppScope.of(context).strings('groupClosed'));
      return;
    }
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final api = AppScope.of(context).api;
    _input.clear();
    final replyId = _replyTo?.id;
    if (_replyTo != null) setState(() => _replyTo = null);
    // Offline queue: keep the text and retry until the server accepts it.
    if (replyId == null && _pending.isNotEmpty) {
      setState(() => _pending.add(text));
      await _flushPending();
      return;
    }
    try {
      await api.sendText(widget.conversationId, text, replyTo: replyId);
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
      case 'safety':
        await showSafetyCodes(context, state.api, strings, {
          for (final e in _people.entries)
            if (e.key != _me) e.key: e.value.name,
        });
      case 'members':
        await _openMembers();
      case 'close':
        await state.api.setClosed(widget.conversationId, true);
        if (mounted) setState(() => _closedAt = DateTime.now());
        _snack(strings('closeGroup'));
      case 'reopen':
        await state.api.setClosed(widget.conversationId, false);
        if (mounted) setState(() => _closedAt = null);
        _snack(strings('reopenGroup'));
    }
  }

  /// Group info: who is in the chat, their role, and the actions this user is
  /// allowed to take. The rules live in the database as well, so a hidden
  /// button is not the only thing stopping a member from moderating.
  Future<void> _openMembers() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final api = state.api;
    final me = api.userId!;
    final rows = await api.memberRows(widget.conversationId);
    final people = <String, Profile>{};
    for (final r in rows) {
      final id = r['user_id'] as String;
      people[id] = _people[id] ?? await api.profileById(id);
    }
    rows.sort((a, b) {
      int rank(String role, String id) => id == _createdBy ? 0 : (role == 'admin' ? 1 : 2);
      return rank(a['role'] as String, a['user_id'] as String)
          .compareTo(rank(b['role'] as String, b['user_id'] as String));
    });
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.72),
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(strings('members'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
            ),
            for (final r in rows)
              ListTile(
                title: Text(people[r['user_id']]?.name ?? ''),
                subtitle: Text([
                  if (r['user_id'] == _createdBy) strings('creator'),
                  if (r['role'] == 'admin') strings('admin'),
                ].join(' · ')),
                trailing: (r['user_id'] == me)
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.more_vert),
                        onPressed: () async {
                          Navigator.pop(sheet);
                          await _memberAction(r['user_id'] as String, r['role'] as String, people[r['user_id']]?.name ?? '');
                        },
                      ),
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Future<void> _memberAction(String userId, String role, String name) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final canDemote = _isCreator && role == 'admin';
    final canPromote = _isCreator && role == 'member';
    final canRemove = _isCreator || (_canModerate && role == 'member');
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(name, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
            if (canPromote)
              ListTile(leading: const Icon(Icons.shield_outlined), title: Text(strings('makeAdmin')), onTap: () => Navigator.pop(sheet, 'promote')),
            if (canDemote)
              ListTile(leading: const Icon(Icons.remove_moderator_outlined), title: Text(strings('demoteAdmin')), onTap: () => Navigator.pop(sheet, 'demote')),
            if (canRemove)
              ListTile(leading: const Icon(Icons.person_remove_outlined), title: Text(strings('removeMember')), onTap: () => Navigator.pop(sheet, 'remove')),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    final api = state.api;
    try {
      if (choice == 'promote') {
        await api.setRole(widget.conversationId, userId, 'admin');
        setState(() => _roles = {..._roles, userId: 'admin'});
      } else if (choice == 'demote') {
        await api.setRole(widget.conversationId, userId, 'member');
        setState(() => _roles = {..._roles, userId: 'member'});
      } else if (choice == 'remove') {
        await api.removeMember(widget.conversationId, userId);
        setState(() {
          final next = {..._roles};
          next.remove(userId);
          _roles = next;
        });
      }
      _snack(strings('done'));
    } catch (_) {
      _snack(strings('somethingWrong'));
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _time(DateTime at) => TimeOfDay.fromDateTime(at).format(context);

  /// The game card grows after its row loads, so the list has to be pushed to
  /// the end again once the card has its real height.
  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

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
          IconButton(tooltip: strings('games'), onPressed: _openGames, icon: const Icon(Icons.sports_esports)),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (context) => [
              if (_isGroup) PopupMenuItem(value: 'members', child: Text(strings('members'))),
              if (_isGroup && _canModerate)
                PopupMenuItem(value: _isClosed ? 'reopen' : 'close', child: Text(strings(_isClosed ? 'reopenGroup' : 'closeGroup'))),
              PopupMenuItem(value: _pinned ? 'unpin' : 'pin', child: Text(strings(_pinned ? 'unpin' : 'pin'))),
              PopupMenuItem(value: _muted ? 'unmute' : 'mute', child: Text(strings(_muted ? 'unmute' : 'mute'))),
              PopupMenuItem(value: 'safety', child: Text(strings('safetyCode'))),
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
                            child: GestureDetector(
                              onLongPress: () => _showActions(m, mine),
                              onSecondaryTap: () => _showActions(m, mine),
                              child: Column(
                                crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                                children: [
                                  _bubble(m, mine, palette, brightness, strings),
                                  if (!m.deletedForAll && (_reacts[m.id] ?? const {}).isNotEmpty)
                                    Transform.translate(
                                      offset: const Offset(0, -6),
                                      child: Wrap(
                                        spacing: 4,
                                        children: [
                                          for (final e in _reacts[m.id]!.entries)
                                            InkWell(
                                              onTap: () => _toggleReaction(m, e.key),
                                              borderRadius: BorderRadius.circular(12),
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: e.value.contains(_me) ? palette.accent.withValues(alpha: 0.35) : Theme.of(context).colorScheme.surfaceContainerHighest,
                                                  borderRadius: BorderRadius.circular(12),
                                                  border: Border.all(color: Colors.black.withValues(alpha: 0.08)),
                                                ),
                                                child: Text('${e.key} ${e.value.length}', style: const TextStyle(fontSize: 13)),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
          if (_replyTo != null)
            Container(
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                border: BorderDirectional(start: BorderSide(color: palette.seed, width: 4)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _replyTo!.senderId == _me ? strings('you') : (_people[_replyTo!.senderId]?.name ?? ''),
                          style: TextStyle(fontWeight: FontWeight.w700, color: palette.seed, fontSize: 12),
                        ),
                        Text(_snippet(_replyTo!, strings), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ],
                    ),
                  ),
                  IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setState(() => _replyTo = null)),
                ],
              ),
            ),
          if (_isClosed)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(strings('groupClosed'), style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  if (_recording)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        '● ${formatDuration(DateTime.now().difference(_recordStart ?? DateTime.now()).inMilliseconds)}',
                        style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w700),
                      ),
                    ),
                  _uploading
                      ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
                      : IconButton(onPressed: _attach, icon: const Icon(Icons.attach_file), tooltip: strings('attach')),
                  Expanded(
                    child: TextField(
                      controller: _input,
                      onChanged: _onChanged,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(hintText: strings('typeMessage')),
                    ),
                  ),
                  IconButton(onPressed: _openEmojiPanel, icon: const Icon(Icons.emoji_emotions_outlined), tooltip: strings('emoji')),
                  IconButton(
                    onPressed: _toggleRecording,
                    icon: Icon(_recording ? Icons.stop_circle : Icons.mic, color: _recording ? Colors.red : null),
                    tooltip: strings(_recording ? 'stopRecording' : 'voiceNote'),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filled(onPressed: _send, icon: const Icon(Icons.send), tooltip: strings('send')),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openGames() async {
    final strings = AppScope.of(context).strings;
    String? other = _people.keys.where((id) => id != _me).firstOrNull;
    if (other == null) {
      _snack(strings('gamesDirectOnly'));
      return;
    }
    if (_isGroup) {
      // Games are for two players: in a group the starter picks one member.
      final candidates = _people.entries.where((e) => e.key != _me).toList();
      other = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheet) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(strings('pickOpponent'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              ),
              for (final e in candidates)
                ListTile(
                  leading: const Icon(Icons.person),
                  title: Text(e.value.name),
                  onTap: () => Navigator.pop(sheet, e.key),
                ),
            ],
          ),
        ),
      );
      if (other == null || !mounted) return;
    }
    final opponent = other;
    final kind = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(strings('games'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              ),
              for (final g in gameKinds)
                ListTile(
                  leading: Icon(g.icon),
                  title: Text(strings(g.label)),
                  onTap: () => Navigator.pop(sheet, g.kind),
                ),
            ],
          ),
        ),
      ),
    );
    if (kind == null || !mounted) return;
    final api = AppScope.of(context).api;
    final me = _me;
    try {
      final players = [me, opponent];
      // The server builds the opening state, picks the content and keeps the
      // answer; the players only ever send moves.
      final game = await api.createGame(widget.conversationId, kind, players: players);
      await api.sendGame(widget.conversationId, game['id'] as String);
    } catch (_) {
      if (mounted) _snack(strings('uploadFailed'));
    }
  }

  Widget _bubble(ChatMessage m, bool mine, Palette palette, Brightness brightness, Strings strings) {
    final bg = mine ? palette.bubbleMine(brightness) : palette.bubbleTheirs(brightness);
    final fg = mine ? Colors.white : Theme.of(context).colorScheme.onSurface;
    final sender = _people[m.senderId];

    if (m.kind == 'sticker') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            m.deletedForAll || m.locked ? Text(strings(m.deletedForAll ? 'messageDeleted' : 'cannotOpen'), style: const TextStyle(fontStyle: FontStyle.italic)) : Image.asset('assets/stickers/s_${m.body}.webp', width: 120, height: 120),
            Text(_time(m.createdAt), style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6))),
          ],
        ),
      );
    }

    if (m.kind == 'game') {
      return Container(
        constraints: const BoxConstraints(maxWidth: 300),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(16)),
        child: GameCard(
          key: ValueKey(m.body),
          gameId: m.body,
          me: _me,
          mine: mine,
          onReady: _scrollToEnd,
          names: {
            _me: strings('you'),
            for (final e in _people.entries) e.key: e.value.name,
          },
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
          if (m.replyToId != null && !m.deletedForAll)
            Builder(builder: (context) {
              final quoted = _messages.where((x) => x.id == m.replyToId).firstOrNull;
              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsetsDirectional.fromSTEB(8, 4, 8, 4),
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: BorderDirectional(start: BorderSide(color: mine ? Colors.white : palette.seed, width: 3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      quoted == null ? '' : (quoted.senderId == _me ? strings('you') : (_people[quoted.senderId]?.name ?? '')),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg),
                    ),
                    Text(
                      quoted == null ? strings('messageDeleted') : _snippet(quoted, strings),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.85)),
                    ),
                  ],
                ),
              );
            }),
          if (m.forwardedFrom != null && !m.deletedForAll)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.forward, size: 14, color: fg.withValues(alpha: 0.7)),
                  const SizedBox(width: 4),
                  Text(strings('forwarded'), style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: fg.withValues(alpha: 0.7))),
                ],
              ),
            ),
          if (m.isMedia && !m.deletedForAll) _mediaView(m, fg),
          if (!(m.isMedia && !m.deletedForAll))
          Text(
            m.deletedForAll ? strings('messageDeleted') : (m.locked ? strings('cannotOpen') : m.body),
            textDirection: directionOf(m.body),
            style: TextStyle(color: fg, fontSize: 16, fontStyle: m.deletedForAll || m.locked ? FontStyle.italic : FontStyle.normal),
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

  Future<void> _changePhoto(BuildContext context) async {
    final state = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final picked = await FilePicker.pickFiles(type: FileType.image);
    if (picked.isEmpty) return;
    final file = picked.first;
    final size = (await file.length()) ?? 0;
    if (size > _ChatScreenState.maxUploadBytes) {
      messenger.showSnackBar(SnackBar(content: Text(state.strings('tooBig', {'size': (size / 1048576).toStringAsFixed(1)}))));
      return;
    }
    try {
      final ext = (file.extension ?? 'jpg').toLowerCase();
      final path = await state.api.uploadMedia('avatars', await file.xFile.readAsBytes(), ext, mimeForExtension(ext));
      await state.api.updateProfile(avatarUrl: path);
      await state.refreshProfile();
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(state.strings('uploadFailed'))));
    }
  }

  Future<void> _editStatus(BuildContext context) async {
    final state = AppScope.of(context);
    final controller = TextEditingController(text: state.me?.statusText ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(state.strings('status')),
        content: TextField(controller: controller, autofocus: true, maxLength: 80, decoration: InputDecoration(hintText: state.strings('addStatus'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(state.strings('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(state.strings('ok'))),
        ],
      ),
    );
    if (ok != true) return;
    await state.api.updateProfile(status: controller.text.trim());
    await state.refreshProfile();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;

    return Scaffold(
      appBar: AppBar(title: Text(strings('settings'))),
      body: ListView(
        children: [
          ListTile(
            leading: InkWell(
              onTap: () => _changePhoto(context),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  AvatarCircle(
                    profile: state.me,
                    radius: 28,
                    color: state.palette.seed,
                    fallback: Text((state.me?.name ?? '?').characters.first, style: const TextStyle(color: Colors.white, fontSize: 20)),
                  ),
                  PositionedDirectional(
                    end: -4,
                    bottom: -4,
                    child: CircleAvatar(radius: 11, backgroundColor: state.palette.accent, child: const Icon(Icons.camera_alt, size: 13, color: Colors.black87)),
                  ),
                ],
              ),
            ),
            title: Text(state.me?.name ?? ''),
            subtitle: Text('\u200E@${state.me?.username ?? ''}\u200E'),
          ),
          ListTile(
            leading: const Icon(Icons.edit_note),
            title: Text(strings('status')),
            subtitle: Text((state.me?.statusText ?? '').isEmpty ? strings('addStatus') : state.me!.statusText!),
            onTap: () => _editStatus(context),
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
          if (!kIsWeb) ...[
            const Divider(),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: Text(strings('exportCopy')),
              subtitle: Text(strings('exportCopyBody')),
              onTap: () async {
                final text = await state.api.exportLocalCopy();
                if (text == null || !context.mounted) return;
                final path = await FilePicker.saveFile(
                  fileName: 'lamma-my-chats.json',
                  bytes: Uint8List.fromList(utf8.encode(text)),
                );
                if (context.mounted && path != null) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('exportDone'))));
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_sweep_outlined),
              title: Text(strings('eraseCopy')),
              subtitle: Text(strings('eraseCopyBody')),
              onTap: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (d) => AlertDialog(
                    title: Text(strings('eraseCopy')),
                    content: Text(strings('eraseCopyBody')),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(d, false), child: Text(strings('cancel'))),
                      TextButton(onPressed: () => Navigator.pop(d, true), child: Text(strings('eraseCopy'))),
                    ],
                  ),
                );
                if (ok == true) await state.api.eraseLocalCopy();
              },
            ),
          ],
          ListTile(
            leading: const Icon(Icons.logout),
            title: Text(strings('signOut')),
            subtitle: kIsWeb ? null : Text(strings('copyNote')),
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


String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1048576) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1048576).toStringAsFixed(1)} MB';
}

String mimeForExtension(String ext) {
  const map = {
    'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'gif': 'image/gif', 'webp': 'image/webp',
    'mp4': 'video/mp4', 'webm': 'video/webm', 'mov': 'video/quicktime',
    'mp3': 'audio/mpeg', 'm4a': 'audio/mp4', 'ogg': 'audio/ogg', 'wav': 'audio/wav',
    'pdf': 'application/pdf', 'txt': 'text/plain', 'zip': 'application/zip',
  };
  return map[ext] ?? 'application/octet-stream';
}


String formatDuration(int ms) {
  final total = (ms / 1000).round();
  return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
}

class VoiceBubble extends StatefulWidget {
  const VoiceBubble({super.key, required this.bytes, required this.mime, required this.durationMs, required this.color});

  final Uint8List? bytes;
  final String mime;
  final int durationMs;
  final Color color;

  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  final AudioPlayer _player = AudioPlayer();
  bool _playing = false;
  double _progress = 0;
  StreamSubscription? _posSub;
  StreamSubscription? _doneSub;

  @override
  void initState() {
    super.initState();
    _posSub = _player.onPositionChanged.listen((p) {
      if (!mounted || widget.durationMs == 0) return;
      setState(() => _progress = (p.inMilliseconds / widget.durationMs).clamp(0, 1).toDouble());
    });
    _doneSub = _player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        _playing = false;
        _progress = 0;
      });
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _doneSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    final bytes = widget.bytes;
    if (bytes == null) return;
    if (_playing) {
      await _player.pause();
      setState(() => _playing = false);
    } else {
      await _player.play(BytesSource(bytes, mimeType: widget.mime));
      setState(() => _playing = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 210,
      child: Row(
        children: [
          IconButton(
            onPressed: widget.bytes == null ? null : _toggle,
            icon: Icon(_playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: widget.color, size: 36),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: _progress, color: widget.color, backgroundColor: widget.color.withValues(alpha: 0.25), minHeight: 4),
                const SizedBox(height: 4),
                Text(formatDuration(widget.durationMs), style: TextStyle(color: widget.color.withValues(alpha: 0.85), fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


final Map<String, Future<String>> _avatarUrls = {};

class AvatarCircle extends StatelessWidget {
  const AvatarCircle({super.key, required this.profile, required this.fallback, required this.radius, required this.color});

  final Profile? profile;
  final Widget fallback;
  final double radius;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final path = profile?.avatarUrl;
    if (path == null || path.isEmpty) {
      return CircleAvatar(radius: radius, backgroundColor: color, child: fallback);
    }
    final api = AppScope.of(context).api;
    final future = _avatarUrls.putIfAbsent(path, () => api.signedMediaUrl(path));
    return FutureBuilder<String>(
      future: future,
      builder: (context, snap) => snap.hasData
          ? CircleAvatar(radius: radius, backgroundColor: color, backgroundImage: NetworkImage(snap.data!))
          : CircleAvatar(radius: radius, backgroundColor: color, child: fallback),
    );
  }
}


/// A live game inside the chat. Both players watch the same games row, so a
/// move shows up on the other phone without a refresh.
class GameCard extends StatefulWidget {
  const GameCard({super.key, required this.gameId, required this.me, required this.names, this.mine = false, this.onReady});

  final String gameId;
  final String me;
  final Map<String, String> names;
  final bool mine;
  final VoidCallback? onReady;

  @override
  State<GameCard> createState() => _GameCardState();
}

class _GameCardState extends State<GameCard> {
  StreamSubscription<Map<String, dynamic>?>? _sub;
  Map<String, dynamic>? _game;
  Map<String, dynamic> _secret = const <String, dynamic>{};
  bool _busy = false;

  /// Whose side the card draws. A player sees their own side; a member who is
  /// only watching sees the first player's side, read-only.
  String get _viewer {
    final st = _game?['state'];
    final pl = (st is Map ? st['players'] : null) as List?;
    if (pl == null || pl.isEmpty) return widget.me;
    final ids = pl.map((e) => e.toString()).toList();
    return ids.contains(widget.me) ? widget.me : ids.first;
  }

  bool _started = false;
  bool _askedSecret = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    var announced = false;
    final api = AppScope.of(context).api;
    // The answer of a guessing game is only readable by the player who set it.
    if (!_askedSecret) {
      _askedSecret = true;
      api.gameSecret(widget.gameId).then((sec) {
        if (mounted && sec != null && sec.isNotEmpty) setState(() => _secret = sec);
      }).catchError((_) => null);
    }
    // Read the row once straight away so the card is not an empty bubble while
    // the realtime stream is still connecting.
    api.gameById(widget.gameId).then((row) {
      if (!mounted || _game != null || row == null) return;
      setState(() => _game = row);
      if (!announced) {
        announced = true;
        widget.onReady?.call();
      }
    }).catchError((_) => null);
    _sub = api.watchGame(widget.gameId).listen((row) {
      if (!mounted) return;
      setState(() => _game = row);
      if (!announced && row != null) {
        announced = true;
        widget.onReady?.call();
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  String _gameTitle(Map<String, dynamic> state, Strings strings) {
    switch (_game?['kind']) {
      case 'memory':
        return strings('memoryMatch');
      case 'xo':
        return strings('ticTacToe');
      case 'word':
        return strings('wordGuess');
      case 'wyr':
        return strings('wouldYouRather');
      case 'draw':
        return strings('drawGuess');
      case 'forbidden':
        return strings('forbiddenWord');
      case 'trivia':
        return strings('trivia');
      case 'rps':
        return strings('rps');
    }
    if (state.containsKey('deck')) return strings('memoryMatch');
    if (state.containsKey('board')) return strings('ticTacToe');
    if (_game?['kind'] == 'word' || state.containsKey('word')) return strings('wordGuess');
    if (state.containsKey('votes')) return strings('wouldYouRather');
    if (state.containsKey('cells')) return strings('drawGuess');
    if (state.containsKey('clues')) return strings('forbiddenWord');
    if (state.containsKey('turn') && state.containsKey('index')) return strings('trivia');
    return strings('rps');
  }

  Widget _closedView(Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from((state['players'] as List?) ?? const []);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.isEmpty ? '' : players.first);
    final winner = state['winner'] as String?;
    final theirName = widget.names[other] ?? '';
    final line = winner == null
        ? strings('gameClosed')
        : winner == _viewer
            ? strings('youWon')
            : strings('youLost', {'name': theirName});
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.sports_esports_outlined, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(_gameTitle(state, strings), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
          ],
        ),
        const SizedBox(height: 8),
        Text(line, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: ink)),
      ],
    );
  }

  Future<void> _endGame() async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'end'});
      if (mounted) setState(() => _game = {...g, 'state': next, 'status': 'abandoned'});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick(String choice) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'pick', 'choice': choice});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clue(String clue) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'clue', 'choice': clue});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (_) {
      if (mounted) setState(() => _game = g);
    }
  }

  Future<void> _forbiddenPick(int choice) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'guess', 'choice': choice});
      if (mounted) setState(() => _game = {...g, 'state': next, 'status': 'finished'});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _forbiddenView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final target = (_secret['target'] as String?) ?? (state['reveal'] as String?) ?? '';
    final options = List<String>.from((state['options'] as List?) ?? const []);
    final clues = List<String>.from((state['clues'] as List?) ?? const []);
    final picked = List<String>.from((state['picked'] as List?) ?? const []);
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final hitForbidden = state['hitForbidden'] == true;
    final iPick = players.isNotEmpty && players[0] == _viewer;
    final theirName = widget.names[other] ?? '';
    final ready = picked.length >= 3;

    final Widget status;
    if (over) {
      status = Text(
        winner == _viewer ? strings('youWon') : strings('youLost', {'name': widget.names[winner] ?? theirName}),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = Text(
        iPick ? (ready ? strings('waitingOther') : strings('pickClues')) : (ready ? strings('yourTurn') : strings('waitingOther')),
        style: TextStyle(fontWeight: FontWeight.w700, color: ink),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.block_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('forbiddenWord'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
          ],
        ),
        if (iPick) ...[
          const SizedBox(height: 6),
          Text(
            strings('drawYourWord', {'word': target}),
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.85)),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          '${picked.isEmpty ? '-' : picked.join(' · ')}   ${picked.length}/3',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: ink),
        ),
        const SizedBox(height: 8),
        if (!over && iPick)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final c in clues)
                OutlinedButton(
                  onPressed: (_busy || picked.contains(c) || picked.length >= 3) ? null : () => _clue(c),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    side: BorderSide(color: picked.contains(c) ? accent : accent.withValues(alpha: 0.45), width: picked.contains(c) ? 2 : 1),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                  ),
                  child: Text(c, style: TextStyle(fontSize: 12, color: ink)),
                ),
            ],
          ),
        if (!over && !iPick && ready)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < options.length; i++)
                OutlinedButton(
                  onPressed: _busy ? null : () => _forbiddenPick(i),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    side: BorderSide(color: accent.withValues(alpha: 0.45)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: Text(options[i], style: TextStyle(fontSize: 13, color: ink)),
                ),
            ],
          ),
        if (over) ...[
          const SizedBox(height: 6),
          Text(
            hitForbidden ? strings('forbiddenHit') : strings('answerWas', {'answer': target}),
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8)),
          ),
        ],
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  static const _drawColours = <Color>[
    Color(0xFFF2C14E),
    Color(0xFFE4572E),
    Color(0xFF76B041),
    Color(0xFF2E86AB),
    Color(0xFF8E5572),
    Color(0xFFFFFFFF),
  ];

  int _colour = 1;

  Future<void> _paint(int index, int colour) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'paint', 'index': index, 'colour': colour});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (_) {
      if (mounted) setState(() => _game = g);
    }
  }

  Future<void> _drawPick(int choice) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'guess', 'choice': choice});
      if (mounted) setState(() => _game = {...g, 'state': next, 'status': 'finished'});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _drawView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final word = (_secret['target'] as String?) ?? (state['reveal'] as String?) ?? '';
    final options = List<String>.from((state['options'] as List?) ?? const []);
    final cells = List<int>.from((state['cells'] as List?) ?? const []);
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final iDraw = players.isNotEmpty && players[0] == _viewer;
    final theirName = widget.names[other] ?? '';

    final Widget status;
    if (over) {
      status = Text(
        winner == _viewer ? strings('youWon') : strings('youLost', {'name': widget.names[winner] ?? theirName}),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = Text(iDraw ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.brush_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('drawGuess'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
          ],
        ),
        if (iDraw || over) ...[
          const SizedBox(height: 6),
          Text(
            over ? strings('answerWas', {'answer': word}) : strings('drawYourWord', {'word': word}),
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.85)),
          ),
        ],
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: drawGrid,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (var i = 0; i < cells.length; i++)
              GestureDetector(
                onTap: (over || !iDraw) ? null : () => _paint(i, _colour),
                child: Container(
                  margin: const EdgeInsets.all(0.5),
                  decoration: BoxDecoration(
                    color: cells[i] == 0 ? ink.withValues(alpha: widget.mine ? 0.1 : 0.06) : _drawColours[(cells[i] - 1) % _drawColours.length],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
          ],
        ),
        if (!over && iDraw) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              for (var c = 1; c <= _drawColours.length; c++)
                GestureDetector(
                  onTap: () => setState(() => _colour = c),
                  child: Container(
                    width: 26,
                    height: 26,
                    margin: const EdgeInsets.only(left: 4),
                    decoration: BoxDecoration(
                      color: _drawColours[c - 1],
                      shape: BoxShape.circle,
                      border: Border.all(color: _colour == c ? accent : ink.withValues(alpha: 0.2), width: _colour == c ? 3 : 1),
                    ),
                  ),
                ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: () => setState(() => _colour = 0),
                child: Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: _colour == 0 ? accent : ink.withValues(alpha: 0.2), width: _colour == 0 ? 3 : 1),
                  ),
                  child: Icon(Icons.backspace_outlined, size: 14, color: ink.withValues(alpha: 0.7)),
                ),
              ),
            ],
          ),
        ],
        if (!over && !iDraw) ...[
          const SizedBox(height: 8),
          Text(strings('whichWord'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: ink)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < options.length; i++)
                OutlinedButton(
                  onPressed: _busy ? null : () => _drawPick(i),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    side: BorderSide(color: accent.withValues(alpha: 0.45)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: Text(options[i], style: TextStyle(fontSize: 13, color: ink)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Future<void> _answer(int choice) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'answer', 'choice': choice});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _triviaView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final turn = state['turn'] as int? ?? 0;
    final index = (state['index'] as int? ?? 0).clamp(0, triviaBank.length - 1);
    final q = triviaBank[over ? triviaBank.length - 1 : index];
    final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
    final last = state['last'] as Map?;
    final myScore = (scores[_viewer] ?? 0) as int;
    final theirScore = (scores[other] ?? 0) as int;
    final theirName = widget.names[other] ?? '';
    final myTurn = !over && players.isNotEmpty && players[turn % players.length] == _viewer;

    final Widget status;
    if (over) {
      status = Text(
        winner == null ? strings('tie') : (winner == _viewer ? strings('youWon') : strings('youLost', {'name': theirName})),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = Text(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.quiz_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('trivia'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
            Text('${(over ? triviaBank.length : index + 1)}/${triviaBank.length}', textDirection: TextDirection.ltr, style: TextStyle(fontSize: 11, color: ink.withValues(alpha: 0.7))),
          ],
        ),
        const SizedBox(height: 8),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Expanded(child: Text(widget.names[_viewer] ?? '', style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
              Text('$myScore : $theirScore', textDirection: TextDirection.ltr, style: TextStyle(fontWeight: FontWeight.w800, color: accent)),
              Expanded(child: Text(theirName, textAlign: TextAlign.end, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(q.q, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: ink)),
        const SizedBox(height: 8),
        for (var i = 0; i < q.options.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: OutlinedButton(
              onPressed: (_busy || !myTurn || over) ? null : () => _answer(i),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(36),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                side: BorderSide(color: accent.withValues(alpha: 0.45)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(q.options[i], style: TextStyle(fontSize: 13, color: ink)),
              ),
            ),
          ),
        if (last != null) ...[
          const SizedBox(height: 4),
          Text(
            last['correct'] == true
                ? strings('correct')
                : '${strings('wrongAnswer')} - ${strings('answerWas', {'answer': q.options[(last['answer'] as int?) ?? 0]})}',
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8)),
          ),
        ],
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Future<void> _vote(String choice) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'vote', 'choice': choice});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _wyrView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final index = (state['index'] as int? ?? 0).clamp(0, wyrQuestions.length - 1);
    final q = wyrQuestions[over ? wyrQuestions.length - 1 : index];
    final votes = Map<String, dynamic>.from((state['votes'] as Map?) ?? const {});
    final myVote = votes[_viewer] as String?;
    final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
    final last = state['last'] as Map?;
    final myScore = (scores[_viewer] ?? 0) as int;
    final theirScore = (scores[other] ?? 0) as int;
    final theirName = widget.names[other] ?? '';

    final Widget status;
    if (over) {
      status = Text(
        winner == null ? strings('tie') : (winner == _viewer ? strings('youWon') : strings('youLost', {'name': theirName})),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = Text(myVote == null ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    Widget option(String choice) {
      final chosen = myVote == choice;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: OutlinedButton(
            onPressed: (_busy || myVote != null || over) ? null : () => _vote(choice),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
              side: BorderSide(color: chosen ? accent : accent.withValues(alpha: 0.45), width: chosen ? 2 : 1),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: Text(choice, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: ink)),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.compare_arrows_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('wouldYouRather'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
            Text(strings('questionN', {'n': '${(over ? wyrQuestions.length : index + 1)}/${wyrQuestions.length}'}), style: TextStyle(fontSize: 11, color: ink.withValues(alpha: 0.7))),
          ],
        ),
        const SizedBox(height: 8),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Expanded(child: Text(widget.names[_viewer] ?? '', style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
              Text('$myScore : $theirScore', textDirection: TextDirection.ltr, style: TextStyle(fontWeight: FontWeight.w800, color: accent)),
              Expanded(child: Text(theirName, textAlign: TextAlign.end, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(children: [option(q[0]), option(q[1])]),
        if (last != null) ...[
          const SizedBox(height: 8),
          Text(
            last['agree'] == true ? strings('youAgreed') : strings('youDiffered'),
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8)),
          ),
        ],
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Future<void> _guess(String letter) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'letter', 'choice': letter});
      if (mounted) setState(() => _game = {...g, 'state': next, 'status': next['over'] == true ? 'finished' : null});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _wordView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final picker = players.isNotEmpty ? players[0] : '';
    final guesser = players.length > 1 ? players[1] : '';
    final word = (_secret['word'] as String?) ?? (state['reveal'] as String?) ?? '';
    final found = List<String>.from((state['found'] as List?) ?? const []);
    final wrong = List<String>.from((state['wrong'] as List?) ?? const []);
    final maxWrong = state['maxWrong'] as int? ?? 6;
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final iGuess = guesser == _viewer;
    final theirName = widget.names[winner == _viewer ? (iGuess ? picker : guesser) : (iGuess ? picker : guesser)] ?? '';

    final Widget status;
    if (over) {
      final iWon = winner == _viewer;
      status = Text(
        iWon ? strings('youWon') : strings('youLost', {'name': widget.names[winner] ?? theirName}),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = Text(
        iGuess ? strings('yourTurn') : strings('waitingOther'),
        style: TextStyle(fontWeight: FontWeight.w700, color: ink),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.abc_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('wordGuess'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final ch in word.split(''))
              Container(
                width: 26,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: ink.withValues(alpha: widget.mine ? 0.12 : 0.07),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: ink.withValues(alpha: 0.15)),
                ),
                child: Text(
                  (over || found.contains(ch)) ? ch : '؟',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: ink),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '${strings('wrongLetters')}: ${wrong.isEmpty ? '-' : wrong.join(' ')}'
          '   ${wrong.length}/$maxWrong',
          style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)),
        ),
        if (!over && iGuess) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final l in wordLetters)
                SizedBox(
                  width: 28,
                  height: 28,
                  child: OutlinedButton(
                    onPressed: (_busy || found.contains(l) || wrong.contains(l)) ? null : () => _guess(l),
                    style: OutlinedButton.styleFrom(
                      padding: EdgeInsets.zero,
                      side: BorderSide(color: accent.withValues(alpha: 0.5)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    child: Text(l, style: TextStyle(fontSize: 13, color: ink)),
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Future<void> _place(int index) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'play', 'index': index});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _xoView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final board = state['board'] as String? ?? emptyBoard();
    final turn = state['turn'] as int? ?? 0;
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final line = List<int>.from((state['line'] as List?) ?? const []);
    final myName = widget.names[_viewer] ?? '';
    final theirName = widget.names[other] ?? '';
    final myTurn = !over && players.isNotEmpty && players[turn % players.length] == _viewer;

    final Widget status;
    if (over) {
      status = Text(
        winner == null
            ? strings('tie')
            : winner == _viewer
                ? strings('youWon')
                : strings('youLost', {'name': theirName}),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = Text(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.grid_on_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('ticTacToe'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: Text(myName, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
            Expanded(child: Text(theirName, textAlign: TextAlign.end, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
          ],
        ),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (var i = 0; i < 9; i++) _xoTile(i, board, line, ink, accent, over),
          ],
        ),
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Widget _xoTile(int i, String board, List<int> line, Color ink, Color accent, bool over) {
    final mark = board[i];
    final hot = line.contains(i);
    return GestureDetector(
      onTap: over ? null : () => _place(i),
      child: Container(
        margin: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: hot ? accent.withValues(alpha: widget.mine ? 0.3 : 0.2) : ink.withValues(alpha: widget.mine ? 0.1 : 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: hot ? accent.withValues(alpha: 0.8) : ink.withValues(alpha: 0.15)),
        ),
        child: Center(
          child: mark == '-'
              ? const SizedBox.shrink()
              : Icon(
                  mark == 'x' ? Icons.close_rounded : Icons.circle_outlined,
                  size: 26,
                  color: mark == 'x' ? accent : ink.withValues(alpha: 0.75),
                ),
        ),
      ),
    );
  }

  static const _memoryIcons = <IconData>[
    Icons.pets,
    Icons.star_rounded,
    Icons.favorite_rounded,
    Icons.music_note_rounded,
    Icons.bolt_rounded,
    Icons.cloud_rounded,
  ];

  Future<void> _flip(int index) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'flip', 'index': index});
      if (mounted) setState(() => _game = {...g, 'state': next});
      if (next['missPending'] == true) {
        await Future<void>.delayed(const Duration(milliseconds: 950));
        final settled = await api.gameMove(widget.gameId, {'a': 'settle'});
        if (mounted) setState(() => _game = {...g, 'state': settled});
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _memoryView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
    final deck = List<int>.from(state['deck'] as List);
    final open = List<int>.from((state['open'] as List?) ?? const []);
    final matched = List<int>.from((state['matched'] as List?) ?? const []);
    final turn = state['turn'] as int? ?? 0;
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final myName = widget.names[_viewer] ?? '';
    final theirName = widget.names[other] ?? '';
    final myScore = (scores[_viewer] ?? 0) as int;
    final theirScore = (scores[other] ?? 0) as int;
    final myTurn = players.isNotEmpty && players[turn % players.length] == _viewer;

    final Widget status;
    if (over) {
      status = Text(
        winner == null ? strings('tie') : (winner == _viewer ? strings('youWon') : strings('youLost', {'name': theirName})),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = Text(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.grid_view_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('memoryMatch'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
          ],
        ),
        const SizedBox(height: 8),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Expanded(child: Text(myName, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
              Text('$myScore : $theirScore', textDirection: TextDirection.ltr, style: TextStyle(fontWeight: FontWeight.w800, color: accent)),
              Expanded(child: Text(theirName, textAlign: TextAlign.end, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
            ],
          ),
        ),
        const SizedBox(height: 10),
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (var i = 0; i < deck.length; i++) _memoryTile(i, deck, open, matched, ink, accent),
          ],
        ),
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Widget _memoryTile(int i, List<int> deck, List<int> open, List<int> matched, Color ink, Color accent) {
    final faceUp = open.contains(i) || matched.contains(i);
    final found = matched.contains(i);
    return GestureDetector(
      onTap: () => _flip(i),
      child: Container(
        margin: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: found
              ? accent.withValues(alpha: widget.mine ? 0.28 : 0.18)
              : faceUp
                  ? accent.withValues(alpha: widget.mine ? 0.18 : 0.12)
                  : ink.withValues(alpha: widget.mine ? 0.12 : 0.07),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: faceUp ? accent.withValues(alpha: 0.75) : ink.withValues(alpha: 0.15)),
        ),
        child: Center(
          child: Icon(
            faceUp ? _memoryIcons[deck[i] % _memoryIcons.length] : Icons.question_mark_rounded,
            size: 22,
            color: faceUp ? accent : ink.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
  }

  IconData _pickIcon(String pick) =>
      pick == 'rock' ? Icons.circle : (pick == 'paper' ? Icons.crop_square : Icons.content_cut);

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final palette = AppScope.of(context).palette;
    final ink = widget.mine ? Colors.white : Theme.of(context).colorScheme.onSurface;
    final accent = widget.mine ? Colors.white : palette.seed;
    final g = _game;
    if (g == null) {
      return const SizedBox(height: 56, child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))));
    }
    final state = Map<String, dynamic>.from(g['state'] as Map);
    final rowStatus = (g['status'] as String?) ?? 'open';
    final settled = state['over'] == true || state['winner'] != null;
    final closed = state['abandoned'] == true || rowStatus == 'abandoned' || (rowStatus == 'finished' && !settled);
    if (closed) {
      return _closedView(state, ink, accent, strings);
    }
    final playerIds = ((state['players'] as List?) ?? const []).map((e) => e.toString()).toList();
    final spectator = playerIds.isNotEmpty && !playerIds.contains(widget.me);
    if (spectator) {
      final who = playerIds.map((id) => widget.names[id] ?? '').where((n) => n.isNotEmpty).join(' - ');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IgnorePointer(child: _gameView(context, state, ink, accent, SpectatorStrings(strings.isArabic, widget.names[playerIds.first] ?? ''))),
          const SizedBox(height: 4),
          Text(strings('watching', {'who': who}), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.7))),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IgnorePointer(ignoring: settled, child: _gameView(context, state, ink, accent, strings)),
        if (!settled) ...[
          const SizedBox(height: 2),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: _busy ? null : _endGame,
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(strings('endGame'), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.7))),
            ),
          ),
        ],
      ],
    );
  }

  Widget _gameView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    if (state.containsKey('deck')) {
      return _memoryView(context, state, ink, accent, strings);
    }
    if (state.containsKey('board')) {
      return _xoView(context, state, ink, accent, strings);
    }
    if (_game?['kind'] == 'word' || state.containsKey('word')) {
      return _wordView(context, state, ink, accent, strings);
    }
    if (state.containsKey('votes')) {
      return _wyrView(context, state, ink, accent, strings);
    }
    if (state.containsKey('turn') && state.containsKey('index')) {
      return _triviaView(context, state, ink, accent, strings);
    }
    if (state.containsKey('cells')) {
      return _drawView(context, state, ink, accent, strings);
    }
    if (state.containsKey('clues')) {
      return _forbiddenView(context, state, ink, accent, strings);
    }
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
    final picks = Map<String, dynamic>.from((state['picks'] as Map?) ?? const {});
    final winner = state['winner'] as String?;
    final last = state['last'] as Map?;
    final myPick = picks[_viewer] as String?;
    final myName = widget.names[_viewer] ?? '';
    final theirName = widget.names[other] ?? '';
    final myScore = (scores[_viewer] ?? 0) as int;
    final theirScore = (scores[other] ?? 0) as int;

    Widget status;
    if (winner != null) {
      status = Text(
        winner == _viewer ? strings('youWon') : strings('youLost', {'name': theirName}),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else if (myPick != null) {
      status = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_pickIcon(myPick), size: 18, color: ink),
          const SizedBox(width: 6),
          Flexible(child: Text(strings('waitingOther'), style: TextStyle(color: ink.withValues(alpha: 0.8)))),
        ],
      );
    } else {
      status = Text(strings('yourTurn'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.back_hand_outlined, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('rps'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
            Text(strings('roundN', {'n': '${state['round'] ?? 1}'}), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.7))),
          ],
        ),
        const SizedBox(height: 8),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              Expanded(child: Text(myName, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
              Text(
                '$myScore : $theirScore',
                textDirection: TextDirection.ltr,
                style: TextStyle(fontWeight: FontWeight.w800, color: accent),
              ),
              Expanded(child: Text(theirName, textAlign: TextAlign.end, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
            ],
          ),
        ),
        const SizedBox(height: 10),
        status,
        if (winner == null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              for (final pick in rpsPicks)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: OutlinedButton(
                      onPressed: _busy ? null : () => _pick(pick),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
                        side: BorderSide(color: accent.withValues(alpha: widget.mine ? 0.6 : 0.5)),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(_pickIcon(pick), size: 20, color: accent),
                          const SizedBox(height: 4),
                          Text(strings(pick), style: TextStyle(fontSize: 11, color: ink)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
        if (last != null) ...[
          const SizedBox(height: 8),
          Text(
            '${strings('roundN', {'n': '${last['round']}'})}: '
            '${(() {
              final result = last['result'] as String? ?? '';
              if (result == 'draw') return strings('tie');
              return result == 'win:${_viewer}' ? strings('youWon') : strings('youLost', {'name': theirName});
            })()}',
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)),
          ),
        ],
      ],
    );
  }
}
