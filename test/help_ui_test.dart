import 'dart:convert';
import 'dart:io';

// The app imports package:flutter/material.dart, and this test hosts the app's
// own MaterialApp so the screen is pumped in its real theme and locale, so it
// imports the same library and suppresses the same deprecation info the app
// suppresses. That keeps the analyzer at the 28 info lints the tree came with.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthClientOptions, SupabaseClient;

import 'package:lamma/api.dart';
import 'package:lamma/help_ui.dart';
import 'package:lamma/i18n.dart';
import 'package:lamma/main.dart' show AppScope, AppState, SettingsScreen;
import 'package:lamma/numerals.dart';
import 'package:lamma/theme.dart';

/// Every key the help screen adds, pinned. A key deleted from both maps would
/// otherwise just make the scan below find one key fewer.
const _helpKeys = <String>[
  'helpTitle',
  'helpSettings',
  'helpChatsTitle',
  'helpChats1',
  'helpChats2',
  'helpChats3',
  'helpGamesTitle',
  'helpGames1',
  'helpGames2',
  'helpGames3',
  'helpPrivacyTitle',
  'helpPrivacy1',
  'helpPrivacy2',
  'helpPrivacy3',
  'helpPrivacy4',
  'helpAccessTitle',
  'helpAccess1',
  'helpAccess2',
  'helpAccess3',
];

/// What HelpBody draws, in order: every key except the page title and the
/// settings row, which belong to HelpScreen and to the settings list.
const _bodyKeys = <String>[
  'helpChatsTitle',
  'helpChats1',
  'helpChats2',
  'helpChats3',
  'helpGamesTitle',
  'helpGames1',
  'helpGames2',
  'helpGames3',
  'helpPrivacyTitle',
  'helpPrivacy1',
  'helpPrivacy2',
  'helpPrivacy3',
  'helpPrivacy4',
  'helpAccessTitle',
  'helpAccess1',
  'helpAccess2',
  'helpAccess3',
];

/// The four headings, in the order the brief fixes.
const _sectionTitles = <String>[
  'helpChatsTitle',
  'helpGamesTitle',
  'helpPrivacyTitle',
  'helpAccessTitle',
];

/// The privacy paragraphs, named so a failure says which fact went missing.
const _privacyKeys = <String>['helpPrivacy1', 'helpPrivacy2', 'helpPrivacy3', 'helpPrivacy4'];

const _phone = Size(390, 844);

/// The goldens are pixel comparisons made on Linux with Flutter 3.50.2. Off
/// Linux they are skipped rather than failing a build on a different engine:
/// the CI job that runs them belongs on Linux, pinned to that Flutter version.
final bool _skipGoldens = !Platform.isLinux;

/// Tall enough to hold all four sections in either language, for the
/// full-length goldens. English prose runs longer than Arabic, and 2600 cut the
/// last paragraph off mid-sentence (a scroll view never overflows, so nothing
/// failed), so the height is 3000: both languages end with clean space and the
/// pair stays the same size. Checked by eye and by the ink measurement below.
const _fullLength = Size(390, 3000);

/// Reads the help strings out of the two maps in lib/i18n.dart. Both maps are
/// private to that file, so this reads its source: that way a key added to one
/// language only is caught here, without asking i18n.dart to expose anything.
/// The value pattern allows backslash escapes, so a later "don't" is read whole.
Map<String, String> _helpStrings(String source, String from, String to) {
  final start = source.indexOf(from);
  expect(start, greaterThan(-1), reason: 'lib/i18n.dart no longer has $from');
  final end = source.indexOf(to, start);
  expect(end, greaterThan(start), reason: 'lib/i18n.dart no longer has $to after $from');
  final block = source.substring(start, end);
  final pattern = RegExp(r"'(help[A-Za-z0-9]*)':\s*'((?:\\.|[^'\\])*)'");
  return {
    for (final match in pattern.allMatches(block))
      match[1]!: match[2]!.replaceAll(r"\'", "'"),
  };
}

Set<String> _placeholders(String text) =>
    {for (final match in RegExp(r'\{([A-Za-z0-9_]+)\}').allMatches(text)) match[1]!};

/// The app's real light tokens, read from the same file the app loads.
Future<LamTokens> _lightTokens() async {
  final raw = await File(ThemeTokens.assetPath).readAsString();
  final tokens = ThemeTokens.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  return tokens.light;
}

/// A golden without the app's fonts would be a picture of empty boxes, so the
/// two Arabic families are loaded from the bundled files first.
Future<void> _loadFonts() async {
  const families = <String, List<String>>{
    'Noto Sans Arabic': ['NotoSansArabic-Regular.ttf', 'NotoSansArabic-Bold.ttf'],
    'Noto Kufi Arabic': ['NotoKufiArabic-400.ttf', 'NotoKufiArabic-700.ttf', 'NotoKufiArabic-900.ttf'],
  };
  for (final entry in families.entries) {
    final loader = FontLoader(entry.key);
    for (final name in entry.value) {
      final bytes = await File('assets/fonts/$name').readAsBytes();
      loader.addFont(Future<ByteData>.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }
}

/// The app's theme for [tokens], with one test-only addition: the bundled Sans
/// family has no Latin letters, so on a phone the engine draws English in the
/// system font. A test machine has no system font, so the app's Kufi family,
/// which does carry Latin, is set as the fallback here. Without it the English
/// goldens would be pictures of empty boxes.
ThemeData _theme(LamTokens tokens) {
  final base = buildTheme(tokens);
  return base.copyWith(textTheme: base.textTheme.apply(fontFamilyFallback: const ['Noto Kufi Arabic']));
}

/// An app state with no server behind it: nothing here reads the network, and
/// the client is built without its token-refresh timer so the test ends clean.
AppState _appState() {
  final client = SupabaseClient(
    'http://localhost:54321',
    'not-a-real-key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
  );
  return AppState(LammaApi(client));
}

/// Pumps a screen the way main.dart hosts it: inside AppScope, inside the app's
/// MaterialApp, with the same locale, delegates and theme. The direction of the
/// screen therefore comes from the app's own configuration, not from the test.
Future<void> _pump(
  WidgetTester tester, {
  required Widget home,
  required Strings strings,
  required LamTokens tokens,
  required Size size,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      // The language comes from the app's own state, not from the locale: set
      // it, so the screen and the direction both follow the app.
      state: _appState()..arabic = strings.isArabic,
      child: MaterialApp(
        locale: Locale(strings.locale),
        supportedLocales: const [Locale('ar'), Locale('en')],
        // The app passes these same three delegates (lib/main.dart:246). Their
        // deprecation is already counted there, and suppressed here so the test
        // does not add a second copy of the same info.
        localizationsDelegates: const [
          // ignore: deprecated_member_use
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          // ignore: deprecated_member_use
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: _theme(tokens),
        home: home,
      ),
    ),
  );
}

/// The text HelpBody puts on the screen for [key]. The privacy phrase paragraph
/// is the one string with a placeholder, and it takes the shortest phrase
/// length in the digits the interface uses.
String _drawn(Strings strings, String key) {
  final raw = strings(key);
  if (_placeholders(raw).isEmpty) return raw;
  return strings(key, {'n': lamDigitsFor('10', arabic: strings.isArabic)});
}

/// What the screen is checked for before a golden is captured, and on its own
/// in the render test: the title is in the app bar, the four headings are there
/// as text (not as key names), every paragraph HelpBody draws is on the screen,
/// the page runs in the language's own direction, no placeholder is left over,
/// and nothing overflowed.
void _expectHelpScreen(WidgetTester tester, Strings strings) {
  for (final key in _sectionTitles) {
    final heading = strings(key);
    expect(heading, isNot(key), reason: '$key is missing from the ${strings.locale} map');
    expect(find.text(heading), findsOneWidget, reason: '$key in ${strings.locale}');
  }
  expect(find.widgetWithText(AppBar, strings('helpTitle')), findsOneWidget,
      reason: 'the page title in ${strings.locale}');
  for (final key in _bodyKeys) {
    expect(strings(key), isNot(key), reason: '$key is missing from the ${strings.locale} map');
    expect(find.text(_drawn(strings, key)), findsOneWidget, reason: '$key is not drawn in ${strings.locale}');
  }
  for (final key in _privacyKeys) {
    expect(find.text(_drawn(strings, key)), findsOneWidget, reason: 'privacy fact $key is not on the screen');
  }
  expect(
    Directionality.of(tester.element(find.byType(HelpBody))),
    strings.isArabic ? TextDirection.rtl : TextDirection.ltr,
    reason: 'direction in ${strings.locale}',
  );
  for (final text in tester.widgetList<Text>(find.byType(Text))) {
    final shown = text.textSpan?.toPlainText() ?? text.data ?? '';
    expect(shown, isNot(contains('{')), reason: 'a placeholder reached the screen in ${strings.locale}');
  }
  expect(tester.takeException(), isNull, reason: 'the screen overflowed in ${strings.locale}');
}

void main() {
  // Loaded once, outside the fake-async zone a widget test runs in: real file
  // I/O never completes inside that zone.
  late LamTokens tokens;

  setUpAll(() async {
    await _loadFonts();
    tokens = await _lightTokens();
  });

  test('every help key is in both languages, with its placeholders filled', () {
    final source = File('lib/i18n.dart').readAsStringSync();
    final arabic = _helpStrings(source, 'static const _ar', 'static const _en');
    final english = _helpStrings(source, 'static const _en', '  String get locale');

    expect(arabic.keys.toSet(), _helpKeys.toSet(), reason: 'the Arabic map does not hold exactly the help keys');
    expect(english.keys.toSet(), _helpKeys.toSet(), reason: 'the English map does not hold exactly the help keys');

    for (final key in _helpKeys) {
      expect(arabic[key], isNotEmpty, reason: '$key is empty in Arabic');
      expect(english[key], isNotEmpty, reason: '$key is empty in English');
      expect(_placeholders(arabic[key]!), _placeholders(english[key]!),
          reason: '$key carries different placeholders in the two languages');
    }

    // A key that reached one map only would come back as its own name, and a
    // placeholder with no argument would stay in the text.
    for (final key in _helpKeys) {
      for (final isArabic in [true, false]) {
        final strings = Strings(isArabic);
        final text = strings(key);
        expect(text, isNot(key), reason: '$key is missing from the ${isArabic ? 'Arabic' : 'English'} map');
        final values = {for (final name in _placeholders(text)) name: 'x'};
        expect(_placeholders(strings(key, values)), isEmpty,
            reason: '$key keeps a placeholder that has no matching argument');
      }
    }
  });

  testWidgets('HelpScreen shows the four sections in Arabic and in English at 390x844', (tester) async {
    for (final isArabic in [true, false]) {
      final strings = Strings(isArabic);
      await _pump(tester, home: const HelpScreen(), strings: strings, tokens: tokens, size: _phone);
      expect(find.byType(Scrollable), findsOneWidget, reason: 'the screen must scroll');
      _expectHelpScreen(tester, strings);
    }
  });

  testWidgets('the settings row opens the help screen', (tester) async {
    for (final isArabic in [true, false]) {
      final strings = Strings(isArabic);
      await _pump(tester, home: const SettingsScreen(), strings: strings, tokens: tokens, size: _phone);

      final row = find.text(strings('helpSettings'));
      if (row.evaluate().isEmpty) {
        await tester.scrollUntilVisible(row, 300, scrollable: find.byType(Scrollable).first);
      }
      expect(row, findsOneWidget, reason: 'the settings row is missing in ${strings.locale}');

      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byType(HelpScreen), findsOneWidget, reason: 'the row did not open the help screen in ${strings.locale}');
      _expectHelpScreen(tester, strings);
    }
  });

  testWidgets('golden: help screen in Arabic', skip: _skipGoldens, (tester) async {
    const strings = Strings(true);
    await _pump(tester, home: const HelpScreen(), strings: strings, tokens: tokens, size: _phone);
    _expectHelpScreen(tester, strings);
    await expectLater(find.byType(HelpScreen), matchesGoldenFile('goldens/help_ar.png'));
  });

  // Layout-only, on purpose. The app ships no Latin font: Noto Sans Arabic has
  // no Latin letters, so on a phone the system font draws English. A test
  // machine has no system font, so the Latin here is the app's heading family,
  // Noto Kufi Arabic. This image therefore checks layout, wording and direction;
  // it does not check the typeface an English screen uses on a device.
  testWidgets(
      'golden: help screen in English (layout, wording and direction only: the Latin typeface is the heading family, not the phone font)',
      skip: _skipGoldens, (tester) async {
    const strings = Strings(false);
    await _pump(tester, home: const HelpScreen(), strings: strings, tokens: tokens, size: _phone);
    _expectHelpScreen(tester, strings);
    await expectLater(find.byType(HelpScreen), matchesGoldenFile('goldens/help_en.png'));
  });

  // The 390x844 pair stops at the fold, so these two carry all four sections,
  // privacy included, in one image.
  testWidgets('golden: help screen in Arabic, full length', skip: _skipGoldens, (tester) async {
    const strings = Strings(true);
    await _pump(tester, home: const HelpScreen(), strings: strings, tokens: tokens, size: _fullLength);
    _expectHelpScreen(tester, strings);
    await expectLater(find.byType(HelpScreen), matchesGoldenFile('goldens/help_ar_full.png'));
  });

  testWidgets(
      'golden: help screen in English, full length (layout, wording and direction only: the Latin typeface is the heading family, not the phone font)',
      skip: _skipGoldens, (tester) async {
    const strings = Strings(false);
    await _pump(tester, home: const HelpScreen(), strings: strings, tokens: tokens, size: _fullLength);
    _expectHelpScreen(tester, strings);
    await expectLater(find.byType(HelpScreen), matchesGoldenFile('goldens/help_en_full.png'));
  });
}
