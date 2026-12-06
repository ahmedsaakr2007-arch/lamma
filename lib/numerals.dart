import 'package:flutter/widgets.dart';

const _arabicIndic = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];

/// Interface numerals follow the theme tokens: Arabic-Indic in the Arabic UI,
/// Latin in English. Times, counts, badges and dates all go through here so a
/// screen can never show Latin digits next to Arabic-Indic ones.
///
/// Phone numbers and links stay Latin: they are handled by [lamLatin], which is
/// the same function with the conversion turned off, so the call site says out
/// loud which one it means.
String lamDigits(String input, BuildContext context) =>
    lamDigitsFor(input, arabic: Localizations.localeOf(context).languageCode == 'ar');

/// Same conversion for callers that already know the language and have no
/// BuildContext, such as the string table's counting words.
String lamDigitsFor(String input, {required bool arabic}) {
  if (!arabic) return input;
  return input.replaceAllMapped(RegExp(r'[0-9]'), (m) => _arabicIndic[int.parse(m[0]!)]);
}

/// For phone numbers, links, codes and anything a person copies or dials.
String lamLatin(String input) => input;
