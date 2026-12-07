import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import 'api.dart';
import 'diagnostics.dart';
import 'i18n.dart';
import 'main.dart';

/// Old phone accounts may skip the "add your email" step for this session.
bool addEmailLater = false;

enum Gate { username, addEmail, complete, confirmEmail, home }

/// Pure rule for the first screen of a signed-in person (tested).
Gate gateKind({required bool placeholderEmail, required bool hasUsername, required bool emailOk, required bool pwSet, required bool later}) {
  if (placeholderEmail) {
    // Old phone account: pick a username, then be asked for a real email.
    if (!hasUsername) return Gate.username;
    return later ? Gate.home : Gate.addEmail;
  }
  // New sign-up, page 2: name, username and password.
  if (!hasUsername) return Gate.complete;
  // An email-only account made before codes existed: confirm the address once.
  if (!emailOk && !pwSet) return Gate.confirmEmail;
  return Gate.home;
}

/// Which screen a signed-in person sees first.
Widget gateFor(AppState state) {
  final api = state.api;
  final me = state.me!;
  if (state.mustSetPassword) return const SetPasswordScreen();
  switch (gateKind(
    placeholderEmail: api.hasPlaceholderEmail,
    hasUsername: me.username != null,
    emailOk: api.meta['email_ok'] == true,
    pwSet: api.meta['pw_set'] == true,
    later: addEmailLater,
  )) {
    case Gate.username:
      return const UsernameScreen();
    case Gate.addEmail:
      return const EmailStepScreen(legacy: true);
    case Gate.complete:
      return const CompleteScreen();
    case Gate.confirmEmail:
      return const EmailStepScreen(legacy: false);
    case Gate.home:
      return const HomeScreen();
  }
}

Widget _shell(BuildContext context, List<Widget> children) {
  return Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ),
      ),
    ),
  );
}

Widget _busyChild(bool busy, String label) =>
    busy ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(label);

/// Page 2 of sign-up: display name, username and the Lamma password.
class CompleteScreen extends StatefulWidget {
  const CompleteScreen({super.key});

  @override
  State<CompleteScreen> createState() => _CompleteScreenState();
}

class _CompleteScreenState extends State<CompleteScreen> {
  final _name = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  bool _failed = false;
  ErrMsg? _error;

  Future<void> _save() async {
    LamLog.instance.record('ui', 'complete.save.enter');
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final state = AppScope.of(context);
      final name = _name.text.trim();
      final username = _user.text.trim().toLowerCase();
      if (name.isEmpty) {
        setState(() => _error = ErrMsg('missingName'));
        return;
      }
      if (!usernamePattern.hasMatch(username)) {
        setState(() => _error = ErrMsg('badUsername'));
        return;
      }
      if (_pass.text.length < 8) {
        setState(() => _error = ErrMsg('shortPassword'));
        return;
      }
      LamLog.instance.record('ui', 'complete.save.valid');
      final ok = await state.api.completeAccount(name: name, username: username, password: _pass.text);
      LamLog.instance.record('ui', 'complete.save.result $ok');
      if (!ok) {
        if (mounted) setState(() => _error = ErrMsg('usernameTaken'));
        return;
      }
      await state.refreshProfile();
    } on AuthException catch (e) {
      LamLog.instance.record('ui', 'complete.save.auth $e');
      if (mounted) {
        setState(() {
          final same = e.code == 'same_password';
          _error = ErrMsg(e.code == 'weak_password'
              ? 'shortPassword'
              : same
                  ? 'samePassword'
                  : 'saveFailed');
          _failed = e.code != 'weak_password' && !same;
        });
      }
    } catch (e, st) {
      LamLog.instance.record('ui', e, st);
      if (mounted) {
        setState(() {
          _error = ErrMsg('saveFailed');
          _failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      LamLog.instance.record('ui', 'complete.save.done');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
    final theme = Theme.of(context);
    return _shell(context, [
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: IconButton(tooltip: strings('language'), onPressed: () => state.setArabic(!state.arabic), icon: const Icon(Icons.translate)),
      ),
      Text(strings('completeTitle'), textAlign: TextAlign.center, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 8),
      Text(strings('completeBody', {'email': state.api.authEmail}), textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
      const SizedBox(height: 20),
      TextField(
        key: const ValueKey('complete-name'),
        controller: _name,
        autofocus: true,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(labelText: strings('name')),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('complete-user'),
        controller: _user,
        autocorrect: false,
        textDirection: TextDirection.ltr,
        textInputAction: TextInputAction.next,
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_]')), LengthLimitingTextInputFormatter(20)],
        decoration: InputDecoration(labelText: strings('username'), prefixText: '@', helperText: strings('usernameRules'), helperMaxLines: 2),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('complete-pass'),
        controller: _pass,
        obscureText: true,
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(labelText: strings('password'), helperText: strings('passwordRule')),
      ),
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!.text(strings), style: TextStyle(color: theme.colorScheme.error)),
      ],
      const SizedBox(height: 18),
      FilledButton(
        onPressed: _busy
            ? null
            : () {
                LamLog.instance.record('ui', 'complete.save.button');
                _save();
              },
        child: _busyChild(_busy, _failed ? strings('retry') : strings('createAccount')),
      ),
      TextButton(onPressed: () => state.signOut(), child: Text(strings('signOut'))),
    ]);
  }
}

/// Email step for existing accounts.
/// legacy = old phone account (adds a real email, may skip for now);
/// otherwise an email-only account confirms its address with a code.
class EmailStepScreen extends StatefulWidget {
  const EmailStepScreen({super.key, required this.legacy});
  final bool legacy;

  @override
  State<EmailStepScreen> createState() => _EmailStepScreenState();
}

class _EmailStepScreenState extends State<EmailStepScreen> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  bool _sent = false;
  bool _busy = false;
  ErrMsg? _error;
  int _resendIn = 0;
  Timer? _resendTimer;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _email.dispose();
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

  Future<void> _resend() async {
    final state = AppScope.of(context);
    final email = widget.legacy ? _email.text.trim() : state.api.authEmail;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.legacy) {
        await state.api.startAddEmail(email);
      } else {
        await state.api.sendConfirmCode(email);
      }
      if (!mounted) return;
      setState(() {
        _sent = true;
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

  Future<void> _go() async {
    final state = AppScope.of(context);
    final email = widget.legacy ? _email.text.trim() : state.api.authEmail;
    if (!_sent && (!email.contains('@') || email.length < 5)) return setState(() => _error = ErrMsg('badEmail'));
    if (_sent && _code.text.trim().length < 6) return setState(() => _error = ErrMsg('badCode'));
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!_sent) {
        if (widget.legacy) {
          await state.api.startAddEmail(email);
        } else {
          await state.api.sendConfirmCode(email);
        }
        if (mounted) setState(() => _sent = true);
        return;
      }
      if (widget.legacy) {
        await state.api.confirmAddEmail(email, _code.text);
      } else {
        await state.api.verifyEmailCode(email, _code.text);
        await state.api.markEmailOk();
      }
      await state.refreshProfile();
      if (mounted) setState(() {});
    } on BadCodeException catch (e) {
      // The server counts the tries and says how many are left.
      if (mounted) setState(() => _error = ErrMsg('badCodeLeft', n: e.left));
    } on AuthException catch (e) {
      final key = switch (e.code ?? '') {
        'email_exists' || 'user_already_exists' => 'emailTaken',
        'over_email_send_rate_limit' || 'over_request_rate_limit' => 'tryLater',
        'otp_expired' => 'codeExpired',
        'code_locked' => 'codeLocked',
        'bad_code' => 'badCode',
        'send_failed' => 'tryLater',
        _ => _sent ? 'badCode' : 'badEmail',
      };
      if (mounted) {
        setState(() {
          _error = ErrMsg(key);
          if (key == 'codeLocked' || key == 'codeExpired') {
            _sent = false;
            _code.clear();
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = ErrMsg('saveFailed'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final strings = state.strings;
    final theme = Theme.of(context);
    final email = widget.legacy ? _email.text.trim() : state.api.authEmail;
    return _shell(context, [
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: IconButton(tooltip: strings('language'), onPressed: () => state.setArabic(!state.arabic), icon: const Icon(Icons.translate)),
      ),
      Text(strings(widget.legacy ? 'addEmailTitle' : 'confirmEmailTitle'), textAlign: TextAlign.center, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 8),
      Text(strings(widget.legacy ? 'addEmailBody' : 'confirmEmailBody', {'email': state.api.authEmail}), textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
      const SizedBox(height: 20),
      if (widget.legacy)
        TextField(
          key: const ValueKey('legacy-email'),
          controller: _email,
          enabled: !_sent,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: strings('email'), hintText: 'name@example.com'),
        ),
      if (_sent) ...[
        const SizedBox(height: 12),
        Text(strings('codeSent', {'email': email}), style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('email-code'),
          controller: _code,
          autofocus: true,
          keyboardType: TextInputType.number,
          textDirection: TextDirection.ltr,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(8)],
          onSubmitted: (_) => _go(),
          decoration: InputDecoration(labelText: strings('codeLabel')),
        ),
        const SizedBox(height: 6),
        Text(strings('spamHint'), style: theme.textTheme.bodySmall),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: (_busy || _resendIn > 0) ? null : _resend,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(_resendIn > 0 ? strings('resendIn', {'s': '$_resendIn'}) : strings('resend')),
          ),
        ),
      ],
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!.text(strings), style: TextStyle(color: theme.colorScheme.error)),
      ],
      const SizedBox(height: 18),
      FilledButton(onPressed: _busy ? null : _go, child: _busyChild(_busy, strings(_sent ? 'confirmCode' : 'sendCode'))),
      if (widget.legacy)
        TextButton(
          onPressed: () {
            addEmailLater = true;
            state.refreshProfile();
          },
          child: Text(strings('later')),
        ),
      TextButton(onPressed: () => state.signOut(), child: Text(strings('signOut'))),
    ]);
  }
}


/// After a reset code: the person must choose a new password before the app opens.
class SetPasswordScreen extends StatefulWidget {
  const SetPasswordScreen({super.key});

  @override
  State<SetPasswordScreen> createState() => _SetPasswordScreenState();
}

class _SetPasswordScreenState extends State<SetPasswordScreen> {
  final _a = TextEditingController();
  final _b = TextEditingController();
  bool _busy = false;
  ErrMsg? _error;

  Future<void> _save() async {
    final state = AppScope.of(context);
    if (_a.text.length < 8) {
      setState(() => _error = ErrMsg('shortPassword'));
      return;
    }
    if (_a.text != _b.text) {
      setState(() => _error = ErrMsg('passMismatch'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await state.api.setPassword(_a.text);
      state.passwordSet();
    } on AuthException catch (e) {
      // The server refuses the password the account already has: say that,
      // not the catch-all "too many attempts".
      final key = e.code == 'same_password' ? 'samePassword' : 'tryLater';
      if (mounted) setState(() => _error = ErrMsg(key));
    } catch (_) {
      if (mounted) setState(() => _error = ErrMsg('tryLater'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final s = state.strings;
    return _shell(context, [
      Text(s('resetTitle'), style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      Text(s('resetBody')),
      const SizedBox(height: 18),
      TextField(controller: _a, obscureText: true, autofocus: true, decoration: InputDecoration(labelText: s('newPassword'))),
      const SizedBox(height: 12),
      TextField(controller: _b, obscureText: true, onSubmitted: (_) => _save(), decoration: InputDecoration(labelText: s('newPasswordAgain'))),
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!.text(s), style: TextStyle(color: Theme.of(context).colorScheme.error)),
      ],
      const SizedBox(height: 18),
      FilledButton(onPressed: _busy ? null : _save, child: _busyChild(_busy, s('savePassword'))),
    ]);
  }
}
