import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

/// Build number of this app. Keep it equal to the number after "+" in
/// pubspec.yaml (a test checks that) and raise both for every release.
const int appBuild = 2;

/// The site that hosts the APK and version.json.
const String siteUrl = 'https://lamma-chat-3ny.pages.dev';

class UpdateInfo {
  const UpdateInfo(this.build, this.url);
  final int build;
  final String url;
}

/// Asks the site for the newest build. Returns null when this app is current,
/// when it runs in a browser (the page itself is always the newest), or when
/// the check cannot be done (offline, bad answer). Never throws.
Future<UpdateInfo?> checkForUpdate({http.Client? client, bool? web, String? site}) async {
  if (web ?? kIsWeb) return null;
  final base = site ?? siteUrl;
  final c = client ?? http.Client();
  try {
    final res = await c.get(Uri.parse('$base/version.json?t=${DateTime.now().millisecondsSinceEpoch}')).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    if (data is! Map) return null;
    final latest = int.tryParse('${data['build_number']}');
    if (latest == null || latest <= appBuild) return null;
    return UpdateInfo(latest, '$base/Lamma.apk');
  } catch (_) {
    return null;
  } finally {
    if (client == null) c.close();
  }
}
