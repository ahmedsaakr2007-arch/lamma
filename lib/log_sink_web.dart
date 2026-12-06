/// TEST-only mirror of the error log into a plain browser key, so a build made
/// with --dart-define=LOG_MIRROR=1 can be diagnosed without signing in first.
/// Normal builds never call this.
library;

import 'dart:html' as html;

void mirrorLog(String text) {
  try {
    html.window.localStorage['lamma_log_mirror'] = text;
  } catch (_) {
    // Storage full or blocked: the real log is still in the platform store.
  }
}
