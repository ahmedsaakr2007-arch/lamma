import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show Directory;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:record/record.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthState, AuthChangeEvent, AuthException, PostgrestException;
import 'package:flutter/semantics.dart' show SemanticsService;

import 'api.dart';
import 'diagnostics.dart';
import 'local_copy.dart';
import 'legacy_auth.dart';
import 'ios_info.dart' if (dart.library.html) 'ios_info_web.dart';
import 'e2e.dart' show passphraseOk;
import 'e2e_session.dart' show E2eeNotReady, E2eeState;
import 'outbox.dart';
import 'secure_screen.dart';
import 'e2e_ui.dart';
import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'game.dart';
import 'i18n.dart';
import 'group_ui.dart';
import 'numerals.dart';
import 'theme.dart';
import 'update_check.dart';
import 'update_bar.dart';
import 'reload_stub.dart' if (dart.library.html) 'reload_web.dart';
import 'account_flow.dart';
import 'help_ui.dart';

/// Mouse drags should scroll lists too, not only touch: on the web build a
/// person with a mouse otherwise cannot scroll a long list.
class _ScrollBehavior extends MaterialScrollBehavior {
  const _ScrollBehavior();
  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
      };
}

/// Lamma: a phone-first chat with games inside the conversation.
/// Stage 1: accounts by phone number, direct chats and groups, sending and
/// receiving through the server, read receipts, typing, last seen, search,
/// archive, pin and mute.

/// Loaded from assets/theme/lamma-theme-tokens.json before the first frame, so
/// the app never paints in the wrong theme and then swaps.
late final ThemeTokens lamTokens;

/// The theme choice survives restarts; dark is what a fresh install gets.
const _themeKey = 'lamma_theme';

/// Test-only: builds with --dart-define=TEXT_SCALE=2.0 render at that scale so
/// the maximum system text size can be checked. 1.0 in every normal build.
const int _debugTextScalePct = int.fromEnvironment('TEXT_SCALE_PCT', defaultValue: 100);
final double _debugTextScale = _debugTextScalePct / 100.0;
bool _startDark = true;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Local only: the last failures stay on this device until the person copies
  // them out from settings. Nothing here sends anything anywhere.
  await LamLog.instance.load();
  LamLog.install();
  await initServer();
  try {
    lamTokens = await ThemeTokens.load();
  } catch (e) {
    // No silent fallback: a missing or broken token file shows the reason.
    runApp(ThemeFailureApp(message: '$e'));
    return;
  }
  try {
    final saved = await SecureKeyStore().read(_themeKey);
    if (saved != null) _startDark = saved != 'light';
  } catch (e, st) {
    LamLog.instance.record('ui', e, st);
    _startDark = true;
  }
  runZonedGuarded(
    () => runApp(const LammaApp()),
    (error, stack) => LamLog.instance.record('zone', error, stack),
  );
}

/// Shown only when the theme token file cannot be read or parsed.
class ThemeFailureApp extends StatelessWidget {
  const ThemeFailureApp({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Theme could not load', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                Text(message),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class AppState extends ChangeNotifier {
  AppState(this.api);

  final LammaApi api;
  bool arabic = true;
  /// Dark is the default; the person can switch to light in settings and the
  /// choice is remembered.
  bool dark = _startDark;
  Profile? me;
  bool ready = false;
  /// True after a password-reset code signed the person in: the next screen asks for a new password.
  bool mustSetPassword = false;

  Strings get strings => Strings(arabic);

  Future<void> boot() async {
    try {
      if (api.userId != null) {
        me = await api.myProfile();
        if (me != null) await api.touchLastSeen();
      }
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      me = null;
    }
    ready = true;
    notifyListeners();
  }

  void passwordSet() {
    mustSetPassword = false;
    notifyListeners();
  }

  void signedOut() {
    me = null;
    mustSetPassword = false;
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

  void setDarkTheme(bool value) {
    dark = value;
    notifyListeners();
    // Fire and forget: the in-memory choice already applied.
    SecureKeyStore().write(_themeKey, value ? 'dark' : 'light').catchError((_) {});
  }

  Future<void> signOut() async {
    await api.signOut();
    me = null;
    mustSetPassword = false;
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

  /// Set when the site says this build is older than it accepts. The gate sits
  /// in front of everything, login and passphrase included: a build that is too
  /// old to send encrypted messages must not reach a screen where it can send
  /// anything, and it must be testable without an account.
  UpdateInfo? _gate;

  @override
  void initState() {
    super.initState();
    state.boot();
    checkForUpdate().then((info) {
      if (!mounted) return;
      final min = info?.minBuild;
      if (min != null && buildNumber < min) setState(() => _gate = info);
    });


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
            scrollBehavior: const _ScrollBehavior(),
            debugShowCheckedModeBanner: false,
            locale: Locale(strings.locale),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: buildTheme(lamTokens.light),
            darkTheme: buildTheme(lamTokens.dark),
            themeMode: state.dark ? ThemeMode.dark : ThemeMode.light,
            builder: (context, child) => StringsScope(
              strings: strings,
              child: MediaQuery(
                data: _debugTextScale == 1.0
                    ? MediaQuery.of(context)
                    : MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(_debugTextScale)),
                child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: child ?? const SizedBox.shrink(),
                ),
                ),
              ),
            ),
            home: _gate != null
                ? UpdateBlocked(
                    title: strings('updateBlockTitle'),
                    // A browser cannot install an APK. There the way out is a
                    // reload, so both the words and the action follow the
                    // platform: same screen, different way out.
                    body: kIsWeb ? strings('updateBlockBodyWeb') : strings('updateBlockBody'),
                    action: kIsWeb ? strings('updateBlockReload') : strings('updateBlockDo'),
                    icon: kIsWeb ? Icons.refresh : Icons.system_update,
                    onTap: () {
                      if (kIsWeb) {
                        hardReload();
                      } else {
                        launchUrl(Uri.parse(_gate!.url), mode: LaunchMode.externalApplication);
                      }
                    },
                  )
                : !state.ready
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
  bool _forgot = false;
  bool _busy = false;
  ErrMsg? _error;
  String? _noticeEmail;
  int _resendIn = 0;
  Timer? _resendTimer;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _email.dispose();
    _name.dispose();
    _password.dispose();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  /// The server takes one code per email per minute, so the button counts down.
  void _startResendCountdown() {
    _resendTimer?.cancel();
    _resendIn = 60;
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() {
        _resendIn = _resendIn > 0 ? _resendIn - 1 : 0;
        if (_resendIn == 0) t.cancel();
      });
    });
  }

  Widget _resendRow(Strings strings) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          onPressed: (_busy || _resendIn > 0) ? null : _resend,
          icon: const Icon(Icons.refresh, size: 18),
          label: Text(_resendIn > 0 ? strings.resendInText(_resendIn) : strings('resend')),
        ),
      );

  Future<void> _resend() async {
    final state = AppScope.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_forgot) {
        await state.api.sendConfirmCode(_email.text);
      } else {
        await state.api.sendSignupCode(email: _email.text, phone: _phone.text);
      }
      if (!mounted) return;
      setState(() {
        _noticeEmail = _email.text.trim();
        _startResendCountdown();
      });
    } catch (e) {
      if (!mounted) return;
      final code = e is AuthException ? (e.code ?? '') : '';
      setState(() => _error = ErrMsg(code == 'email_address_invalid' ? 'badEmail' : 'tryLater'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    final state = AppScope.of(context);
    if (_old ? _email.text.trim().length < 6 : (!_email.text.contains('@') || _email.text.trim().length < 5)) {
      setState(() => _error = ErrMsg('badEmail'));
      return;
    }
    if (_signUp && !_codeSent && _phone.text.replaceAll(RegExp(r'[^0-9]'), '').length < 8) {
      setState(() => _error = ErrMsg('badPhone'));
      return;
    }
    if (_signUp && _codeSent && _code.text.trim().length < 6) {
      setState(() => _error = ErrMsg('badCode'));
      return;
    }
    if (_forgot && _codeSent && _code.text.trim().length < 6) {
      setState(() => _error = ErrMsg('badCode'));
      return;
    }
    if (!_signUp && !_forgot && _password.text.isEmpty) {
      setState(() => _error = ErrMsg('wrongCredentials'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _noticeEmail = null;
    });
    try {
      if (_forgot) {
        if (!_codeSent) {
          await state.api.sendConfirmCode(_email.text);
          if (mounted) {
            setState(() {
              _codeSent = true;
              _noticeEmail = _email.text.trim();
              _startResendCountdown();
            });
          }
          return;
        }
        await state.api.verifyEmailCode(_email.text, _code.text);
        state.mustSetPassword = true;
      } else if (_signUp) {
        if (!_codeSent) {
          // page 1: a code goes to the email; a wrong address receives nothing
          await state.api.sendSignupCode(email: _email.text, phone: _phone.text);
          if (mounted) {
            setState(() {
              _codeSent = true;
              _noticeEmail = _email.text.trim();
              _startResendCountdown();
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
      _forgot = false;
    } catch (e) {
      // The sentence a person sees hides the server's answer; the log keeps it.
      LamLog.instance.record('auth', e);
      final code = e is AuthException ? (e.code ?? '') : '';
      // A failure that is not the server judging the credentials must not be
      // dressed up as one: "wrong email or password" is an accusation, and a
      // network or form problem is not the person's mistake.
      if (code.isEmpty && !_signUp && !_forgot) {
        setState(() => _error = ErrMsg('tryLater'));
        return;
      }
      final key = switch (code) {
        'user_already_exists' || 'email_exists' => 'emailTaken',
        'weak_password' => 'shortPassword',
        'email_not_confirmed' => 'confirmFirst',
        'over_email_send_rate_limit' || 'over_request_rate_limit' || 'over_sms_send_rate_limit' => 'tryLater',
        'email_address_invalid' || 'validation_failed' => 'badEmail',
        'otp_expired' => 'codeExpired',
        'code_locked' => 'codeLocked',
        'bad_code' => 'badCode',
        'send_failed' => 'tryLater',
        // Signups closed on the project (422 signup_disabled). Its own line:
        // "wrong email or password" would accuse someone of a mistake they did
        // not make, and "try later" hides that the door is shut on purpose.
        'signup_disabled' => 'signupClosed',
        _ => _signUp ? (_codeSent ? 'badCode' : 'tryLater') : (_forgot ? 'badCode' : 'wrongCredentials'),
      };
      if (key == 'codeLocked' || key == 'codeExpired') {
        // the code is dead: back to the first step so a new one can be requested
        _codeSent = false;
        _code.clear();
        setState(() => _error = ErrMsg(key));
        return;
      }
      // The server is the only judge of wrong tries: it kills the code at 5 and
      // tells us how many are left, so show that count instead of a local timer.
      if (e is BadCodeException && key == 'badCode') {
        setState(() => _error = ErrMsg('badCodeLeft', n: e.left));
        return;
      }
      setState(() => _error = ErrMsg(key));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
    final palette = LamTokens.of(context);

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
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 26),
                    decoration: BoxDecoration(color: palette.avatarSurface, borderRadius: BorderRadius.circular(28)),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(color: palette.primary, borderRadius: BorderRadius.circular(10)),
                            ),
                            const SizedBox(width: 10),
                            Text(strings('app'), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: palette.text)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(strings('tagline'), textAlign: TextAlign.center, style: TextStyle(color: palette.text.withValues(alpha: 0.78))),
                      ],
                    ),
                  ),
                  const SizedBox(height: 26),
                  TextField(
                    key: ValueKey(_old ? 'login-phone' : 'login-email'),
                    controller: _email,
                    enabled: !((_signUp || _forgot) && _codeSent),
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
                      const SizedBox(height: 6),
                      Text(strings('spamHint'), style: Theme.of(context).textTheme.bodySmall),
                      _resendRow(strings),
                    ],
                  ] else if (_forgot) ...[
                    if (_codeSent) ...[
                      TextField(
                        key: const ValueKey('forgot-code'),
                        controller: _code,
                        autofocus: true,
                        keyboardType: TextInputType.number,
                        textDirection: TextDirection.ltr,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(8)],
                        onSubmitted: (_) => _submit(),
                        decoration: InputDecoration(labelText: strings('codeLabel')),
                      ),
                      const SizedBox(height: 6),
                      Text(strings('spamHint'), style: Theme.of(context).textTheme.bodySmall),
                      _resendRow(strings),
                    ],
                  ] else
                    TextField(
                      controller: _password,
                      obscureText: true,
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(labelText: strings('password')),
                    ),
                  if (_noticeEmail != null) ...[
                    const SizedBox(height: 12),
                    Text(strings('codeSent', {'email': _noticeEmail!}), style: TextStyle(color: LamTokens.of(context).emphasis, fontWeight: FontWeight.w600)),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!.text(strings), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(strings(_signUp || _forgot ? (_codeSent ? 'confirmCode' : 'sendCode') : 'enter')),
                  ),
                  const SizedBox(height: 8),
                  if (!_signUp && !_old)
                    TextButton(
                      onPressed: () => setState(() {
                        _forgot = !_forgot;
                        _error = null;
                        _noticeEmail = null;
                        _codeSent = false;
                        _code.clear();
                      }),
                      child: Text(strings(_forgot ? 'backToLogin' : 'forgotPw')),
                    ),
                  TextButton(
                    onPressed: () => setState(() {
                      _signUp = !_signUp;
                      _forgot = false;
                      _old = false;
                      _error = null;
                      _noticeEmail = null;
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
                  if (kIsWeb && isIosDevice() && !isIosInstalled())
                    Padding(
                      padding: const EdgeInsets.only(top: 4, left: 16, right: 16),
                      child: Text(strings('iosInstallHint'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
                    ),
                  if (kIsWeb)
                    isIosDevice()
                        ? Padding(
                            padding: const EdgeInsets.only(top: 8, left: 16, right: 16),
                            child: Text(strings('iosAndroidOnly'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
                          )
                        : TextButton.icon(
                            onPressed: () => launchUrl(Uri.parse(androidDownloadUrl), mode: LaunchMode.externalApplication),
                            icon: const Icon(Icons.android),
                            label: Text(strings('installApp')),
                          ),
                  if (kIsWeb)
                    TextButton(
                      onPressed: () => launchUrl(Uri.base.resolve('/about.html?lang=${strings.locale}'), mode: LaunchMode.externalApplication),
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
  ErrMsg? _error;

  Future<void> _save() async {
    final state = AppScope.of(context);
    final value = _name.text.trim().toLowerCase();
    if (!usernamePattern.hasMatch(value)) {
      setState(() => _error = ErrMsg('badUsername'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await state.api.setUsername(value);
      if (!ok) {
        if (mounted) setState(() => _error = ErrMsg('usernameTaken'));
        return;
      }
      await state.refreshProfile();
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) setState(() => _error = ErrMsg('loadFailed'));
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
                    Text(_error!.text(strings), style: TextStyle(color: Theme.of(context).colorScheme.error)),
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

  /// A newer build on the site, when there is one: shows the update icon.
  UpdateInfo? _update;

  /// In a browser: the bar at the top offering the newer build.
  bool _bar = false;
  Timer? _updateTimer;

  @override
  void initState() {
    super.initState();
    _load();
    _askForUpdate();
    _watchUpdates();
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
    _updateTimer?.cancel();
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
    } catch (e, st) { LamLog.instance.record('ui', e, st); }
  }

  /// A browser keeps running the build it was loaded with. Ask the site every
  /// minute so a new deploy can show the bar.
  void _watchUpdates() {
    if (!kIsWeb) return;
    _updateTimer = Timer.periodic(const Duration(seconds: 60), (_) => _askForUpdate());
  }

  /// Reloads into the newest build in a browser; on a phone it opens the site
  /// so the new APK can be installed over the old one.
  Future<void> _installUpdate() async {
    if (kIsWeb) {
      await hardReload();
      return;
    }
    await _startUpdate();
  }

  /// Opens the site so the person can download and install the new build.
  Future<void> _startUpdate() async {
    final info = _update;
    if (info == null) return;
    await launchUrl(Uri.parse(info.url), mode: LaunchMode.externalApplication);
  }

  Future<void> _askForUpdate() async {
    final info = await checkForUpdate();
    if (info == null || !mounted) return;
    if (kIsWeb) {
      // A bar at the top, not a dialog: one message however many deploys
      // happened, and one tap takes the newest.
      if (!_bar) setState(() { _update = info; _bar = true; });
      return;
    }
    setState(() => _update = info);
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
    if (go == true) await _startUpdate();
  }

  Future<void> _load() async {
    if (_loadingNow) return;
    _loadingNow = true;
    try {
      await _loadOnce();
      if (mounted && _loadFailed) setState(() => _loadFailed = false);
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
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
      final link = 'https://getlamma.netlify.app';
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

  /// The new-chat screen, a full page from the top like WhatsApp: search, the
  /// three creation rows, then my people and my groups.
  Future<void> _chatActions() async {
    final result = await Navigator.of(context).push<NewChatResult>(
      MaterialPageRoute(builder: (_) => NewChatPage(chats: _chats)),
    );
    if (result == null || !mounted) return;
    if (result.action == 'person') {
      final typed = result.username;
      if (typed == null) {
        await _startByNumber();
      } else {
        await _startWithUsername(typed);
      }
    } else if (result.action == 'join') {
      await _joinGroup();
    } else if (result.action == 'group') {
      await _newGroup();
    } else if (result.action == 'open') {
      await _openChat(result.id!, result.title ?? '');
    } else if (result.action == 'refresh') {
      await _load();
    }
  }

  /// A username typed straight into the search. A name that is not registered
  /// gets the invite dialog instead of nothing happening.
  Future<void> _startWithUsername(String username) async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final profile = await state.api.findByUsername(username);
    if (!mounted) return;
    if (profile == null) {
      final link = 'https://getlamma.netlify.app';
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(strings('inviteTitle')),
          content: SelectableText(strings('inviteText', {'link': link})),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(strings('ok'))),
          ],
        ),
      );
      return;
    }
    if (profile.id == state.api.userId) return;
    final id = await state.api.openDirectWith(profile);
    if (!mounted) return;
    await _openChat(id, profile.name);
  }

  /// New group in two steps like WhatsApp: pick the people, then name it.
  Future<void> _newGroup() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final picked = await Navigator.of(context).push<List<Profile>>(MaterialPageRoute(
      builder: (_) => MemberPickerPage(title: strings('selectMembers'), known: _contacts()),
    ));
    if (picked == null || picked.isEmpty || !mounted) return;
    final name = await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => GroupNamePage(members: picked, myName: AppScope.of(context).me?.name),
    ));
    if (name == null || !mounted) return;
    try {
      final id = await state.api.createGroup(name, [for (final p in picked) p.id]);
      if (!mounted) return;
      await _openChat(id, name);
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('somethingWrong'))));
      }
    }
  }

  /// People I already have a chat with, so the pickers have someone to show.
  List<Profile> _contacts() {
    final me = AppScope.of(context).api.userId;
    final seen = <String, Profile>{};
    for (final c in _chats) {
      if (c.isGroup) continue;
      for (final id in c.memberIds) {
        if (id == me) continue;
        final p = c.members[id];
        if (p != null) seen[id] = p;
      }
    }
    return seen.values.toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<void> _joinGroup() async {
    final result = await Navigator.of(context).push<NewChatResult>(MaterialPageRoute(
      builder: (_) => JoinGroupPage(myGroupIds: {for (final c in _chats) c.id}),
    ));
    if (result == null || !mounted) return;
    if (result.action == 'open') await _openChat(result.id!, result.title ?? '');
  }

  String _stamp(BuildContext context, DateTime? at, Strings strings) {
    if (at == null) return '';
    final now = DateTime.now();
    final d = at.toLocal();
    final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
    if (days == 0) return lamDigits(TimeOfDay.fromDateTime(d).format(context), context);
    if (days == 1) return strings('yesterday');
    final sameYear = d.year == now.year;
    return lamDigits(sameYear ? '${d.day}/${d.month}' : '${d.day}/${d.month}/${d.year}', context);
  }

  /// 0 chats, 1 games, 2 settings: the bottom bar Ahmed picked.
  int _tab = 0;

  void _say(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Height of the "Powered by Netlify" badge the free plan injects at the
  /// bottom right, in the one case where it can cover the tab bar: the web
  /// build served from that host on a screen narrow enough for the bar to run
  /// under it. Zero everywhere else.
  double _badgeSpace(BuildContext context) {
    if (!kIsWeb) return 0;
    final String host;
    try {
      host = Uri.base.host;
    } catch (_) {
      return 0;
    }
    if (host != 'getlamma.netlify.app' && !host.endsWith('.netlify.app')) return 0;
    return MediaQuery.sizeOf(context).width < 1100 ? 64 : 0;
  }

  Widget _tabItem(int index, IconData icon, String label, Color active, Color quiet) {
    final on = _tab == index;
    final colour = on ? active : quiet;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _tab = index),
        child: SizedBox(
          height: 58,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // The selected tab carries a short bar: colour and weight alone
              // did not read as "selected" in the light theme.
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                height: 3,
                width: on ? 26 : 0,
                decoration: BoxDecoration(color: active, borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(height: 5),
              Icon(icon, size: 24, color: colour),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: colour, fontWeight: on ? FontWeight.w700 : FontWeight.w500),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _card({required Widget child, required Color border, required VoidCallback? onTap}) {
    final surface = Theme.of(context).colorScheme.surface;
    return Material(
      color: surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: border)),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: child,
        ),
      ),
    );
  }

  /// The games tab starts a game from here: pick the game, then the chat.
  Widget _gamesTab(LamTokens palette, Color border, Color quiet) {
    final strings = AppScope.of(context).strings;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: gameKinds.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final g = gameKinds[index];
        return _card(
          border: border,
          onTap: () => _startGameFromTab(g, palette),
          child: Row(
            children: [
              Icon(g.icon, size: 24, color: palette.muted),
              const SizedBox(width: 12),
              Expanded(
                child: Text(isolateBidi(strings(g.label)), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ),
              // chevron_right already mirrors itself (matchTextDirection), so asking for
              // chevron_left in RTL flipped it back and the arrow pointed away from
              // the content. One icon, framework does the mirroring.
              Icon(Icons.chevron_right, size: 20, color: quiet),
            ],
          ),
        );
      },
    );
  }

  Future<void> _startGameFromTab(GameKind g, LamTokens palette) async {
    final strings = AppScope.of(context).strings;
    final state = AppScope.of(context);
    final me = state.api.userId ?? '';
    // Two-player games need one opponent, so only one-to-one chats are offered.
    final targets = _chats.where((c) => !c.isGroup).toList();
    if (targets.isEmpty) {
      _say(strings('noChats'));
      return;
    }
    final picked = await showModalBottomSheet<Chat>(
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
              child: Text(strings('pickChat'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            for (final c in targets)
              ListTile(
                leading: AvatarCircle(
                  profile: c.otherProfile(me),
                  radius: 20,
                  color: palette.primary,
                  fallback: const Icon(Icons.person),
                ),
                title: Text(isolateBidi(c.titleFor(me, strings('app')))),
                onTap: () => Navigator.pop(sheet, c),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final other = picked.otherProfile(me);
    if (other == null) return;
    try {
      final game = await state.api.createGame(picked.id, g.kind, players: [me, other.id]);
      await state.api.sendGame(picked.id, game['id'] as String);
      await _openChat(picked.id, picked.titleFor(me, strings('app')));
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) _say(strings('uploadFailed'));
    }
  }

  Widget _chatsTab(String me, List<Chat> visible, LamTokens palette, Color border, Color quiet) {
    final strings = AppScope.of(context).strings;
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadFailed && _chats.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(strings('loadFailed')),
          const SizedBox(height: 12),
          FilledButton(onPressed: () {
            setState(() => _loading = true);
            _load();
          }, child: Text(strings('retry'))),
        ]),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: visible.isEmpty
          ? ListView(children: [
              const SizedBox(height: 90),
              Center(
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(color: palette.primary.withValues(alpha: 0.12), shape: BoxShape.circle),
                  child: Icon(Icons.chat_bubble, size: 44, color: palette.emphasis),
                ),
              ),
              const SizedBox(height: 18),
              Center(
                child: Text(
                  strings(_showArchived ? 'archived' : 'noChats'),
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                ),
              ),
              if (!_showArchived) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 40),
                  child: Text(
                    strings('emptyHint'),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15, height: 1.6, color: quiet),
                  ),
                ),
              ],
            ])
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 120),
              itemCount: visible.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final chat = visible[index];
                final title = chat.titleFor(me, strings('app'));
                return _card(
                  border: border,
                  onTap: () => _openChat(chat.id, title),
                  child: Row(
                    children: [
                      AvatarCircle(
                        profile: chat.otherProfile(me),
                        radius: 26,
                        color: palette.avatarSurface,
                        fallback: chat.isGroup
                            ? Icon(Icons.groups, color: palette.muted, size: 26)
                            : Text(title.characters.first, style: TextStyle(color: palette.text, fontSize: 18, fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    isolateBidi(title),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                                  ),
                                ),
                                if (chat.mine?.pinned ?? false) const Padding(padding: EdgeInsetsDirectional.only(start: 4), child: Icon(Icons.push_pin, size: 15)),
                                if (chat.mine?.muted ?? false) const Padding(padding: EdgeInsetsDirectional.only(start: 4), child: Icon(Icons.notifications_off_outlined, size: 15)),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isolateBidi(chat.last == null ? '' : listSnippet(chat.last!, strings)),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14, color: quiet),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(_stamp(context, chat.last?.createdAt, strings), style: TextStyle(fontSize: 12, color: quiet)),
                          const SizedBox(height: 4),
                          if (chat.unread > 0 && !(chat.mine?.muted ?? false))
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(color: palette.primary, borderRadius: BorderRadius.circular(11)),
                              child: Text(
                                lamDigits('${chat.unread}', context),
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: palette.onPrimary),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }

  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
    final palette = LamTokens.of(context);
    final brightness = Theme.of(context).brightness;
    final scheme = Theme.of(context).colorScheme;
    final me = state.api.userId ?? '';
    final visible = _chats.where((c) => (c.mine?.archived ?? false) == _showArchived).toList();
    final border = Theme.of(context).dividerColor;
    // Light-theme nav labels read weak on cream at 12px even though the muted
    // token measured 6.1:1: the glyphs are thin and the size is small. Blend the
    // body text token down instead, so both themes get the same legibility.
    final quiet = Color.alphaBlend(scheme.onSurface.withValues(alpha: 0.78), scheme.surface);

    return Column(
      children: [
        if (_bar && _update != null) UpdateBar(text: strings('updateBar'), onTap: _installUpdate),
        Expanded(
          child: Scaffold(
      appBar: AppBar(
        title: Text(_tab == 2 ? strings('settings') : (_tab == 1 ? strings('games') : strings('app'))),
        actions: [
          if (_update != null)
            IconButton(
              tooltip: strings('updateTitle'),
              onPressed: _startUpdate,
              icon: const Icon(Icons.system_update),
            ),
          if (_tab == 0)
            IconButton(
              tooltip: strings('archived'),
              onPressed: () => setState(() => _showArchived = !_showArchived),
              icon: Icon(_showArchived ? Icons.chat_bubble_outline : Icons.archive_outlined),
            ),
          IconButton(
            tooltip: strings('theme'),
            onPressed: () => state.setDarkTheme(brightness != Brightness.dark),
            icon: Icon(brightness == Brightness.dark ? Icons.light_mode : Icons.dark_mode),
          ),
          PopupMenuButton<String>(
            tooltip: '',
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'group') _newGroup();
              if (value == 'settings') {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'group',
                child: Row(children: [
                  const Icon(Icons.group_add_outlined, size: 20),
                  const SizedBox(width: 10),
                  Text(strings('newGroup')),
                ]),
              ),
              PopupMenuItem(
                value: 'settings',
                child: Row(children: [
                  const Icon(Icons.settings_outlined, size: 20),
                  const SizedBox(width: 10),
                  Text(strings('settings')),
                ]),
              ),
            ],
          ),
        ],
      ),
      // The free Netlify plan pins a "Powered by Netlify" badge to the bottom
      // right of the page. At phone width it sits on top of the tab bar, so on
      // that host the bar keeps clear of it; everywhere else the bar is
      // unchanged and the tabs keep their place.
      bottomNavigationBar: Padding(
        padding: EdgeInsets.only(bottom: _badgeSpace(context)),
        child: Container(
          decoration: BoxDecoration(color: scheme.surface, border: Border(top: BorderSide(color: border))),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: 58,
              child: Row(
                children: [
                  _tabItem(0, Icons.chat_bubble, strings('chatsTab'), palette.emphasis, quiet),
                  _tabItem(1, Icons.sports_esports, strings('games'), palette.emphasis, quiet),
                  _tabItem(2, Icons.settings, strings('settings'), palette.emphasis, quiet),
                ],
              ),
            ),
          ),
        ),
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: _tab == 2
                ? const SettingsScreen(embedded: true)
                : _tab == 1
                ? _gamesTab(palette, border, quiet)
                : _chatsTab(me, visible, palette, border, quiet),
          ),
          // The new-chat button lives in the body, not in the Scaffold's
          // floating slot: taps in that slot never reached the app on web.
          if (_tab == 0)
            PositionedDirectional(
              end: 16,
              bottom: 16,
              child: FloatingActionButton(
                heroTag: 'chat',
                shape: const CircleBorder(),
                backgroundColor: palette.primary,
                foregroundColor: Colors.white,
                tooltip: strings('newChat'),
                onPressed: _chatActions,
                child: const Icon(Icons.add, size: 30),
              ),
            ),
        ],
      ),
    ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- conversation

/// The chat list's preview line. A message the list cannot open yet shows a
/// neutral word instead of the chat's "locked, waiting for the key" line: the
/// chat opens that same message with the key it already holds, so a row
/// claiming a lock the chat does not have reads as messages that are gone.
String listSnippet(ChatMessage m, Strings strings) =>
    m.locked ? strings('lockedPreview') : messageSnippet(m, strings);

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
  /// Messages the server has not accepted, oldest first. Kept in the sealed
  /// outbox as well, so leaving the chat or reloading does not lose them.
  List<OutboxItem> _pending = [];
  SealedOutbox? _outbox;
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

  /// The app state, kept from the last build so dispose can still reach the
  /// api. By dispose time the inherited widget is gone and AppScope.of(context)
  /// returns null, which crashed the screen with a null-check on every close.
  AppState? _app;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _app = AppScope.of(context);
  }

  /// Older pages fetched by scrolling up. Kept apart from [_messages], which is
  /// the live window, so a stream update can never drop them.
  List<ChatMessage> _older = <ChatMessage>[];
  bool _loadingOlder = false;
  bool _noMoreOlder = false;
  int? _lastNewestId;
  int _lastPending = 0;
  Timer? _flush;
  bool _uploading = false;

  /// Whether this device holds the identity it needs to seal a message. Until
  /// it does, the composer sends nothing: a send would fail on the device and
  /// the text would sit in the outbox with no explanation on this screen.
  bool _e2eeReady = false;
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
    final palette = LamTokens.of(context);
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
                  labelColor: palette.emphasis,
                  indicatorColor: palette.emphasis,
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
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
      if (!_e2eeReady) {
        await _unlock();
        return;
      }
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      _snack(strings('uploadFailed'));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  static const int maxUploadBytes = 25 * 1024 * 1024;

  /// File types a chat accepts. Programs and scripts are left out.
  static const allowedExtensions = <String>[
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'mp4', 'webm', 'mov', 'mp3', 'm4a', 'ogg', 'wav', 'aac',
    'pdf', 'txt', 'csv', 'rtf', 'zip', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx',
  ];

  Future<void> _attach() async {
    final strings = AppScope.of(context).strings;
    final api = AppScope.of(context).api;
    if (!_e2eeReady) {
      await _unlock();
      return;
    }
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty || !mounted) return;
    final file = picked.first;
    if (!allowedExtensions.contains((file.extension ?? '').toLowerCase())) {
      _snack(strings('badFileType'));
      return;
    }
    final size = (await file.length()) ?? 0;
    if (size > maxUploadBytes) {
      _snack(strings('tooBig', {'size': (size / 1048576).toStringAsFixed(1)}));
      return;
    }
    setState(() => _uploading = true);
    try {
      final bytes = await file.xFile.readAsBytes();
      if (bytes.length > maxUploadBytes) {
        _snack(strings('tooBig', {'size': (bytes.length / 1048576).toStringAsFixed(1)}));
        return;
      }
      final ext = (file.extension ?? 'bin').toLowerCase();
      final mime = mimeForExtension(ext);
      final kind = mime.startsWith('image/') ? 'image' : mime.startsWith('video/') ? 'video' : mime.startsWith('audio/') ? 'voice' : 'file';
      final path = await api.uploadMedia(widget.conversationId, bytes, ext, mime);
      await api.sendMedia(conversationId: widget.conversationId, kind: kind, path: path, mime: mime, bytes: size, body: file.name);
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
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
        } catch (e, st) {
          LamLog.instance.record('ui', e, st);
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
    } catch (e, st) { LamLog.instance.record('ui', e, st); }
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      _snack(strings('uploadFailed'));
    }
  }

  String _snippet(ChatMessage m, Strings strings) => messageSnippet(m, strings);

  /// How many people are waiting to be let into this group. Admins only.
  int _requestCount = 0;

  /// Real members of this chat. Kept apart from _people, which also holds the
  /// names of people a system line mentions after they have left.
  Set<String> _memberIds = <String>{};

  Future<void> _refreshRequestCount() async {
    if (!_isGroup || !_canModerate) return;
    try {
      final rows = await AppScope.of(context).api.pendingRequests(widget.conversationId);
      if (!mounted) return;
      if (rows.length != _requestCount) setState(() => _requestCount = rows.length);
    } catch (e, st) { LamLog.instance.record('ui', e, st); }
  }

  Future<void> _openRequests() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => JoinRequestsPage(chatId: widget.conversationId)),
    );
    if (!mounted) return;
    await _refreshRequestCount();
    if (changed == true) await _load();
  }

  @override
  void initState() {
    super.initState();
    _load();
    _refreshRequestCount();
    _flush = Timer.periodic(const Duration(seconds: 3), (_) => _flushPending());
    _scroll.addListener(_onScrollNearTop);
    _boot();
    _gate();
    _presence = Timer.periodic(const Duration(seconds: 5), (_) async {
      try {
        if (!mounted) return;
        final api = AppScope.of(context).api;
        await _refreshRequestCount();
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
      } catch (e, st) { LamLog.instance.record('ui', e, st); }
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
    _app?.api.setTyping(widget.conversationId, false);
    super.dispose();
  }

  /// First page, then the live subscription. Subscribing after the first page
  /// is what makes the window possible: the stream starts at the oldest id we
  /// actually loaded instead of at the beginning of the conversation.
  /// The same gate the chat list raises. A chat can be reached without passing
  /// the list (a fast tap before the list's dialog paints, or a link straight
  /// into a chat), so the screen that owns the composer asks too.
  Future<void> _gate() async {
    final state = AppScope.of(context);
    try {
      final st = await state.api.e2ee.init();
      if (!mounted) return;
      setState(() => _e2eeReady = state.api.e2ee.ready);
      if (st == E2eeState.ready || st == E2eeState.unknown) return;
      await runE2eeGate(context, state.api, state.strings);
      if (!mounted) return;
      final ready = state.api.e2ee.ready;
      setState(() => _e2eeReady = ready);
      if (ready) {
        await state.api.e2ee.ensureKeys(widget.conversationId);
        await _load();
      }
    } catch (e, st) { LamLog.instance.record('ui', e, st); }
  }

  /// The lock on the composer: asks for the passphrase, then lets the person
  /// carry on in the same chat.
  Future<void> _unlock() async {
    final state = AppScope.of(context);
    await runE2eeGate(context, state.api, state.strings);
    if (!mounted) return;
    final ready = state.api.e2ee.ready;
    setState(() => _e2eeReady = ready);
    if (ready) {
      try {
        await state.api.e2ee.ensureKeys(widget.conversationId);
        await _load();
      } catch (e, st) { LamLog.instance.record('ui', e, st); }
    }
  }

  Future<void> _boot() async {
    await _load();
    if (!mounted) return;
    final since = _messages.isEmpty ? null : _messages.first.id;
    _sub = AppScope.of(context).api.watchMessages(widget.conversationId, sinceId: since).listen(_onRows)..onError((_) {});
  }

  void _onScrollNearTop() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.pixels > 160) return;
    _loadOlder();
  }

  /// One page of history, oldest first, prepended. The newest end is untouched.
  Future<void> _loadOlder() async {
    if (_loadingOlder || _noMoreOlder) return;
    final int? cursor = _older.isNotEmpty
        ? _older.first.id
        : (_messages.isEmpty ? null : _messages.first.id);
    if (cursor == null) return;
    _loadingOlder = true;
    try {
      final page = await AppScope.of(context).api.messages(widget.conversationId, limit: 40, before: cursor);
      if (!mounted) return;
      if (page.isEmpty) {
        _noMoreOlder = true;
      } else {
        setState(() => _older = <ChatMessage>[...page, ..._older]);
        if (page.length < 40) _noMoreOlder = true;
      }
    } catch (e, st) {
      LamLog.instance.record('ui:older', e, st);
    } finally {
      _loadingOlder = false;
    }
  }

  void _onRows(List<Map<String, dynamic>> rows) {
    final api = AppScope.of(context).api;
    final messages = rows.map(ChatMessage.fromMap).toList();
    messages.sort((a, b) => a.id.compareTo(b.id));
    if (!mounted) return;
    final known = _messages.map((m) => m.id).toSet();
    final freshSystem = messages.any((m) => m.kind == 'system' && !known.contains(m.id));
    setState(() {
      _messages = messages;
      _loading = false;
    });
    // A new system line can name somebody who is not in _people yet and can
    // change who counts as a member, so reload the chat once for it.
    if (freshSystem) _load();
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
    // Names for people the chat list did not carry: new members and the
    // subjects of system lines ("X added Y") must not come out blank.
    final missing = <String>{};
    final members = <String>{};
    if (chat?.isGroup == true) {
      try {
        for (final r in await api.memberRows(widget.conversationId)) {
          final id = r['user_id'] as String;
          members.add(id);
          if (!people.containsKey(id)) missing.add(id);
        }
      } catch (e, st) {
        LamLog.instance.record('ui', e, st);
        members.addAll(chat?.memberIds ?? const <String>[]);
      }
    }
    for (final m in messages) {
      final s = m.senderId;
      if (s != null && s.isNotEmpty && !people.containsKey(s)) missing.add(s);
      final sys = m.system;
      if (sys == null) continue;
      final a = sys['actor'] as String?;
      if (a != null && a.isNotEmpty && !people.containsKey(a)) missing.add(a);
      for (final t in (sys['targets'] as List?) ?? const []) {
        if (t is String && t.isNotEmpty && !people.containsKey(t)) missing.add(t);
      }
    }
    for (final id in missing) {
      try {
        people[id] = await api.profileById(id);
      } catch (e, st) { LamLog.instance.record('ui', e, st); }
    }
    final reads = await api.memberReads(widget.conversationId);
    if (!mounted) return;
    setState(() {
      _messages = messages;
      _hidden = hidden;
      _people = people;
      _memberIds = members;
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
    await _loadOutbox();
  }

  /// The sealed queue for the signed-in account. One queue per account, and
  /// every message in it is sealed before it touches storage.
  SealedOutbox _makeOutbox() {
    final api = AppScope.of(context).api;
    final keys = SecureKeyStore();
    final account = api.userId ?? '';
    return SealedOutbox(KeyStoreOutboxBackend(keys, account: account), keys, account: account);
  }

  List<OutboxItem> _mine(List<OutboxItem> all) =>
      all.where((i) => i.conversationId == widget.conversationId).toList();

  /// Reads back this conversation's unsent messages. A queue that could not be
  /// opened is said out loud once, in the same words as a message that was
  /// refused, rather than dropped in silence.
  Future<void> _loadOutbox() async {
    final box = _outbox ??= _makeOutbox();
    final all = await box.load();
    if (!mounted) return;
    setState(() => _pending = _mine(all));
    if (box.takeLostNotice()) _announce(AppScope.of(context).strings('msgNotSentAnnounce'));
  }

  /// Screen-reader announcement. The eye has the bubble; this is for the person
  /// who cannot see it change.
  void _announce(String text) {
    if (!mounted) return;
    unawaited(SemanticsService.sendAnnouncement(View.of(context), text, Directionality.of(context)));
  }

  /// Which of the two states a failed send belongs in. The server answering
  /// with a refusal is final; no answer at all, a busy server, a rate limit or
  /// keys that have not loaded yet are worth another try.
  OutboxState _failureState(Object e) {
    if (e is RateLimited) return stateForFailure(rateLimited: true);
    if (e is E2eeNotReady) return stateForFailure(cannotEncrypt: true);
    if (e is PostgrestException) {
      // An expired token is refreshed on its own, so it keeps trying.
      if (e.code == 'PGRST301' || e.code == 'PGRST302') return OutboxState.retrying;
      return OutboxState.notSent;
    }
    return stateForFailure(); // nothing came back: offline or a timeout
  }

  /// Puts a message that failed into the durable queue and redraws it.
  Future<void> _queueFailed(String text, int? replyTo, Object error) async {
    final box = _outbox ??= _makeOutbox();
    final state = _failureState(error);
    final queued = OutboxItem(
      id: box.newId(),
      conversationId: widget.conversationId,
      text: text,
      replyTo: replyTo,
      state: state,
      createdAt: DateTime.now(),
    );
    final all = await box.add(queued);
    if (!mounted) return;
    setState(() => _pending = _mine(all));
    if (state == OutboxState.notSent) _announce(AppScope.of(context).strings('msgNotSentAnnounce'));
  }

  /// The person asked for this one to go again.
  Future<void> _resendItem(OutboxItem item) async {
    final box = _outbox;
    if (box == null) return;
    final all = await box.retry(item.id);
    if (!mounted) return;
    setState(() => _pending = _mine(all));
    await _flushPending();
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
    if (!_e2eeReady) {
      // Nothing would leave the device: ask for the passphrase instead of
      // queueing a message that can never be sent.
      await _unlock();
      return;
    }
    _input.clear();
    final replyId = _replyTo?.id;
    if (_replyTo != null) setState(() => _replyTo = null);
    // Anything already queued goes first, so order is kept.
    if (replyId == null && _pending.isNotEmpty) {
      final box = _outbox ??= _makeOutbox();
      final queued = OutboxItem(
        id: box.newId(),
        conversationId: widget.conversationId,
        text: text,
        state: OutboxState.retrying,
        createdAt: DateTime.now(),
      );
      final all = await box.add(queued);
      if (mounted) setState(() => _pending = _mine(all));
      await _flushPending();
      return;
    }
    try {
      await api.sendText(widget.conversationId, text, replyTo: replyId);
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      api.noteIfRateLimited(e);
      if (e is RateLimited && mounted) {
        // The server named its own wait: say the number instead of "failed".
        _snack(AppScope.of(context).strings.rateLimitedText(e.seconds));
      }
      await _queueFailed(text, replyId, e);
    }
    try {
      await api.setTyping(widget.conversationId, false);
    } catch (e, st) { LamLog.instance.record('ui', e, st); }
    _sentTyping = false;
  }

  bool _flushing = false;

  Future<void> _flushPending() async {
    if (_flushing || !mounted) return;
    final box = _outbox;
    if (box == null) return;
    if (!_pending.any((i) => i.state == OutboxState.retrying)) return;
    _flushing = true;
    final api = AppScope.of(context).api;
    try {
      while (true) {
        final next = _pending.where((i) => i.state == OutboxState.retrying).toList();
        if (next.isEmpty || !mounted) break;
        final item = next.first;
        try {
          await api.sendText(widget.conversationId, item.text, replyTo: item.replyTo);
          final all = await box.remove(item.id);
          if (!mounted) return;
          setState(() => _pending = _mine(all));
        } catch (e, st) {
          LamLog.instance.record('ui', e, st);
          api.noteIfRateLimited(e);
          if (_failureState(e) == OutboxState.notSent) {
            // A refusal a retry cannot fix: stop the loop, say so out loud and
            // wait for the person to ask again.
            final all = await box.markNotSent(item.id);
            if (!mounted) return;
            setState(() => _pending = _mine(all));
            _announce(AppScope.of(context).strings('msgNotSentAnnounce'));
          }
          // Still offline or still cooling down: the next tick tries again.
          break;
        }
      }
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
      case 'addMember':
        await _addMember();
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

  /// Group info, a full page from the top: who is in the chat, who is an
  /// admin, and the actions this user is allowed to take. The rules live in the
  /// database too, so a hidden button is not the only thing stopping a member
  /// from moderating.
  Future<void> _openMembers() async {
    final state = AppScope.of(context);
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => GroupInfoPage(
        chatId: widget.conversationId,
        title: widget.title,
        createdBy: _createdBy,
        myRole: _roles[state.api.userId],
        known: _people.values.toList(),
      ),
    ));
    if (changed == true && mounted) {
      try {
        final rows = await state.api.memberRows(widget.conversationId);
        setState(() => _roles = {for (final r in rows) r['user_id'] as String: r['role'] as String});
      } catch (e, st) {
        LamLog.instance.record('ui', e, st);
        if (mounted) _snack(AppScope.of(context).strings('somethingWrong'));
      }
      // The member count in the header comes from _people, so reload it too.
      await _load();
    }
  }

  Future<void> _addMember() async {
    final state = AppScope.of(context);
    final strings = state.strings;
    final picked = await Navigator.of(context).push<List<Profile>>(MaterialPageRoute(
      builder: (_) => MemberPickerPage(
        title: strings('addMembers'),
        known: _people.values.toList(),
        existing: {for (final id in _roles.keys) id: _people[id]?.name ?? ''},
      ),
    ));
    if (picked == null || picked.isEmpty || !mounted) return;
    var failed = 0;
    for (final p in picked) {
      try {
        await state.api.addMember(widget.conversationId, p.id);
        _roles = {..._roles, p.id: 'member'};
      } catch (e, st) {
        LamLog.instance.record('ui', e, st);
        failed++;
      }
    }
    if (!mounted) return;
    if (failed > 0) {
      _snack(strings('somethingWrong'));
    } else {
      setState(() {});
      _snack(strings('done'));
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _time(DateTime at) => lamDigits(TimeOfDay.fromDateTime(at).format(context), context);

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
    final palette = LamTokens.of(context);
    final brightness = Theme.of(context).brightness;
    final int? newestId = _messages.isEmpty ? null : _messages.last.id;
    if (newestId != _lastNewestId || _pending.length != _lastPending) {
      _lastNewestId = newestId;
      _lastPending = _pending.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
    final all = _older.isEmpty ? _messages : <ChatMessage>[..._older, ..._messages];
    final shown = all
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
              Text(strings.membersLabel(_memberIds.length), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w400))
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
                PopupMenuItem(value: 'addMember', child: Text(strings('addMemberToGroup'))),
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
          if (_isGroup && _canModerate && _requestCount > 0)
            Material(
              color: palette.accent.withValues(alpha: 0.16),
              child: InkWell(
                onTap: _openRequests,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                  child: Row(
                    children: [
                      Icon(Icons.person_add_alt_1, size: 18, color: palette.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          strings('requestsCount', {'n': lamDigits('$_requestCount', context)}),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      Text(
                        strings('review'),
                        style: TextStyle(color: palette.accent, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                ),
              ),
            ),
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
                            final item = _pending[index - shown.length];
                            final notSent = item.state == OutboxState.notSent;
                            return Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Semantics(
                                // Announced when it changes, and readable as a whole.
                                liveRegion: notSent,
                                label: notSent ? '${item.text}. ${strings('msgNotSent')}' : null,
                                child: Container(
                                  margin: const EdgeInsets.symmetric(vertical: 3),
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(
                                    // A bubble on its way and one the server refused must not
                                    // look the same: the dimmer fill plus the words below.
                                    color: palette.accent.withValues(alpha: notSent ? 0.28 : 0.55),
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(child: Text(item.text, style: const TextStyle(color: Colors.white))),
                                          const SizedBox(width: 8),
                                          Icon(notSent ? Icons.error_outline_rounded : Icons.schedule, size: 14, color: Colors.white),
                                        ],
                                      ),
                                      if (notSent)
                                        Padding(
                                          padding: const EdgeInsets.only(top: 4),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(strings('msgNotSent'), style: const TextStyle(color: Colors.white, fontSize: 12)),
                                              const SizedBox(width: 10),
                                              // A real button, so it can be found and activated
                                              // without seeing it.
                                              Semantics(
                                                button: true,
                                                child: InkWell(
                                                  onTap: () => _resendItem(item),
                                                  borderRadius: BorderRadius.circular(20),
                                                  child: Container(
                                                    padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 10),
                                                    decoration: BoxDecoration(
                                                      // A control, not a label: the refused words stay
                                                      // plain so the eye can see which one it can press.
                                                      color: Colors.white.withValues(alpha: 0.22),
                                                      borderRadius: BorderRadius.circular(20),
                                                    ),
                                                    child: Row(
                                                      mainAxisSize: MainAxisSize.min,
                                                      children: [
                                                        const Icon(Icons.refresh_rounded, size: 13, color: Colors.white),
                                                        const SizedBox(width: 4),
                                                        Text(
                                                          strings('msgResend'),
                                                          style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }
                          final m = shown[index];
                          if (m.kind == 'system') {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 28),
                              child: Center(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.07),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    _systemText(m, strings),
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.75),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }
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
                                                child: Text('${e.key} ${lamDigits('${e.value.length}', context)}', style: const TextStyle(fontSize: 13)),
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
                border: BorderDirectional(start: BorderSide(color: palette.primary, width: 4)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _replyTo!.senderId == _me ? strings('you') : (_people[_replyTo!.senderId ?? '']?.name ?? ''),
                          style: TextStyle(fontWeight: FontWeight.w700, color: palette.emphasis, fontSize: 12),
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
                  if (_e2eeReady)
                    IconButton.filled(onPressed: _send, icon: const Icon(Icons.send), tooltip: strings('send'))
                  else
                    IconButton.filled(
                      onPressed: _unlock,
                      icon: const Icon(Icons.lock_outline),
                      tooltip: strings('e2eLockedSend'),
                    ),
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
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(strings('games'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                ),
                Flexible(
                  child: SizedBox(
                    height: MediaQuery.of(context).size.height * 0.6 < gameKinds.length * 56.0
                        ? MediaQuery.of(context).size.height * 0.6
                        : gameKinds.length * 56.0,
                    child: ListView(
                      children: [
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
              ],
            ),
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) _snack(strings('uploadFailed'));
    }
  }

  String _nameOf(String? id) {
    if (id == null) return '';
    final p = _people[id];
    final n = (p?.name ?? '').trim();
    if (n.isNotEmpty) return n;
    final u = (p?.username ?? '').trim();
    return u.isNotEmpty ? u : '';
  }

  String _systemText(ChatMessage m, Strings strings) {
    final sys = m.system ?? const <String, dynamic>{};
    final event = (sys['event'] as String?) ?? '';
    final actor = _nameOf(sys['actor'] as String?);
    final targets = ((sys['targets'] as List?) ?? const [])
        .map((e) => _nameOf(e as String?))
        .where((n) => n.isNotEmpty)
        .join(strings('and'));
    switch (event) {
      case 'group_created':
        return strings('sysGroupCreated', {'actor': actor});
      case 'member_added':
        return strings('sysMemberAdded', {'actor': actor, 'targets': targets});
      case 'member_left':
        return strings('sysMemberLeft', {'actor': actor});
      case 'member_removed':
        return strings('sysMemberRemoved', {'actor': actor, 'targets': targets});
      case 'admin_promoted':
        return strings('sysAdminPromoted', {'actor': actor, 'targets': targets});
      case 'admin_dismissed':
        return strings('sysAdminDismissed', {'actor': actor, 'targets': targets});
      case 'group_renamed':
        return strings('sysGroupRenamed', {'actor': actor, 'to': (sys['to'] as String?) ?? ''});
      case 'group_icon_changed':
        return strings('sysGroupIcon', {'actor': actor});
      case 'timer_changed':
        return strings('sysTimerChanged', {'actor': actor});
      default:
        return '';
    }
  }

  Widget _bubble(ChatMessage m, bool mine, LamTokens palette, Brightness brightness, Strings strings) {
    final bg = mine ? palette.outgoingBubble : palette.surface;
    final fg = mine ? Colors.white : Theme.of(context).colorScheme.onSurface;
    final sender = _people[m.senderId ?? ''];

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
      final darkCard = brightness == Brightness.dark;
      return Container(
        constraints: const BoxConstraints(maxWidth: 300),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: darkCard ? palette.surface : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: darkCard ? Colors.white.withValues(alpha: 0.10) : Theme.of(context).dividerColor),
          boxShadow: darkCard ? null : [BoxShadow(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08), blurRadius: 12, offset: const Offset(0, 3))],
        ),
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
            Text(sender.name, style: TextStyle(fontSize: 12, color: palette.emphasis, fontWeight: FontWeight.w700)),
          if (m.replyToId != null && !m.deletedForAll)
            Builder(builder: (context) {
              final quoted = _messages.where((x) => x.id == m.replyToId).firstOrNull;
              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsetsDirectional.fromSTEB(8, 4, 8, 4),
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: BorderDirectional(start: BorderSide(color: mine ? Colors.white : palette.primary, width: 3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      quoted == null ? '' : (quoted.senderId == _me ? strings('you') : (_people[quoted.senderId ?? '']?.name ?? '')),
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
                    color: read ? Theme.of(context).colorScheme.primary : fg.withValues(alpha: 0.7),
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
  const SettingsScreen({super.key, this.embedded = false});

  /// Draws only the settings rows, so the settings tab can host them. The
  /// page wrapper stays for the times it is pushed as its own screen.
  final bool embedded;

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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      messenger.showSnackBar(SnackBar(content: Text(state.strings('uploadFailed'))));
    }
  }

  /// The error log, on request only. Copy puts it on the clipboard so it can
  /// be pasted into a message; nothing is uploaded by the app.
  Future<void> _showErrorLog(BuildContext context) async {
    final strings = AppScope.of(context).strings;
    final text = LamLog.instance.asText();
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(strings('errorLog')),
        content: SizedBox(
          width: 520,
          child: text.isEmpty
              ? Text(strings('logEmpty'))
              : SingleChildScrollView(
                  child: SelectableText(text, style: const TextStyle(fontSize: 12, height: 1.4)),
                ),
        ),
        actions: [
          if (text.isNotEmpty)
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (!dialog.mounted) return;
                ScaffoldMessenger.of(dialog).showSnackBar(SnackBar(content: Text(strings('logCopied'))));
              },
              child: Text(strings('copyLog')),
            ),
          if (text.isNotEmpty)
            TextButton(
              onPressed: () async {
                await LamLog.instance.clear();
                if (dialog.mounted) Navigator.pop(dialog);
              },
              child: Text(strings('clearLog')),
            ),
          FilledButton(onPressed: () => Navigator.pop(dialog), child: Text(strings('close'))),
        ],
      ),
    );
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

  Future<void> _passDialog(BuildContext context, {required String title, required List<String> labels, required Future<String?> Function(List<String> v) onSave, required String doneKey, bool secure = false}) async {
    final state = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ctrls = [for (final _ in labels) TextEditingController()];
    String? error;
    bool busy = false;
    // Secret phrase on screen: block Android screenshots while the dialog is open.
    if (secure) await setSecureScreen(true);
    if (!context.mounted) return;
    bool? done;
    try {
      done = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, setS) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < labels.length; i++)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(controller: ctrls[i], obscureText: true, autofocus: i == 0, decoration: InputDecoration(labelText: labels[i])),
                ),
              if (error != null)
                Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: TextStyle(color: Theme.of(dialog).colorScheme.error))),
            ]),
          ),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(dialog, false), child: Text(state.strings('cancel'))),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setS(() {
                        busy = true;
                        error = null;
                      });
                      String? err;
                      try {
                        err = await onSave([for (final c in ctrls) c.text]);
                      } catch (e, st) {
                        LamLog.instance.record('ui', e, st);
                        err = state.strings('tryLater');
                      }
                      if (err == null) {
                        if (dialog.mounted) Navigator.pop(dialog, true);
                      } else {
                        setS(() {
                          busy = false;
                          error = err;
                        });
                      }
                    },
              child: Text(state.strings('save')),
            ),
          ],
        ),
      ),
    );
    } finally {
      if (secure) await setSecureScreen(false);
    }
    if (done == true) messenger.showSnackBar(SnackBar(content: Text(state.strings(doneKey))));
  }

  Future<void> _changePassword(BuildContext context) {
    final state = AppScope.of(context);
    final s = state.strings;
    return _passDialog(
      context,
      title: s('changePassword'),
      secure: true,
      labels: [s('currentPassword'), s('newPassword'), s('newPasswordAgain')],
      doneKey: 'passwordChanged',
      onSave: (v) async {
        if (v[1].length < 8) return s('shortPassword');
        if (v[1] != v[2]) return s('passMismatch');
        final ok = await state.api.changePassword(v[0], v[1]);
        return ok ? null : s('wrongCurrentPassword');
      },
    );
  }

  Future<void> _changePhrase(BuildContext context) {
    final state = AppScope.of(context);
    final s = state.strings;
    return _passDialog(
      context,
      title: s('changePhrase'),
      secure: true,
      labels: [s('currentPhrase'), s('newPhrase'), s('e2ePassAgain')],
      doneKey: 'phraseChanged',
      onSave: (v) async {
        if (!passphraseOk(v[1])) return s('phraseShort');
        if (v[1] != v[2]) return s('e2eMismatch');
        try {
          await state.api.e2ee.changePassphrase(v[0], v[1]);
        } on SecretBoxAuthenticationError {
          return s('wrongPhrase');
        }
        return null;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;

    final body = ListView(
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
                    color: LamTokens.of(context).primary,
                    fallback: Text((state.me?.name ?? '?').characters.first, style: const TextStyle(color: Colors.white, fontSize: 20)),
                  ),
                  PositionedDirectional(
                    end: -4,
                    bottom: -4,
                    child: CircleAvatar(radius: 11, backgroundColor: LamTokens.of(context).accent, child: const Icon(Icons.camera_alt, size: 13, color: Colors.black87)),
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
            leading: const Icon(Icons.lock_outline),
            title: Text(strings('changePassword')),
            onTap: () => _changePassword(context),
          ),
          if (state.api.e2ee.ready)
            ListTile(
              leading: const Icon(Icons.vpn_key_outlined),
              title: Text(strings('changePhrase')),
              onTap: () => _changePhrase(context),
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
            trailing: SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, icon: Icon(Icons.dark_mode)),
                ButtonSegment(value: false, icon: Icon(Icons.light_mode)),
              ],
              selected: {state.dark},
              onSelectionChanged: (value) => state.setDarkTheme(value.first),
            ),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: Text(strings('errorLog')),
            subtitle: Text(strings.errorLogCount(LamLog.instance.length)),
            onTap: () => _showErrorLog(context),
          ),
          ListTile(
            title: Text(strings('about')),
            subtitle: Text(strings('aboutBody')),
          ),
          ListTile(
            leading: const Icon(Icons.help_outline),
            title: Text(strings('helpSettings')),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HelpScreen())),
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
            leading: const LogoutIcon(),
            title: Text(strings('signOut')),
            subtitle: kIsWeb ? null : Text(strings('copyNote')),
            onTap: () {
              state.signOut();
              Navigator.of(context).popUntil((route) => route.isFirst);
            },
          ),
        ],
      );
    if (embedded) return body;
    return Scaffold(appBar: AppBar(title: Text(strings('settings'))), body: body);
  }
}


/// Keeps a name or a preview from dragging the row's direction around: the
/// text picks its own direction inside the isolate and the row keeps its own.
String isolateBidi(String text) => text.isEmpty ? text : '\u2068$text\u2069';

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

  /// A card that cannot load says so and offers a retry instead of spinning
  /// forever, and a stream that goes quiet is backed by a periodic re-read.
  bool _dead = false;
  /// Cells painted by the stroke in progress, shown before the server answers.
  final Map<int, int> _stroke = <int, int>{};
  Timer? _deadline;
  Timer? _refreshTick;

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
      _loadSecret();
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
    // Word chain runs on a 60 second turn clock. The server owns the deadline;
    // this ticker only redraws the countdown and nudges the server when it runs
    // out, and the server decides who lost.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final g = _game;
      if (g == null || g['kind'] != 'wc') return;
      final st = g['state'];
      if (st is! Map || st['over'] == true) return;
      final start = (st['turnStart'] as num?)?.toInt();
      setState(() => _nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000);
      if (start != null && !_timeoutSent && _nowSec - start >= 60) {
        _timeoutSent = true;
        _move({'a': 'timeout'});
      }
    });
    _sub = api.watchGame(widget.gameId).listen((row) {
      if (!mounted) return;
      setState(() {
        _game = row;
        if (row != null) _dead = false;
      });
      if (!announced && row != null) {
        announced = true;
        widget.onReady?.call();
      }
    });
    // Nothing arrived: stop pretending to load and say so.
    _deadline = Timer(const Duration(seconds: 8), () {
      if (!mounted || _game != null) return;
      setState(() => _dead = true);
    });
    // The realtime connection can drop one card while chat keeps flowing, and
    // only a reload brought it back. This re-read is the fallback.
    _refreshTick = Timer.periodic(const Duration(seconds: 15), (_) => _refresh());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _deadline?.cancel();
    _refreshTick?.cancel();
    _input.dispose();
    _sub?.cancel();
    super.dispose();
  }

  /// The secret of a guessing game belongs to one player only. Read it again
  /// whenever it may have just appeared, which for the word game is the moment
  /// the picker types the word.
  Future<void> _loadSecret() async {
    final api = AppScope.of(context).api;
    try {
      final sec = await api.gameSecret(widget.gameId);
      if (mounted && sec != null && sec.isNotEmpty) setState(() => _secret = sec);
    } catch (_) {
      // A card without a readable secret still plays; it just cannot show the
      // owner their own word.
    }
  }

  /// Read the row once, outside the realtime stream, and take it if it is
  /// newer than what the card is showing.
  Future<void> _refresh() async {
    if (!mounted) return;
    final api = AppScope.of(context).api;
    try {
      final row = await api.gameById(widget.gameId);
      if (!mounted) return;
      if (row == null) {
        if (_game == null && !_dead) setState(() => _dead = true);
        return;
      }
      if (_secret.isEmpty) _loadSecret();
      final was = _game == null ? null : '${_game!['state']}';
      if (was != '${row['state']}') {
        setState(() {
          _game = row;
          _dead = false;
        });
      } else if (_dead) {
        setState(() => _dead = false);
      }
    } catch (_) {
      if (mounted && _game == null) setState(() => _dead = true);
    }
  }

  /// The rule of the game, said once at the top of the card so a player knows
  /// what winning means before committing to a move.
  static const _winKeys = <String, String>{
    'rps': 'winRps',
    'memory': 'winMemory',
    'xo': 'winXo',
    'word': 'winWord',
    'wyr': 'winWyr',
    'trivia': 'winTrivia',
    'draw': 'winDraw',
    'forbidden': 'winForbidden',
    'c4': 'winC4',
    'db': 'winDb',
    'rpsls': 'winRpsls',
    'hol': 'winHol',
    'wc': 'winWc',
    'eg': 'winEg',
    'sr': 'winSr',
    'tq': 'winTq',
  };

  Widget _deadCard(Color ink, Color accent, Strings strings) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(strings('cardDead'),
                  style: TextStyle(fontWeight: FontWeight.w700, color: ink)),
            ),
          ],
        ),
        TextButton(
          onPressed: _refresh,
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(0, 28),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Text(strings('retryCard'), style: const TextStyle(fontSize: 12)),
        ),
      ],
    );
  }

  final TextEditingController _input = TextEditingController();
  Timer? _tick;
  int _nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  bool _timeoutSent = false;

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
      case 'c4':
        return strings('connectFour');
      case 'db':
        return strings('dotsBoxes');
      case 'rpsls':
        return strings('rpsls');
      case 'hol':
        return strings('hol');
      case 'wc':
        return strings('wordChain');
      case 'eg':
        return strings('emojiGuess');
      case 'sr':
        return strings('storyRelay');
      case 'tq':
        return strings('twentyQuestions');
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
          setState(() => _game = g);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(AppScope.of(context).strings('moveFailed'))),
          );
        }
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _forbiddenView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final target = (_secret['target'] as String?) ?? (state['reveal'] as String?) ?? '';
    final forbiddenWord = (_secret['forbidden'] as String?) ?? '';
    final options = List<String>.from((state['options'] as List?) ?? const []);
    final clues = List<String>.from((state['clues'] as List?) ?? const []);
    final picked = List<String>.from((state['picked'] as List?) ?? const []);
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final hitForbidden = state['hitForbidden'] == true;
    final iPick = players.isNotEmpty && players[0] == _viewer;
    final ready = picked.length >= 3;

    final Widget status;
    if (over) {
      status = Text(
        winner == _viewer ? strings('youWon') : strings('youLostSelf'),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = _status(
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
        // The describer needs both words: the one to describe and the one his
        // clues must stay away from. The guesser needs to know a trap exists.
        if (iPick && target.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(strings('yourWord', {'word': target}),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: ink.withValues(alpha: 0.85))),
        ],
        if (iPick && forbiddenWord.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(strings('forbiddenIs', {'word': forbiddenWord}),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: accent)),
        ],
        if (!iPick && !over) ...[
          const SizedBox(height: 6),
          Text(strings('forbiddenTrap'), style: TextStyle(fontSize: 11, color: ink.withValues(alpha: 0.75))),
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
            hitForbidden
                ? '${strings('forbiddenHit')} · ${strings('answerWas', {'answer': target})}'
                : strings('answerWas', {'answer': target}),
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

  /// Send a whole stroke at once. The finger can cross forty cells in one
  /// gesture, and one call per cell would lag behind the hand.
  Future<void> _paintCells(List<int> cells, int colour) async {
    final g = _game;
    if (g == null || _busy || cells.isEmpty) return;
    final api = AppScope.of(context).api;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'paint', 'cells': cells, 'colour': colour});
      if (mounted) {
        setState(() {
          _game = {...g, 'state': next};
          _stroke.clear();
        });
      }
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        setState(() {
          _game = g;
          _stroke.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppScope.of(context).strings('moveFailed'))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Turn a finger position on the board into a cell and remember it.
  void _strokeAt(Offset local, double side) {
    if (side <= 0) return;
    final cell = side / drawGrid;
    final col = (local.dx / cell).floor().clamp(0, drawGrid - 1);
    final row = (local.dy / cell).floor().clamp(0, drawGrid - 1);
    final i = row * drawGrid + col;
    if (_stroke[i] == _colour) return;
    setState(() => _stroke[i] = _colour);
  }

  void _flushStroke() {
    if (_stroke.isEmpty) return;
    _paintCells(_stroke.keys.toList(), _colour);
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _drawView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final word = (_secret['target'] as String?) ?? (state['reveal'] as String?) ?? '';
    final options = List<String>.from((state['options'] as List?) ?? const []);
    final cells = List<int>.from((state['cells'] as List?) ?? const []);
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final iDraw = players.isNotEmpty && players[0] == _viewer;
    final painted = cells.any((c) => c != 0);

    // Draw has no turns: the painter paints while the guesser watches, so the
    // line says what each of them can do instead of whose turn it is.
    final Widget status;
    if (over) {
      status = Text(
        winner == _viewer ? strings('youWon') : strings('youLostSelf'),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else if (iDraw) {
      status = Text(strings('drawRole'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    } else if (painted) {
      status = _status(strings('yourTurn'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    } else {
      status = Text(strings('drawWaitDraw'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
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
            over ? strings('answerWas', {'answer': word}) : strings('yourWord', {'word': word}),
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.85)),
          ),
        ],
        const SizedBox(height: 8),
        LayoutBuilder(builder: (ctx, cons) {
          // The board keeps itself square and inside the card, so the palette
          // and the guess buttons never get pushed under the composer.
          final room = MediaQuery.sizeOf(context).height * 0.62 - 190;
          final side = cons.maxWidth < room ? cons.maxWidth : (room < 160 ? 160.0 : room);
          return SizedBox(
            width: side,
            height: side,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (over || !iDraw) ? null : (d) {
                _strokeAt(d.localPosition, side);
                _flushStroke();
              },
              onPanStart: (over || !iDraw) ? null : (d) => _strokeAt(d.localPosition, side),
              onPanUpdate: (over || !iDraw) ? null : (d) => _strokeAt(d.localPosition, side),
              onPanEnd: (over || !iDraw) ? null : (_) => _flushStroke(),
              onPanCancel: (over || !iDraw) ? null : () => setState(() => _stroke.clear()),
              child: Column(
                children: [
                  for (var r = 0; r < drawGrid; r++)
                    Expanded(
                      child: Row(
                        children: [
                          for (var c = 0; c < drawGrid; c++)
                            Expanded(child: _drawCell(r * drawGrid + c, cells, ink)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
        }),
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

  Widget _drawCell(int i, List<int> cells, Color ink) {
    final value = _stroke[i] ?? (i < cells.length ? cells[i] : 0);
    return Container(
      margin: const EdgeInsets.all(0.5),
      decoration: BoxDecoration(
        color: value == 0 ? ink.withValues(alpha: widget.mine ? 0.1 : 0.06) : _drawColours[(value - 1) % _drawColours.length],
        borderRadius: BorderRadius.circular(2),
      ),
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _triviaView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final turn = state['turn'] as int? ?? 0;
    final index = (state['index'] as int? ?? 0).clamp(0, triviaBank.length - 1);
    final last = state['last'] as Map?;
    // The feedback line describes the question that was just answered, and that
    // question's text and options come back with the answer. Reading them off
    // the bank by index was what showed the next question's answer instead.
    final q = over && last != null && (last['question'] as String?) != null
        ? TriviaQ(last['question'] as String, const <String>[], 0)
        : triviaBank[index];
    final myTurn = !over && players.isNotEmpty && players[turn % players.length] == _viewer;

    final Widget status;
    if (over) {
      status = Text(
        winner == null ? strings('tie') : (winner == _viewer ? strings('youWon') : strings('youLostSelf')),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = _status(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.quiz_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('trivia'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
            Text(lamDigits('${(over ? triviaBank.length : index + 1)}/${triviaBank.length}', context), textDirection: TextDirection.ltr, style: TextStyle(fontSize: 11, color: ink.withValues(alpha: 0.7))),
          ],
        ),
        const SizedBox(height: 8),
        _scoreRow(state, ink, accent: accent),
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
                : '${strings('wrongAnswer')} - ${strings('answerWas', {'answer': (last['answerText'] as String?) ?? ''})}',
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _wyrView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final over = state['over'] == true;
    final index = (state['index'] as int? ?? 0).clamp(0, wyrQuestions.length - 1);
    final q = wyrQuestions[over ? wyrQuestions.length - 1 : index];
    final votes = Map<String, dynamic>.from((state['votes'] as Map?) ?? const {});
    final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
    final myVote = votes[_viewer] as String?;
    final last = state['last'] as Map?;
    // Both scores move together here: the server adds one to each player on
    // every question they answered the same way, so this is how many they
    // agreed on out of the questions asked.
    final agreed = (scores[_viewer] as num?)?.toInt() ?? 0;
    final asked = over ? wyrQuestions.length : index;

    final Widget status;
    if (over) {
      status = Text(
        strings('wyrAgree', {'n': lamDigits('$agreed', context), 'm': lamDigits('$asked', context)}),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: accent),
      );
    } else {
      status = _status(myVote == null ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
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
            Text(strings('questionN', {'n': lamDigits('${(over ? wyrQuestions.length : index + 1)}/${wyrQuestions.length}', context)}), style: TextStyle(fontSize: 11, color: ink.withValues(alpha: 0.7))),
          ],
        ),
        const SizedBox(height: 8),
        _scoreRow(state, ink, accent: accent),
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _wordView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final picker = players.isNotEmpty ? players[0] : '';
    final guesser = players.length > 1 ? players[1] : '';
    final myWord = (_secret['word'] as String?) ?? '';
    final reveal = (state['reveal'] as String?) ?? '';
    final pattern = (state['pattern'] as String?) ?? '';
    final awaiting = state['awaitingWord'] == true;
    final len = (state['wordLength'] as int?) ?? pattern.length;
    final wrong = List<String>.from((state['wrong'] as List?) ?? const []);
    final maxWrong = state['maxWrong'] as int? ?? 6;
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final iPick = picker == _viewer;
    final iGuess = guesser == _viewer;
    // The word itself never reaches the guesser, so the boxes come from the
    // server's pattern: a dot for a letter nobody has found, the letter once it
    // is found, and the whole word when the game ends.
    final boxes = (over && reveal.isNotEmpty) ? reveal.split('') : pattern.split('');

    final Widget status;
    if (over) {
      status = Text(
        winner == _viewer ? strings('youWon') : strings('youLostSelf'),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else if (awaiting) {
      status = _status(iPick ? strings('wordPickPrompt') : strings('wordWaitPick'),
          style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    } else if (iGuess) {
      status = _status(strings('yourTurn'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    } else {
      status = _status(strings('wordWaitGuess'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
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
        if (iPick && myWord.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(strings('yourWord', {'word': myWord}),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: ink.withValues(alpha: 0.85))),
        ],
        if (boxes.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final ch in boxes)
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
                    ch == '·' ? '؟' : ch,
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: ink),
                  ),
                ),
            ],
          ),
        ],
        if (len > 0 || wrong.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '${strings('wrongLetters')}: ${wrong.isEmpty ? '-' : wrong.join(' ')}'
            '   ${lamDigits('${wrong.length}', context)}/${lamDigits('$maxWrong', context)}',
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)),
          ),
        ],
        if (!over && awaiting && iPick) ...[
          const SizedBox(height: 10),
          _inputRow(strings('wordPickPrompt'), 'setword', strings, ink, accent),
        ],
        if (!over && !awaiting && iGuess) ...[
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
                    onPressed: (_busy || pattern.contains(l) || wrong.contains(l)) ? null : () => _guess(l),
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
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
                : strings('youLostSelf'),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = _status(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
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
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _memoryView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final deck = List<int>.from(state['deck'] as List);
    final open = List<int>.from((state['open'] as List?) ?? const []);
    final matched = List<int>.from((state['matched'] as List?) ?? const []);
    final turn = state['turn'] as int? ?? 0;
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final myTurn = players.isNotEmpty && players[turn % players.length] == _viewer;

    final Widget status;
    if (over) {
      status = Text(
        winner == null ? strings('tie') : (winner == _viewer ? strings('youWon') : strings('youLostSelf')),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = _status(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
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
        _scoreRow(state, ink, accent: accent),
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
    final palette = LamTokens.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    // The game card is a light surface for either sender, so the burgundy
    // palette carries the text and accents instead of the bubble's white.
    final ink = dark ? Colors.white : palette.primary;
    final accent = dark ? Colors.white : palette.primary;
    final g = _game;
    if (g == null) {
      if (_dead) return _deadCard(ink, accent, strings);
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
          // A watcher is told who won, not told that they won: the name here is
          // the winner once the game is settled, never a fixed player.
          IgnorePointer(
            child: _gameView(
              context,
              state,
              ink,
              accent,
              SpectatorStrings(
                strings.isArabic,
                widget.names[(state['winner'] as String?) ?? playerIds.first] ?? '',
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(strings('watching', {'who': who}), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.7))),
        ],
      );
    }
    // A card taller than the space it has pushed its own controls under the
    // composer, so the body is capped and scrolls inside the card. Draw is the
    // exception: it is a drag surface, so it sizes its board to fit instead.
    final winKey = _winKeys[g['kind']];
    final maxH = MediaQuery.sizeOf(context).height * 0.62;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!settled && winKey != null) ...[
          Text(strings(winKey),
              style: TextStyle(fontSize: 11, color: ink.withValues(alpha: 0.65))),
          const SizedBox(height: 6),
        ],
        IgnorePointer(ignoring: settled && g['kind'] != 'sr', child: _gameView(context, state, ink, accent, strings)),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: g['kind'] == 'draw' ? body : SingleChildScrollView(child: body),
        ),
        if (!settled) ...[
          const SizedBox(height: 2),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: _busy ? null : _endGame,
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 24),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              child: Text(strings('endGame'), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w400)),
            ),
          ),
        ],
      ],
    );
  }

  Future<bool> _move(Map<String, dynamic> action) async {
    final g = _game;
    if (g == null || _busy) return false;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, action);
      if (mounted) setState(() => _game = {...g, 'state': next});
      return true;
    } catch (e) {
      if (mounted) {
        final notWord = e.toString().contains('not a word');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings(notWord ? 'wordNotWord' : 'moveFailed'))));
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendText(String action) async {
    final text = _input.text.trim();
    final strings = AppScope.of(context).strings;
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(strings(action == 'word' ? 'wordHint' : 'guessHint'))));
      return;
    }
    if (action == 'setword') {
      if (text.length < 3 || text.length > 14) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('wordLenBad'))));
        return;
      }
      if (!RegExp(r'^[\u0621-\u064A\s]+$').hasMatch(text)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('wordNotArabic'))));
        return;
      }
    }
    if (action == 'word') {
      final st = _game?['state'];
      final need = (st is Map ? st['need'] : null)?.toString() ?? '';
      final used = (st is Map && st['used'] is List)
          ? (st['used'] as List).map((e) => e.toString()).toList()
          : const <String>[];
      final w = wcNormalize(text);
      if (w.length < 2) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('wordTooShort'))));
        return;
      }
      if (!RegExp(r'^[\u0621-\u064A\s]+$').hasMatch(text)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('wordArabicOnly'))));
        return;
      }
      if (used.contains(w)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('wordUsed'))));
        return;
      }
      if (need.isNotEmpty && !w.startsWith(need)) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(strings('wordStartsWith', {'letter': need}))));
        return;
      }
    }
    final okMove = await _move({'a': action, 'choice': text});
    if (okMove) {
      _input.clear();
      if (action == 'setword') _loadSecret();
    }
  }

  /// A turn status line. "Your turn" becomes the orange label; every other
  /// state keeps the plain text it had.
  Widget _orangeLabel(String s) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: const Color(0xFFFB923C), borderRadius: BorderRadius.circular(999)),
      child: Text(s, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: Colors.white)),
    );
  }

  Widget _status(String s, {TextStyle? style}) {
    final strings = AppScope.of(context).strings;
    if (s == strings('yourTurn')) return _orangeLabel(s);
    return Text(s, style: style);
  }

  /// The pale block behind a number or a clue: the palette support tone in
  /// light mode, a faint accent wash in dark mode.
  Color _supportFill(BuildContext context, Color accent) {
    if (Theme.of(context).brightness == Brightness.dark) return accent.withValues(alpha: 0.10);
    return LamTokens.of(context).avatarSurface;
  }

  Color _cardLine(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? Colors.white.withValues(alpha: 0.18) : const Color(0xFFF3DCE4);

  Widget _gameHeader(String label, Color ink, Color accent) {
    return Row(
      children: [
        Icon(Icons.sports_esports_rounded, size: 18, color: accent),
        const SizedBox(width: 6),
        Expanded(child: Text(label, style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
      ],
    );
  }

  /// The score line, built once for every game that keeps a score.
  ///
  /// Each number is its own Text pinned to LTR. A pair written as one string
  /// ("3 : 1") gets reordered by bidi into "1 : 3" for one of the two players,
  /// which is how the same game showed opposite scores on the two phones.
  Widget _scoreRow(Map<String, dynamic> state, Color ink, {Color? accent}) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
    final nameStyle = TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75));
    final numStyle = TextStyle(fontWeight: FontWeight.w800, color: accent ?? ink);
    Widget num(Object? v) => Text(
          lamDigits('${v ?? 0}', context),
          textDirection: TextDirection.ltr,
          style: numStyle,
        );
    return Row(
      children: [
        Flexible(child: Text(widget.names[_viewer] ?? '', overflow: TextOverflow.ellipsis, style: nameStyle)),
        const SizedBox(width: 6),
        num(scores[_viewer]),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('·', style: nameStyle)),
        num(scores[other]),
        const SizedBox(width: 6),
        Flexible(
          child: Text(widget.names[other] ?? '',
              textAlign: TextAlign.end, overflow: TextOverflow.ellipsis, style: nameStyle),
        ),
      ],
    );
  }

  Widget _endLine(Map<String, dynamic> state, Color ink, Color accent, Strings strings, String waiting) {
    final winner = state['winner'] as String?;
    if (state['over'] == true && winner != null) {
      return Text(winner == _viewer ? strings('youWon') : strings('youLostSelf'),
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent));
    }
    return _status(state['over'] == true ? strings('tie') : waiting, style: TextStyle(fontWeight: FontWeight.w700, color: ink));
  }

  Widget _inputRow(String hint, String action, Strings strings, Color ink, Color accent, {bool enabled = true}) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _input,
            enabled: enabled && !_busy,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _sendText(action),
            decoration: InputDecoration(
              hintText: hint,
              isDense: true,
              filled: true,
              fillColor: Theme.of(context).brightness == Brightness.dark ? null : Colors.white,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide(color: _cardLine(context))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide(color: _cardLine(context))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide(color: accent)),
            ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          onPressed: enabled && !_busy ? () => _sendText(action) : null,
          icon: Icon(Icons.send_rounded, color: accent, size: 20),
        ),
      ],
    );
  }

  Widget _rpslsView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final picks = Map<String, dynamic>.from((state['picks'] as Map?) ?? const {});
    final picked = picks[_viewer] as String?;
    final last = state['last'] as Map?;
    final result = last?['result'] as String?;
    final resultText = result == null
        ? ''
        : result == 'draw'
            ? strings('tie')
            : strings('youLost', {'name': widget.names[result.replaceFirst('win:', '')] ?? ''});
    const moves = ['rock', 'paper', 'scissors', 'lizard', 'spock'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _gameHeader(strings('rpsls'), ink, accent),
        const SizedBox(height: 8),
        _scoreRow(state, ink),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in moves)
              ChoiceChip(
                label: Text(strings(m)),
                selected: picked == m,
                onSelected: state['over'] == true || picked != null || _busy
                    ? null
                    : (_) => _move({'a': 'pick', 'choice': m}),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (resultText.isNotEmpty)
          Text(strings('lastRound', {'result': resultText}), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8))),
        const SizedBox(height: 6),
        _endLine(state, ink, accent, strings, picked == null ? strings('pickMove') : strings('waitingOther')),
      ],
    );
  }

  Widget _holView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final current = state['current'] as int? ?? 1;
    final guesses = Map<String, dynamic>.from((state['guesses'] as Map?) ?? const {});
    final mine = guesses[_viewer] as String?;
    final last = state['last'] as Map?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _gameHeader(strings('hol'), ink, accent),
        const SizedBox(height: 8),
        _scoreRow(state, ink),
        const SizedBox(height: 2),
        Text(strings.holTarget(holTarget), style: TextStyle(fontSize: 11, color: ink.withValues(alpha: 0.7))),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          height: 76,
          decoration: BoxDecoration(color: _supportFill(context, accent), borderRadius: BorderRadius.circular(16)),
          alignment: Alignment.center,
          child: Text(lamDigits('$current', context), style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800, color: accent)),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final g in ['higher', 'lower'])
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: FilledButton(
                  onPressed: state['over'] == true || mine != null || _busy ? null : () => _move({'a': 'guess', 'choice': g}),
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Theme.of(context).brightness == Brightness.dark ? Colors.black : Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    minimumSize: const Size(0, 40),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                  ),
                  child: Text(strings(g), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (last != null)
          Text(strings('lastCards', {'a': lamDigits('${(last['cards'] as List)[0]}', context), 'b': lamDigits('${(last['cards'] as List)[1]}', context)}),
              style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8))),
        const SizedBox(height: 6),
        _endLine(state, ink, accent, strings, mine == null ? strings('holAsk', {'n': '$current'}) : strings('waitingOther')),
      ],
    );
  }

  Widget _wcView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final chain = List<String>.from((state['chain'] as List?) ?? const []);
    final need = state['need'] as String? ?? '';
    final players = List<String>.from(state['players'] as List);
    final turn = state['turn'] as int? ?? 0;
    final over = state['over'] == true;
    final loser = state['loser'] as String?;
    final winner = (state['winner'] as String?) ??
        (loser == null ? '' : players.firstWhere((p) => p != loser, orElse: () => ''));
    final myTurn = !over && players.isNotEmpty && players[turn % players.length] == _viewer;
    final turnStart = (state['turnStart'] as num?)?.toInt();
    final int? left = turnStart == null ? null : (60 - (_nowSec - turnStart)).clamp(0, 60);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _gameHeader(strings('wordChain'), ink, accent),
        const SizedBox(height: 6),
        Text(chain.join(' ← '), style: TextStyle(fontSize: 13, color: ink)),
        const SizedBox(height: 8),
        if (!over) Text(strings('startWith', {'letter': need}), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75))),
        const SizedBox(height: 6),
        if (!over && myTurn) _inputRow(strings('wordHint'), 'word', strings, ink, accent),
        const SizedBox(height: 6),
        if (over && state['reason'] == 'timeout')
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              state['loser'] == _viewer ? strings('timeUpYou') : strings('timeUpOther'),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: ink.withValues(alpha: 0.8)),
            ),
          ),
        if (over && state['reason'] == 'stuck')
          _status(strings('gameOver'), style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent))
        else if (over)
          _status(
            winner == _viewer ? strings('youWon') : strings('youLostSelf'),
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
          )
        else if (myTurn)
          _orangeLabel(left == null ? strings('yourTurn') : '${strings('yourTurn')} · $left')
        else
          _status(
            left == null ? strings('waitingOther') : '${strings('waitingOther')} · $left',
            style: TextStyle(fontWeight: FontWeight.w700, color: ink),
          ),
      ],
    );
  }

  Widget _egView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final clue = state['clue'] as String? ?? '';
    final guesses = Map<String, dynamic>.from((state['guesses'] as Map?) ?? const {});
    final mine = guesses[_viewer] as String?;
    final last = state['last'] as Map?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _gameHeader(strings('emojiGuess'), ink, accent),
        const SizedBox(height: 8),
        _scoreRow(state, ink),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(color: _supportFill(context, accent), borderRadius: BorderRadius.circular(16)),
          alignment: Alignment.center,
          child: Text(clue, style: const TextStyle(fontSize: 34)),
        ),
        const SizedBox(height: 8),
        if (last != null)
          Text(strings('answerIs', {'answer': last['answer'] as String? ?? ''}), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8))),
        if (last != null && (last['guesses'] as Map?)?.containsKey(_viewer) == true)
          Text(
            wcNormalize('${(last['guesses'] as Map)[_viewer]}') == wcNormalize(last['answer'] as String? ?? '')
                ? strings('yourGuessRight', {'guess': '${(last['guesses'] as Map)[_viewer]}'})
                : strings('yourGuessWrong', {'guess': '${(last['guesses'] as Map)[_viewer]}'}),
            style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8)),
          ),
        const SizedBox(height: 6),
        if (state['over'] != true && mine == null) _inputRow(strings('guessHint'), 'guess', strings, ink, accent),
        const SizedBox(height: 6),
        _endLine(state, ink, accent, strings, mine == null ? strings('yourTurn') : strings('waitingOther')),
      ],
    );
  }

  Future<void> _newStory(List<String> players) async {
    final g = _game;
    final conv = g?['conversation_id'] as String?;
    if (conv == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final game = await api.createGame(conv, 'sr', players: players);
      await api.sendGame(conv, game['id'] as String);
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('uploadFailed'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _srView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final lines = List<String>.from((state['lines'] as List?) ?? const []);
    final players = List<String>.from(state['players'] as List);
    final turn = state['turn'] as int? ?? 0;
    final over = state['over'] == true;
    final myTurn = !over && players.isNotEmpty && players[turn % players.length] == _viewer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _gameHeader(strings('storyRelay'), ink, accent),
        const SizedBox(height: 6),
        for (var i = 0; i < lines.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('${lamDigits('${i + 1}', context)}. ${lines[i]}', style: TextStyle(fontSize: 13, color: ink)),
          ),
        const SizedBox(height: 6),
        if (!over && myTurn) _inputRow(strings('lineHint'), 'line', strings, ink, accent),
        const SizedBox(height: 6),
        _status(over ? strings('storyDone') : (myTurn ? strings('yourTurn') : strings('waitingOther')),
            style: TextStyle(fontWeight: FontWeight.w700, color: ink)),
        if (over) ...[
          const SizedBox(height: 4),
          Text(strings.storyCountText(lines.length), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8))),
          const SizedBox(height: 2),
          Wrap(
            spacing: 12,
            children: [
              for (var p = 0; p < players.length; p++)
                Text(
                  strings('storyBy', {
                    'name': widget.names[players[p]] ?? '',
                    'n': '${[for (var i = 0; i < lines.length; i++) if (i % players.length == p) i].length}',
                  }),
                  style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.8)),
                ),
            ],
          ),
          const SizedBox(height: 6),
          FilledButton.tonalIcon(
            onPressed: _busy ? null : () => _newStory(players),
            icon: const Icon(Icons.menu_book_rounded, size: 18),
            label: Text(strings('storyNew')),
          ),
        ],
      ],
    );
  }

  Widget _tqView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final answerer = state['answerer'] as int? ?? 0;
    final myIndex = players.indexOf(_viewer);
    final iAnswer = myIndex == answerer;
    final asked = List<Map<String, dynamic>>.from((state['asked'] as List?) ?? const []);
    final turn = state['turn'] as int? ?? 0;
    final over = state['over'] == true;
    final myTurn = !over && !iAnswer && players.isNotEmpty && players[turn % players.length] == _viewer;
    final open = asked.isNotEmpty && asked.last['a'] == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _gameHeader(strings('twentyQuestions'), ink, accent),
        const SizedBox(height: 6),
        Text('${strings('questionsAsked')}: ${lamDigits('${asked.length}', context)}', style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75))),
        const SizedBox(height: 4),
        if (asked.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: ListView.builder(
              reverse: true,
              shrinkWrap: true,
              itemCount: asked.length,
              itemBuilder: (_, i) {
                final q = asked[asked.length - 1 - i];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text('${lamDigits('${asked.length - i}', context)}. ${q['q']} — ${q['a'] == null ? '…' : strings(q['a'] == 'yes' ? 'answerYes' : 'answerNo')}',
                      style: TextStyle(fontSize: 13, color: ink)),
                );
              },
            ),
          ),
        const SizedBox(height: 6),
        if (iAnswer && open)
          Wrap(
            spacing: 8,
            children: [
              for (final v in ['yes', 'no'])
                ActionChip(
                  label: Text(strings(v == 'yes' ? 'answerYes' : 'answerNo')),
                  onPressed: _busy ? null : () => _move({'a': 'answer', 'choice': v}),
                ),
            ],
          ),
        if (!over && myTurn && !open) _inputRow(strings('questionHint'), 'ask', strings, ink, accent),
        const SizedBox(height: 6),
        if (!iAnswer && !over) _inputRow(strings('guessHint'), 'guess', strings, ink, accent),
        const SizedBox(height: 6),
        _status(
          over
              ? (state['reveal'] != null ? strings('answerIs', {'answer': state['reveal'] as String}) : strings('tie'))
              : (iAnswer
                  ? (open ? strings('answerNow') : strings('waitingOther'))
                  : (myTurn ? strings('yourTurn') : strings('waitingOther'))),
          style: TextStyle(fontWeight: FontWeight.w700, color: ink),
        ),
      ],
    );
  }

  Future<void> _drop(int col) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'drop', 'col': col});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _claim(String side, int index) async {
    final g = _game;
    if (g == null || _busy) return;
    final api = AppScope.of(context).api;
    final strings = AppScope.of(context).strings;
    setState(() => _busy = true);
    try {
      final next = await api.gameMove(widget.gameId, {'a': 'claim', 'side': side, 'index': index});
      if (mounted) setState(() => _game = {...g, 'state': next});
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(strings('moveFailed'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _c4View(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final board = List<String>.from((state['board'] as List).cast<String>());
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
                : strings('youLostSelf'),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = _status(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.view_column_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('connectFour'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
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
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (var i = 0; i < 42; i++)
              GestureDetector(
                onTap: over || !myTurn ? null : () => _drop(i % 7),
                child: Container(
                  margin: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: board[i].isEmpty
                        ? ink.withValues(alpha: widget.mine ? 0.08 : 0.05)
                        : board[i] == _viewer
                            ? accent
                            : ink.withValues(alpha: 0.45),
                    border: Border.all(
                      color: line.contains(i) ? accent : ink.withValues(alpha: 0.12),
                      width: line.contains(i) ? 2 : 1,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Widget _dbView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final players = List<String>.from(state['players'] as List);
    final other = players.firstWhere((p) => p != _viewer, orElse: () => players.first);
    final h = List<bool>.from((state['h'] as List).cast<bool>());
    final v = List<bool>.from((state['v'] as List).cast<bool>());
    final owners = List<String>.from((state['owners'] as List).cast<String>());
    final scores = Map<String, dynamic>.from((state['scores'] as Map?) ?? const {});
    final turn = state['turn'] as int? ?? 0;
    final over = state['over'] == true;
    final winner = state['winner'] as String?;
    final myTurn = !over && players.isNotEmpty && players[turn % players.length] == _viewer;
    final mineScore = (scores[_viewer] ?? 0) as int;
    final theirScore = (scores[other] ?? 0) as int;

    // 9 by 9: dots on even rows and columns, edges between them, box owners inside.
    final cells = <Widget>[];
    for (var r = 0; r < 9; r++) {
      for (var c = 0; c < 9; c++) {
        final evenRow = r.isEven, evenCol = c.isEven;
        Widget child;
        if (evenRow && evenCol) {
          child = Center(child: Container(width: 4, height: 4, decoration: BoxDecoration(shape: BoxShape.circle, color: ink.withValues(alpha: 0.35))));
        } else if (evenRow) {
          final idx = (r ~/ 2) * 4 + ((c - 1) ~/ 2);
          child = GestureDetector(
            onTap: over || !myTurn || h[idx] ? null : () => _claim('h', idx),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(
                color: h[idx] ? accent : ink.withValues(alpha: widget.mine ? 0.12 : 0.08),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          );
        } else if (evenCol) {
          final idx = ((r - 1) ~/ 2) * 5 + (c ~/ 2);
          child = GestureDetector(
            onTap: over || !myTurn || v[idx] ? null : () => _claim('v', idx),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: v[idx] ? accent : ink.withValues(alpha: widget.mine ? 0.12 : 0.08),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          );
        } else {
          final box = ((r - 1) ~/ 2) * 4 + ((c - 1) ~/ 2);
          final owner = owners[box];
          child = Container(
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: owner.isEmpty
                  ? Colors.transparent
                  : owner == _viewer
                      ? accent.withValues(alpha: 0.35)
                      : ink.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(4),
            ),
          );
        }
        cells.add(child);
      }
    }

    final Widget status;
    if (over) {
      status = Text(
        winner == null
            ? strings('tie')
            : winner == _viewer
                ? strings('youWon')
                : strings('youLostSelf'),
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: accent),
      );
    } else {
      status = _status(myTurn ? strings('yourTurn') : strings('waitingOther'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.grid_4x4_rounded, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('dotsBoxes'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: Text('${widget.names[_viewer] ?? ''} ${lamDigits('$mineScore', context)}', style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
            Expanded(child: Text('${widget.names[other] ?? ''} ${lamDigits('$theirScore', context)}', textAlign: TextAlign.end, style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.75)))),
          ],
        ),
        const SizedBox(height: 8),
        AspectRatio(aspectRatio: 1, child: GridView.count(crossAxisCount: 9, physics: const NeverScrollableScrollPhysics(), children: cells)),
        const SizedBox(height: 8),
        status,
      ],
    );
  }

  Widget _gameView(BuildContext context, Map<String, dynamic> state, Color ink, Color accent, Strings strings) {
    final kind = _game?['kind'];
    if (kind == 'rpsls') return _rpslsView(context, state, ink, accent, strings);
    if (kind == 'hol') return _holView(context, state, ink, accent, strings);
    if (kind == 'wc') return _wcView(context, state, ink, accent, strings);
    if (kind == 'eg') return _egView(context, state, ink, accent, strings);
    if (kind == 'sr') return _srView(context, state, ink, accent, strings);
    if (kind == 'tq') return _tqView(context, state, ink, accent, strings);
    if (kind == 'c4') {
      return _c4View(context, state, ink, accent, strings);
    }
    if (kind == 'db') {
      return _dbView(context, state, ink, accent, strings);
    }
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
    final picks = Map<String, dynamic>.from((state['picks'] as Map?) ?? const {});
    final winner = state['winner'] as String?;
    final last = state['last'] as Map?;
    final myPick = picks[_viewer] as String?;
    final theirName = widget.names[other] ?? '';

    Widget status;
    if (winner != null) {
      status = Text(
        winner == _viewer ? strings('youWon') : strings('youLostSelf'),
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
      status = _status(strings('yourTurn'), style: TextStyle(fontWeight: FontWeight.w700, color: ink));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.back_hand_outlined, size: 18, color: accent),
            const SizedBox(width: 6),
            Expanded(child: Text(strings('rps'), style: TextStyle(fontWeight: FontWeight.w800, color: ink))),
            Text(strings('roundN', {'n': lamDigits('${state['round'] ?? 1}', context)}), style: TextStyle(fontSize: 12, color: ink.withValues(alpha: 0.7))),
          ],
        ),
        const SizedBox(height: 8),
        _scoreRow(state, ink, accent: accent),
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


/// Icons.logout does not carry matchTextDirection, so the framework never
/// mirrors it and its arrow keeps pointing right in an RTL layout. Every other
/// directional icon in the app mirrors by itself, so this one is flipped here
/// rather than at each call site.
class LogoutIcon extends StatelessWidget {
  const LogoutIcon({super.key, this.color, this.size = 24});

  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) => Transform.flip(
        flipX: Directionality.of(context) == TextDirection.rtl,
        child: Icon(Icons.logout, color: color, size: size),
      );
}
