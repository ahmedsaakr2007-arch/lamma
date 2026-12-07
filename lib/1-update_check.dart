import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

/// Build number of this app. Keep it equal to the number after "+" in
/// pubspec.yaml (a test checks that) and raise both for every release.
const int appBuild = 4;

/// The build number this copy was compiled with. It comes from appBuild above,
/// which a test keeps equal to pubspec's version, so a page that was loaded
/// before a deploy can tell that the site has moved on.
const int buildNumber = int.fromEnvironment('BUILD_NUMBER', defaultValue: appBuild);

/// The site that hosts the APK and version.json.
const String siteUrl = String.fromEnvironment('LAMMA_SITE', defaultValue: 'https://lamma-chat-3ny.pages.dev');

class UpdateInfo {
  const UpdateInfo(this.build, this.url, {this.minBuild});

  final int build;

  /// Oldest build the site still accepts. Below it the app blocks with an
  /// update screen instead of letting a stale client send plain text.
  final int? minBuild;

  /// The APK on a phone; the site itself in a browser, where a reload takes it.
  final String url;
}

/// The site a browser should ask: the one it is already on.
String webBase() {
  try {
    final origin = Uri.base.origin;
    if (origin.isNotEmpty && origin != 'null') return origin;
  } catch (_) {}
  return siteUrl;
}

/// Asks the site for the newest build. Returns null when this copy is current
/// or when the check cannot be done (offline, bad answer). Never throws.
Future<UpdateInfo?> checkForUpdate({http.Client? client, bool? web, String? site}) async {
  final inBrowser = web ?? kIsWeb;
  final base = site ?? (inBrowser ? webBase() : siteUrl);
  final c = client ?? http.Client();
  try {
    final res = await c.get(Uri.parse('$base/version.json?t=${DateTime.now().millisecondsSinceEpoch}')).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    if (data is! Map) return null;
    final latest = int.tryParse('${data['build_number']}');
    final min = int.tryParse('${data['min_build']}');
    if (latest == null || (latest <= buildNumber && (min == null || buildNumber >= min))) return null;
    return UpdateInfo(latest, inBrowser ? base : '$base/Lamma.apk', minBuild: min);
  } catch (_) {
    return null;
  } finally {
    if (client == null) c.close();
  }
}
