import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'package:flutter/material.dart';

import 'api.dart';
import 'e2e.dart';
import 'e2e_session.dart';
import 'i18n.dart';
import 'secure_screen.dart';

/// Asks for the passphrase when this device has no key yet. Returns when the
/// account is ready (or the person has no way forward). Never closes by tapping
/// outside: messages cannot be read or sent until it is done.
Future<void> runE2eeGate(BuildContext context, LammaApi api, Strings strings) async {
  final state = await api.e2ee.init();
  if (state == E2eeState.ready || state == E2eeState.unknown || !context.mounted) return;
  // Secret phrase on screen: block Android screenshots while it is open.
  await setSecureScreen(true);
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _GateDialog(api: api, strings: strings, create: state == E2eeState.needsSetup),
    );
  } finally {
    await setSecureScreen(false);
  }
}

enum _Step { unlock, create, forgot, reset, recover }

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
  final _code = TextEditingController();
  late _Step _step = widget.create ? _Step.create : _Step.unlock;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _pass.dispose();
    _again.dispose();
    _code.dispose();
    super.dispose();
  }

  bool get _needsConfirm => _step == _Step.create || _step == _Step.reset || _step == _Step.recover;

  Future<void> _go() async {
    final s = widget.strings;
    if (_needsConfirm) {
      if (!passphraseOk(_pass.text)) {
        setState(() => _error = s('e2eTooShort'));
        return;
      }
      if (_pass.text != _again.text) {
        setState(() => _error = s('e2eMismatch'));
        return;
      }
    }
    if (_step == _Step.recover && _code.text.trim().isEmpty) {
      setState(() => _error = s('e2eRecoverWrong'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      switch (_step) {
        case _Step.unlock:
          await widget.api.e2ee.unlock(_pass.text);
        case _Step.create:
        case _Step.reset:
          // Both make a fresh identity and a fresh code: the code is shown once,
          // here, and the screen that follows asks for it back with the code
          // hidden, because a tap while it is on screen proves nothing.
          final code = _step == _Step.create
              ? await widget.api.e2ee.setup(_pass.text)
              : await widget.api.e2ee.reset(_pass.text);
          if (!mounted) return;
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _ShowCodeDialog(strings: s, code: code, afterReset: _step == _Step.reset),
          );
        case _Step.recover:
          await widget.api.e2ee.recoverWithCode(_code.text, _pass.text);
        case _Step.forgot:
          return;
      }
      if (mounted) Navigator.of(context).pop();
    } on SecretBoxAuthenticationError {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = s(_step == _Step.recover ? 'e2eRecoverWrong' : 'e2eWrong');
      });
    } on E2eeNotReady {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = s('e2eNoRecovery');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = s('e2eFail');
      });
    }
  }

  String get _title => switch (_step) {
        _Step.reset => widget.strings('e2eForgot'),
        _Step.forgot => widget.strings('e2eForgot'),
        _Step.recover => widget.strings('e2eRecoverTitle'),
        _Step.create => widget.strings('e2eSetupTitle'),
        _Step.unlock => widget.strings('e2eUnlockTitle'),
      };

  String get _body => switch (_step) {
        _Step.reset => widget.strings('e2eResetBody'),
        _Step.forgot => '',
        _Step.recover => widget.strings('e2eRecoverBody'),
        _Step.create => widget.strings('e2eSetupBody'),
        _Step.unlock => widget.strings('e2eUnlockBody'),
      };

  String get _doLabel => switch (_step) {
        _Step.reset => widget.strings('e2eResetDo'),
        _Step.forgot => '',
        _Step.recover => widget.strings('e2eRecoverDo'),
        _Step.create => widget.strings('e2eCreate'),
        _Step.unlock => widget.strings('e2eUnlock'),
      };

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Row(children: [const Icon(Icons.lock_outline), const SizedBox(width: 8), Flexible(child: Text(_title))]),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_step == _Step.forgot) ...[
                // Two ways out, the safe one first: someone holding a code must
                // not be walked into the screen that abandons the old keys, and
                // the reset screen's warning is only honest for a person who has
                // just said they have no code.
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('e2e-have-code'),
                    onPressed: _busy ? null : () => setState(() { _step = _Step.recover; _error = null; }),
                    child: Text(s('e2eHaveCode')),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    key: const Key('e2e-no-code'),
                    onPressed: _busy ? null : () => setState(() { _step = _Step.reset; _error = null; }),
                    child: Text(s('e2eNoCode')),
                  ),
                ),
              ] else ...[
                Text(_body),
                // The body and the first field label used to touch at 200%: the
                // sentence keeps its own line's worth of room here, same as the
                // show-once prompt does.
                const SizedBox(height: 18),
                if (_step == _Step.recover)
                  TextField(
                    key: const Key('e2e-recovery-code'),
                    controller: _code,
                    enabled: !_busy,
                    autofocus: true,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(labelText: s('e2eRecoverCode')),
                  ),
                if (_step == _Step.recover) const SizedBox(height: 12),
                TextField(
                  key: const Key('e2e-pass'),
                  controller: _pass,
                  obscureText: true,
                  enabled: !_busy,
                  autofocus: _step != _Step.recover,
                  decoration: InputDecoration(labelText: s('e2ePass')),
                  onSubmitted: _needsConfirm ? null : (_) => _go(),
                ),
                if (_needsConfirm)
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
            ],
          ),
        ),
        actions: [
          if (_step == _Step.forgot)
            // Without this the fork is a dead end: the dialog cannot be dismissed
            // and there is no way back to the passphrase field.
            TextButton(
              key: const Key('e2e-forgot-back'),
              onPressed: _busy ? null : () => setState(() { _step = _Step.unlock; _error = null; }),
              child: Text(s('e2eBack')),
            ),
          if (_step == _Step.unlock)
            TextButton(
              onPressed: _busy ? null : () => setState(() { _step = _Step.forgot; _error = null; }),
              child: Text(s('e2eForgot')),
            ),
          if (_step == _Step.reset || _step == _Step.recover)
            TextButton(
              onPressed: _busy ? null : () => setState(() { _step = _Step.forgot; _error = null; }),
              child: Text(s('e2eBack')),
            ),
          if (_step != _Step.forgot)
            FilledButton(
              key: const Key('e2e-go'),
              onPressed: _busy ? null : _go,
              child: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_doLabel),
            ),
        ],
      ),
    );
  }
}

/// The recovery code, in whole groups only.
///
/// Each group is its own run and cannot break inside itself, so a line can only
/// end between groups. The dash that separates two groups opens the next line
/// instead of dangling at the end of the previous one, which is what makes a
/// wrapped code unambiguous. A one-time secret that splits inside a group
/// invites a transcription error, and a mis-typed code is every message gone.
class _RecoveryCodeText extends StatelessWidget {
  const _RecoveryCodeText({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final groups = code.split('-').where((g) => g.isNotEmpty).toList();
    return SelectionArea(
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Wrap(
          children: [
            for (var i = 0; i < groups.length; i++)
              Text(
                i == 0 ? groups[i] : '-${groups[i]}',
                softWrap: false,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 20, letterSpacing: 2),
              ),
          ],
        ),
      ),
    );
  }
}

/// The recovery code, shown once. Two steps: read it, then type it back with
/// the code hidden. This is the only moment a false sense of safety costs a
/// person every message they own, so the check has to be real.
class _ShowCodeDialog extends StatefulWidget {
  const _ShowCodeDialog({required this.strings, required this.code, required this.afterReset});

  final Strings strings;
  final String code;
  final bool afterReset;

  @override
  State<_ShowCodeDialog> createState() => _ShowCodeDialogState();
}

class _ShowCodeDialogState extends State<_ShowCodeDialog> {
  final _typed = TextEditingController();
  bool _confirm = false;
  String? _error;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  void _next() {
    if (!_confirm) {
      setState(() {
        _confirm = true;
        _error = null;
      });
      return;
    }
    if (normalizeRecoveryCode(_typed.text) != normalizeRecoveryCode(widget.code)) {
      setState(() => _error = widget.strings('e2eCodeMismatch'));
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(s('e2eCodeTitle')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _confirm ? s('e2eCodeAgain') : (widget.afterReset ? s('e2eCodeBodyReset') : s('e2eCodeBody')),
                textAlign: TextAlign.start,
              ),
              // The prompt gets its own room above the field: at 200% the label
              // and the sentence were touching.
              const SizedBox(height: 18),
              if (!_confirm) ...[
                _RecoveryCodeText(code: widget.code),
                const SizedBox(height: 14),
                Text(
                  s('e2eCodeLost'),
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ] else
                TextField(
                  key: const Key('e2e-code-again'),
                  controller: _typed,
                  autofocus: true,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: s('e2eRecoverCode')),
                  onSubmitted: (_) => _next(),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            key: const Key('e2e-code-next'),
            onPressed: _next,
            child: Text(_confirm ? s('e2eCodeConfirm') : s('e2eCodeSaved')),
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
