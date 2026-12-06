import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

/// The app's colours and type, taken from assets/theme/lamma-theme-tokens.json.
///
/// That file is the single source: no widget carries a colour of its own, and
/// the eight roles plus the component tokens below are the whole vocabulary.
/// A ninth colour is a design decision, not a widget-local hex.

/// One theme's values, reachable from any widget with `LamTokens.of(context)`.
@immutable
class LamTokens extends ThemeExtension<LamTokens> {

  /// Foreground emphasis: the accent in dark, primary in light. primary is a
  /// fill colour (6C1A2C on 170E13 measures 1.6:1), so anything drawn *on* the
  /// background uses this instead, and no widget decides it for itself.
  Color get emphasis => brightness == Brightness.dark ? accent : primary;
  const LamTokens({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.primary,
    required this.accent,
    required this.text,
    required this.muted,
    required this.danger,
    required this.success,
    required this.divider,
    required this.outgoingBubble,
    required this.avatarSurface,
    required this.onPrimary,
    required this.onAccent,
    required this.fieldFill,
    required this.fieldBorder,
    required this.fieldBorderWidth,
    required this.brandFamily,
    required this.bodyFamily,
    required this.brandSize,
    required this.headingSize,
    required this.listTitleSize,
    required this.bodySize,
    required this.buttonSize,
    required this.captionSize,
    required this.lineHeightRatio,
  });

  final Brightness brightness;
  final Color background;
  final Color surface;
  final Color primary;
  final Color accent;
  final Color text;
  final Color muted;
  final Color danger;
  final Color success;
  final Color divider;
  final Color outgoingBubble;
  final Color avatarSurface;
  final Color onPrimary;
  final Color onAccent;
  final Color fieldFill;
  final Color fieldBorder;
  final double fieldBorderWidth;
  final String brandFamily;
  final String bodyFamily;
  final double brandSize;
  final double headingSize;
  final double listTitleSize;
  final double bodySize;
  final double buttonSize;
  final double captionSize;
  final double lineHeightRatio;

  static LamTokens of(BuildContext context) {
    final t = Theme.of(context).extension<LamTokens>();
    if (t == null) {
      throw StateError('LamTokens missing from the theme: the app was not built with theme tokens');
    }
    return t;
  }

  @override
  LamTokens copyWith({Brightness? brightness}) => this;

  @override
  LamTokens lerp(ThemeExtension<LamTokens>? other, double t) {
    if (other is! LamTokens) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    double d(double a, double b) => a + (b - a) * t;
    return LamTokens(
      brightness: t < 0.5 ? brightness : other.brightness,
      background: c(background, other.background),
      surface: c(surface, other.surface),
      primary: c(primary, other.primary),
      accent: c(accent, other.accent),
      text: c(text, other.text),
      muted: c(muted, other.muted),
      danger: c(danger, other.danger),
      success: c(success, other.success),
      divider: c(divider, other.divider),
      outgoingBubble: c(outgoingBubble, other.outgoingBubble),
      avatarSurface: c(avatarSurface, other.avatarSurface),
      onPrimary: c(onPrimary, other.onPrimary),
      onAccent: c(onAccent, other.onAccent),
      fieldFill: c(fieldFill, other.fieldFill),
      fieldBorder: c(fieldBorder, other.fieldBorder),
      fieldBorderWidth: d(fieldBorderWidth, other.fieldBorderWidth),
      brandFamily: t < 0.5 ? brandFamily : other.brandFamily,
      bodyFamily: t < 0.5 ? bodyFamily : other.bodyFamily,
      brandSize: d(brandSize, other.brandSize),
      headingSize: d(headingSize, other.headingSize),
      listTitleSize: d(listTitleSize, other.listTitleSize),
      bodySize: d(bodySize, other.bodySize),
      buttonSize: d(buttonSize, other.buttonSize),
      captionSize: d(captionSize, other.captionSize),
      lineHeightRatio: d(lineHeightRatio, other.lineHeightRatio),
    );
  }
}

/// Both themes, loaded once before the first frame.
class ThemeTokens {
  const ThemeTokens({required this.dark, required this.light});

  final LamTokens dark;
  final LamTokens light;

  static const assetPath = 'assets/theme/lamma-theme-tokens.json';

  /// Reads the token file. Throws with a message naming the file when it is
  /// missing or does not parse: a silent fallback to some default palette would
  /// look deliberate, and a wrong theme nobody notices is worse than a loud
  /// failure.
  static Future<ThemeTokens> load() async {
    final String raw;
    try {
      raw = await rootBundle.loadString(assetPath);
    } catch (e) {
      throw StateError('theme tokens missing: $assetPath could not be read ($e)');
    }
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(raw) as Map<String, dynamic>;
    } catch (e) {
      throw StateError('theme tokens broken: $assetPath is not valid JSON ($e)');
    }
    return ThemeTokens.fromJson(json);
  }

  factory ThemeTokens.fromJson(Map<String, dynamic> json) {
    final themes = json['themes'] as Map<String, dynamic>?;
    final components = json['componentTokens'] as Map<String, dynamic>?;
    final type = json['typography'] as Map<String, dynamic>?;
    final scale = type?['scale'] as Map<String, dynamic>?;
    if (themes == null || components == null || scale == null) {
      throw StateError('theme tokens broken: themes, componentTokens and typography.scale are required');
    }
    double size(String role) => ((scale[role] as Map<String, dynamic>?)?['fontSizeSp'] as num?)?.toDouble() ?? 16;
    String family(String role) => ((scale[role] as Map<String, dynamic>?)?['fontFamily'] as String?) ?? 'Noto Sans Arabic';

    LamTokens one(String name, Brightness brightness) {
      final t = themes[name] as Map<String, dynamic>?;
      final c = components[name] as Map<String, dynamic>?;
      if (t == null || c == null) throw StateError('theme tokens broken: $name is missing from themes or componentTokens');
      Color col(Map<String, dynamic> m, String key) {
        final v = m[key] as String?;
        if (v == null) throw StateError('theme tokens broken: $name.$key is missing');
        final hex = v.replaceFirst('#', '');
        if (hex.length != 6) throw StateError('theme tokens broken: $name.$key is not a 6-digit hex ($v)');
        return Color(0xFF000000 | int.parse(hex, radix: 16));
      }

      return LamTokens(
        brightness: brightness,
        background: col(t, 'background'),
        surface: col(t, 'surface'),
        primary: col(t, 'primary'),
        accent: col(t, 'accent'),
        text: col(t, 'text'),
        muted: col(t, 'muted'),
        danger: col(t, 'danger'),
        success: col(t, 'success'),
        divider: col(c, 'divider'),
        outgoingBubble: col(c, 'outgoingBubble'),
        avatarSurface: col(c, 'avatarSurface'),
        onPrimary: col(c, 'onPrimary'),
        onAccent: col(c, 'onAccent'),
        fieldFill: col(c, 'fieldFill'),
        fieldBorder: col(c, 'fieldBorder'),
        fieldBorderWidth: ((c['fieldBorderWidth'] as num?) ?? 1).toDouble(),
        brandFamily: family('brand'),
        bodyFamily: family('body'),
        brandSize: size('brand'),
        headingSize: size('heading'),
        listTitleSize: size('listTitle'),
        bodySize: size('body'),
        buttonSize: size('button'),
        captionSize: size('caption'),
        lineHeightRatio: ((type?['arabicBodyLineHeightRatio'] as num?) ?? 1.75).toDouble(),
      );
    }

    return ThemeTokens(dark: one('dark', Brightness.dark), light: one('light', Brightness.light));
  }
}

/// The Material theme for one set of tokens.
ThemeData buildTheme(LamTokens t) {
  final scheme = ColorScheme(
    brightness: t.brightness,
    primary: t.primary,
    onPrimary: t.onPrimary,
    secondary: t.accent,
    onSecondary: t.onAccent,
    error: t.danger,
    onError: t.onPrimary,
    surface: t.surface,
    onSurface: t.text,
    // Material derives these from nowhere useful if they are left out, which is
    // how unselected labels ended up on a default grey instead of the token.
    onSurfaceVariant: t.muted,
    outline: t.divider,
    outlineVariant: t.divider,
    surfaceContainerHighest: t.surface,
  );

  TextStyle style(String family, double size, FontWeight weight) =>
      TextStyle(fontFamily: family, fontSize: size, fontWeight: weight, height: t.lineHeightRatio, color: t.text);

  final textTheme = TextTheme(
    displaySmall: style(t.brandFamily, t.brandSize, FontWeight.w900),
    titleLarge: style(t.brandFamily, t.headingSize, FontWeight.w700),
    titleMedium: style(t.bodyFamily, t.listTitleSize, FontWeight.w600),
    bodyLarge: style(t.bodyFamily, t.bodySize, FontWeight.w400),
    bodySmall: style(t.bodyFamily, t.captionSize, FontWeight.w400),
    labelLarge: style(t.bodyFamily, t.buttonSize, FontWeight.w600),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: t.brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: t.background,
    canvasColor: t.background,
    dividerColor: t.divider,
    fontFamily: t.bodyFamily,
    textTheme: textTheme,
    extensions: [t],
    appBarTheme: AppBarTheme(
      backgroundColor: t.surface,
      foregroundColor: t.text,
      elevation: 0,
      centerTitle: false,
    ),
    dialogTheme: DialogThemeData(backgroundColor: t.surface),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: t.surface),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: t.primary,
      foregroundColor: t.onPrimary,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: t.fieldFill,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: t.fieldBorder, width: t.fieldBorderWidth),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: t.fieldBorder, width: t.fieldBorderWidth),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: t.accent, width: t.fieldBorderWidth),
      ),
      // The floating label is a foreground, so it takes the emphasis token and
      // never primary: M3's default is primary, which is a fill colour and
      // measures 1.64:1 on the dark surface (the same defect as the outlined
      // button one layer down). Its background is the field fill so the border
      // line cannot run through the glyphs at large text scales, where the
      // label grows but the notch does not.
      labelStyle: TextStyle(color: t.muted),
      floatingLabelStyle: TextStyle(color: t.accent, backgroundColor: t.fieldFill),
      hintStyle: TextStyle(color: t.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: t.primary,
        foregroundColor: t.onPrimary,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: TextStyle(fontFamily: t.bodyFamily, fontSize: t.buttonSize, fontWeight: FontWeight.w600),
      ),
    ),
    // An enabled outlined button was reading as disabled: the default outline
    // is the divider colour and the label the muted one. Enabled takes the
    // emphasis token for label and border, never primary: primary is a fill
    // colour and measures 1.64:1 on the dark background. Measured after this
    // change: label 7.81:1 dark / 5.05:1 light, border (emphasis at 0.75)
    // 4.86:1 / 3.14:1. Disabled keeps muted at 0.8 and the divider border so it
    // still reads quieter than enabled without disappearing.
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? t.muted.withValues(alpha: 0.8) : t.emphasis,
        ),
        side: WidgetStateProperty.resolveWith(
          (s) => BorderSide(
            color: s.contains(WidgetState.disabled) ? t.divider : t.emphasis.withValues(alpha: 0.75),
            width: 1.4,
          ),
        ),
        textStyle: WidgetStatePropertyAll(
          TextStyle(fontFamily: t.bodyFamily, fontSize: t.buttonSize, fontWeight: FontWeight.w600),
        ),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
        minimumSize: const WidgetStatePropertyAll(Size.fromHeight(48)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: t.muted)),
    listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 6)),
  );
}
