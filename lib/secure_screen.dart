import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android-only screenshot protection for the secret-phrase screens.
///
/// While a phrase screen is open this sets the system FLAG_SECURE on the app
/// window, so Android blocks screenshots and screen recording of it (the
/// capture comes out black). Every other screen is untouched: the flag is
/// cleared as soon as the phrase screen closes.
///
/// On web and iOS this does nothing: a browser or iOS capture cannot be
/// blocked this way, and the phrase screens there are unchanged.
const MethodChannel _channel = MethodChannel('lamma/secure');

Future<void> setSecureScreen(bool on) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await _channel.invokeMethod<void>('setSecure', on);
  } on MissingPluginException catch (e) {
    debugPrint('secure_screen: native handler missing, screenshots stay allowed (${e.message})');
  } catch (e, st) {
    debugPrint('secure_screen: setSecure($on) failed: $e\n$st');
  }
}
