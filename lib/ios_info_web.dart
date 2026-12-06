import 'dart:html' as html;

/// True on an iPhone or iPad browser. On those, "Add to Home Screen" in Safari
/// is the only way to install the site, and there is no APK to download.
bool isIosDevice() {
  final ua = html.window.navigator.userAgent;
  return ua.contains('iPhone') || ua.contains('iPad');
}

/// True when this page is already running as the installed home-screen app,
/// where the install hint would be noise.
bool isIosInstalled() {
  try {
    if (!isIosDevice()) return false;
    if (html.window.matchMedia('(display-mode: standalone)').matches) return true;
    final nav = html.window.navigator as dynamic;
    return nav.standalone == true;
  } catch (_) {
    return false;
  }
}
