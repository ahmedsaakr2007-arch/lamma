// The in-app help screen: four sections in plain words, in the language the
// app is running in (Arabic first, English second).
//
// HelpScreen is the page the app pushes. It reads the strings and the theme
// tokens from the widgets above it. HelpBody takes both as arguments and
// touches nothing else: no AppScope, no network, no storage, so a test can
// pump it without a backend.
//
// The rest of the app imports package:flutter/material.dart, and material_ui is
// a separate implementation: its Theme and MaterialLocalizations are not the
// ones this app's MaterialApp provides, so a widget built from it would lose
// the theme and the Arabic direction. This file therefore imports the library
// the app itself uses.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'i18n.dart';
import 'main.dart' show AppScope;
import 'numerals.dart';
import 'theme.dart';

/// The page the settings list pushes.
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final strings = AppScope.of(context).strings;
    final tokens = LamTokens.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings('helpTitle'))),
      body: SafeArea(child: HelpBody(strings: strings, tokens: tokens)),
    );
  }
}

/// The help text itself. Pure: everything it draws comes from [strings] and
/// [tokens], so it renders the same in a test as in the app.
class HelpBody extends StatelessWidget {
  const HelpBody({super.key, required this.strings, required this.tokens});

  final Strings strings;
  final LamTokens tokens;

  @override
  Widget build(BuildContext context) {
    // The one number on this screen: the shortest protection phrase, in the
    // digits the interface uses.
    final phraseLength = lamDigitsFor('10', arabic: strings.isArabic);
    return SingleChildScrollView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 20, 16, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _section(strings('helpChatsTitle'), [
            strings('helpChats1'),
            strings('helpChats2'),
            strings('helpChats3'),
          ]),
          _rule(),
          _section(strings('helpGamesTitle'), [
            strings('helpGames1'),
            strings('helpGames2'),
            strings('helpGames3'),
          ]),
          _rule(),
          _section(strings('helpPrivacyTitle'), [
            strings('helpPrivacy1'),
            strings('helpPrivacy2'),
            strings('helpPrivacy3'),
            strings('helpPrivacy4', {'n': phraseLength}),
          ]),
          _rule(),
          _section(strings('helpAccessTitle'), [
            strings('helpAccess1'),
            strings('helpAccess2'),
            strings('helpAccess3'),
          ]),
        ],
      ),
    );
  }

  Widget _section(String title, List<String> paragraphs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Marked as a heading so a screen reader announces it as one.
        Semantics(
          header: true,
          child: Text(title, textAlign: TextAlign.start, style: _heading),
        ),
        const SizedBox(height: 8),
        for (final paragraph in paragraphs)
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 10),
            child: Text(paragraph, textAlign: TextAlign.start, style: _body),
          ),
      ],
    );
  }

  Widget _rule() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Container(height: 1, color: tokens.divider),
    );
  }

  TextStyle get _heading => TextStyle(
        fontFamily: tokens.brandFamily,
        fontSize: tokens.headingSize,
        fontWeight: FontWeight.w700,
        height: tokens.lineHeightRatio,
        color: tokens.text,
      );

  TextStyle get _body => TextStyle(
        fontFamily: tokens.bodyFamily,
        fontSize: tokens.bodySize,
        fontWeight: FontWeight.w400,
        height: tokens.lineHeightRatio,
        color: tokens.text,
      );
}
