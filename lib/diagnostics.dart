/// A local record of the failures the app survives.
///
/// Nothing here leaves the device on its own: no network, no service, no
/// table. It is a ring buffer of the last 120 entries, kept in the same
/// platform store the theme choice uses, and the only way out is the copy
/// button on the settings screen, which the person presses.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'log_sink_stub.dart' if (dart.library.js_interop) 'log_sink_web.dart' as sink;

class LamLog {
  LamLog._();

  static final LamLog instance = LamLog._();

  static const _storeKey = 'lamma_error_log';

  /// TEST-only switch: --dart-define=LOG_MIRROR=1 also mirrors the log into a
  /// plain browser key, so a failed sign-in can be read without a session.
  static const _mirror = bool.fromEnvironment('LOG_MIRROR');
  static const _capacity = 120;
  static const _maxMessage = 400;
  static const _maxTrace = 500;

  final _entries = <Map<String, Object?>>[];
  final _store = const FlutterSecureStorage();
  Future<void> _writing = Future<void>.value();
  bool _loaded = false;

  /// Newest last.
  List<Map<String, Object?>> get entries => List<Map<String, Object?>>.unmodifiable(_entries);

  int get length => _entries.length;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await _store.read(key: _storeKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final row in decoded) {
        if (row is Map) _entries.add(Map<String, Object?>.from(row));
      }
      while (_entries.length > _capacity) {
        _entries.removeAt(0);
      }
    } catch (_) {
      // A log that cannot be read must never be the reason the app fails.
    }
  }

  /// Records one failure. Never throws, never blocks the caller, and keeps
  /// going when the store is full or refuses.
  void record(String tag, Object error, [StackTrace? stack]) {
    try {
      _entries.add({
        't': DateTime.now().toIso8601String(),
        'tag': tag,
        'msg': _clip('$error', _maxMessage),
        if (stack != null) 'trace': _clip(stack.toString().split('\n').take(4).join(' | '), _maxTrace),
      });
      while (_entries.length > _capacity) {
        _entries.removeAt(0);
      }
      _persist();
      if (_mirror) sink.mirrorLog(asText());
    } catch (_) {
      // Logging must never be the failure.
    }
  }

  Future<void> clear() async {
    _entries.clear();
    _persist();
  }

  /// The whole log as plain text, one entry per line, newest first - the shape
  /// a person can paste into a message.
  String asText() {
    if (_entries.isEmpty) return '';
    final out = StringBuffer();
    for (final e in _entries.reversed) {
      final t = '${e['t']}'.replaceFirst('T', ' ');
      out.writeln('$t  ${e['tag']}  ${e['msg']}');
      final trace = e['trace'];
      if (trace is String && trace.isNotEmpty) out.writeln('    $trace');
    }
    return out.toString();
  }

  /// One write per [writeGap] at most: a burst of failures must not turn into
  /// a burst of storage writes. The last snapshot always wins.
  static const writeGap = Duration(seconds: 2);
  Timer? _flushTimer;
  bool _dirty = false;

  void _persist() {
    _dirty = true;
    if (_flushTimer?.isActive ?? false) return;
    _flushTimer = Timer(writeGap, _flush);
  }

  void _flush() {
    if (!_dirty) return;
    _dirty = false;
    final snapshot = jsonEncode(_entries);
    _writing = _writing.then((_) async {
      try {
        await _store.write(key: _storeKey, value: snapshot);
      } catch (_) {
        // Storage refused (web quota, locked keystore): keep the in-memory log.
      }
    });
  }

  static String _clip(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}...';

  /// Catches what Flutter catches (build, layout, paint) and what escapes to
  /// the platform (uncaught async errors in release builds).
  static void install() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      instance.record('flutter', details.exception, details.stack);
      previous?.call(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      instance.record('platform', error, stack);
      return true;
    };
  }
}
