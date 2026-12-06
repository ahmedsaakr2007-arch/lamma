import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'package:flutter/material.dart';

import 'api.dart';
import 'e2e.dart';
import 'e2e_session.dart';
import 'i18n.dart';

/// Asks for the passphrase when this device has no key yet. Returns when the
/// account is ready (or the person has no way forward). Never closes by tapping
/// outside: messages cannot be read or sent until it is done.
Future<void> runE2eeGate(BuildContext context, LammaApi api, Strings strings) async {
  final state = await api.e2ee.init();
  if (state == E2eeState.ready || state == E2eeState.unknown || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _GateDialog(api: api, strings: strings, create: state == E2eeState.needsSetup),
  );
}

class _GateDialog extends StatefulWidget {
  const _GateDialog({required this.api, required this.strings, required this.create});

  final LammaApi api;
  final Strings strings;
  final bool create;

  @override
  State<_GateDialog> createState() => _GateDialogState();
}

class _GateDialogState extends State<_GateDialog> {
  final _pass = TextEditingController();
  final _again = TextEditingController();
  late final bool _create = widget.create;
  bool _reset = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _pass.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final s = widget.strings;
    final needsConfirm = _create || _reset;
    if (needsConfirm) {
      if (!passphraseOk(_pass.text)) {
        setState(() => _error = s('e2eTooShort'));
        return;
      }
      if (_pass.text != _again.text) {
        setState(() => _error = s('e2eMismatch'));
        return;
      }
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_reset) {
        await widget.api.e2ee.reset(_pass.text);
      } else if (_create) {
        await widget.api.e2ee.setup(_pass.text);
      } else {
        await widget.api.e2ee.unlock(_pass.text);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      final wrong = !_create && !_reset && e is SecretBoxAuthenticationError;
      setState(() {
        _busy = false;
        _error = wrong ? s('e2eWrong') : s('e2eFail');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final needsConfirm = _create || _reset;
    final title = _reset ? s('e2eForgot') : (_create ? s('e2eSetupTitle') : s('e2eUnlockTitle'));
    final body = _reset ? s('e2eResetBody') : (_create ? s('e2eSetupBody') : s('e2eUnlockBody'));
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Row(children: [const Icon(Icons.lock_outline), const SizedBox(width: 8), Flexible(child: Text(title))]),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(body),
              const SizedBox(height: 12),
              TextField(
                key: const Key('e2e-pass'),
                controller: _pass,
                obscureText: true,
                enabled: !_busy,
                autofocus: true,
                decoration: InputDecoration(labelText: s('e2ePass')),
                onSubmitted: needsConfirm ? null : (_) => _go(),
              ),
              if (needsConfirm)
                TextField(
                  key: const Key('e2e-again'),
                  controller: _again,
                  obscureText: true,
                  enabled: !_busy,
                  decoration: InputDecoration(labelText: s('e2ePassAgain')),
                  onSubmitted: (_) => _go(),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
        actions: [
          if (!_create && !_reset)
            TextButton(onPressed: _busy ? null : () => setState(() => _reset = true), child: Text(s('e2eForgot'))),
          if (_reset) TextButton(onPressed: _busy ? null : () => setState(() => _reset = false), child: Text(s('e2eBack'))),
          FilledButton(
            key: const Key('e2e-go'),
            onPressed: _busy ? null : _go,
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(_reset ? s('e2eResetDo') : (_create ? s('e2eCreate') : s('e2eUnlock'))),
          ),
        ],
      ),
    );
  }
}

/// One code per other member, to read out loud and compare.
Future<void> showSafetyCodes(BuildContext context, LammaApi api, Strings strings, Map<String, String> others) async {
  final mine = api.e2ee.myPublicKey;
  final rows = <MapEntry<String, String?>>[];
  for (final e in others.entries) {
    final theirs = await api.e2ee.publicKeyOf(e.key);
    rows.add(MapEntry(e.value, mine == null || theirs == null ? null : await safetyCode(mine, theirs)));
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(strings('safetyCode')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(strings('safetyBody')),
            const SizedBox(height: 12),
            for (final r in rows) ...[
              Text(r.key, style: const TextStyle(fontWeight: FontWeight.w700)),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(r.value ?? strings('safetyNone'), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()], fontSize: 16, letterSpacing: 1)),
              ),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: Text(strings('e2eBack')))],
    ),
  );
}
