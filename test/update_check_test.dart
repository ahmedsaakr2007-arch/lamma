import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lamma/update_check.dart';

void main() {
  test('appBuild equals the build number in pubspec.yaml', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(int.parse(line.split('+').last.trim()), appBuild);
  });

  http.Client answer(int code, String body) => MockClient((_) async => http.Response(body, code));

  test('newer build on the site gives an update with the APK link', () async {
    final r = await checkForUpdate(client: answer(200, '{"build_number":"${appBuild + 1}"}'), web: false, site: 'https://x.test');
    expect(r?.build, appBuild + 1);
    expect(r?.url, 'https://x.test/Lamma.apk');
  });
  test('same or older build gives nothing', () async {
    expect(await checkForUpdate(client: answer(200, '{"build_number":"$appBuild"}'), web: false), isNull);
    expect(await checkForUpdate(client: answer(200, '{"build_number":"1"}'), web: false), isNull);
  });
  test('bad answers and errors give nothing, never throw', () async {
    expect(await checkForUpdate(client: answer(500, 'x'), web: false), isNull);
    expect(await checkForUpdate(client: answer(200, 'not json'), web: false), isNull);
    expect(await checkForUpdate(client: answer(200, '{"build_number":"abc"}'), web: false), isNull);
    expect(await checkForUpdate(client: MockClient((_) async => throw Exception('offline')), web: false), isNull);
  });
  test('a browser asks its own site and gets no APK link', () async {
    final r = await checkForUpdate(client: answer(200, '{"build_number":"${buildNumber + 1}"}'), web: true, site: 'https://x.test');
    expect(r?.build, buildNumber + 1);
    expect(r?.url, 'https://x.test');
  });
}
