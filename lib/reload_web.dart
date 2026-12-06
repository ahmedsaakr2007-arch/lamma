import 'dart:html' as html;

/// Drops this browser's cached copies of the site and loads it again, so one
/// tap picks up every deploy that happened since the page was opened.
Future<void> hardReload() async {
  try {
    final regs = await html.window.navigator.serviceWorker?.getRegistrations();
    if (regs != null) {
      for (final reg in regs) {
        await reg.unregister();
      }
    }
  } catch (_) {}
  try {
    final caches = html.window.caches;
    if (caches != null) {
      final keys = await caches.keys();
      for (final key in keys) {
        await caches.delete(key);
      }
    }
  } catch (_) {}
  html.window.location.reload();
}
