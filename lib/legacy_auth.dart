// Legacy sign-up screen (phone + name + password), kept for the live web build
// while the passwordless email-code sign-up waits for mail sending.
// Enabled per build with --dart-define=LEGACY_SIGNUP=true.
import 'package:flutter/material.dart';
import 'theme.dart';
import 'package:flutter/services.dart';

import 'main.dart';

/// Build-time switch: live ships the old phone+password sign-up until mail works.
const bool legacySignup = bool.fromEnvironment('LEGACY_SIGNUP');

class LegacyAuthScreen extends StatefulWidget {
  const LegacyAuthScreen({super.key});

  @override
  State<LegacyAuthScreen> createState() => _LegacyAuthScreenState();
}

class _LegacyAuthScreenState extends State<LegacyAuthScreen> {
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
        await state.api.signUpLegacy(phone: _phone.text, name: _name.text, password: _password.text);
      } else {
        await state.api.signInPhone(phone: _phone.text, password: _password.text);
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
                    width: 88,
                    height: 88,
                    decoration: BoxDecoration(color: palette.primary, borderRadius: BorderRadius.circular(26)),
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

