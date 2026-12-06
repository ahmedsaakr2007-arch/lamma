import 'package:flutter/material.dart';

/// Three colour boards, each with a light and a dark side. The whole app takes
/// its colours from here, so swapping the board is a skin change and nothing
/// else moves.

class Palette {
  const Palette({
    required this.id,
    required this.nameKey,
    required this.seed,
    required this.accent,
    required this.accentInk,
    required this.lightBackground,
    required this.lightSurface,
    required this.lightMine,
    required this.lightTheirs,
    required this.darkBackground,
    required this.darkSurface,
    required this.darkMine,
    required this.darkTheirs,
  });

  final String id;
  final String nameKey;
  final Color seed;
  final Color accent;

  /// A darker tone of [accent] for text and icons on light surfaces. The bright
  /// accent is a fill colour only: it reaches about 2:1 against white, which is
  /// fine behind something, not as something to read.
  final Color accentInk;

  /// What goes on top of an accent fill.
  Color get onAccent => const Color(0xDD000000);

  final Color lightBackground;
  final Color lightSurface;
  final Color lightMine;
  final Color lightTheirs;
  final Color darkBackground;
  final Color darkSurface;
  final Color darkMine;
  final Color darkTheirs;

  Color bubbleMine(Brightness b) => b == Brightness.light ? lightMine : darkMine;
  Color bubbleTheirs(Brightness b) => b == Brightness.light ? lightTheirs : darkTheirs;
  Color background(Brightness b) => b == Brightness.light ? lightBackground : darkBackground;
  Color surface(Brightness b) => b == Brightness.light ? lightSurface : darkSurface;
}

const palettes = <Palette>[
  Palette(
    id: 'a',
    nameKey: 'paletteA',
    seed: Color(0xFF0E7490),
    accent: Color(0xFFF59E0B),
    accentInk: Color(0xFF92400E),
    lightBackground: Color(0xFFEFF7F8),
    lightSurface: Color(0xFFFFFFFF),
    lightMine: Color(0xFF0E7490),
    lightTheirs: Color(0xFFFFFFFF),
    darkBackground: Color(0xFF0C1416),
    darkSurface: Color(0xFF152326),
    darkMine: Color(0xFF12798F),
    darkTheirs: Color(0xFF1D3034),
  ),
  Palette(
    id: 'b',
    nameKey: 'paletteB',
    seed: Color(0xFF9D174D),
    accent: Color(0xFFFB923C),
    accentInk: Color(0xFF9A3412),
    lightBackground: Color(0xFFFDF4F6),
    lightSurface: Color(0xFFFFFFFF),
    lightMine: Color(0xFF9D174D),
    lightTheirs: Color(0xFFFFFFFF),
    darkBackground: Color(0xFF160D11),
    darkSurface: Color(0xFF26161C),
    darkMine: Color(0xFFA8215A),
    darkTheirs: Color(0xFF2E1B22),
  ),
  Palette(
    id: 'c',
    nameKey: 'paletteC',
    seed: Color(0xFF5B21B6),
    accent: Color(0xFF84CC16),
    accentInk: Color(0xFF3F6212),
    lightBackground: Color(0xFFF6F4FD),
    lightSurface: Color(0xFFFFFFFF),
    lightMine: Color(0xFF5B21B6),
    lightTheirs: Color(0xFFFFFFFF),
    darkBackground: Color(0xFF100E18),
    darkSurface: Color(0xFF1B1826),
    darkMine: Color(0xFF6633C9),
    darkTheirs: Color(0xFF241F33),
  ),
];

Palette paletteById(String id) => palettes.firstWhere((p) => p.id == id, orElse: () => palettes.first);

ThemeData buildTheme(Palette palette, Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: palette.seed,
    brightness: brightness,
    secondary: palette.accent,
    surface: palette.surface(brightness),
  ).copyWith(
    // Keep the real board colour as the primary, so filled buttons and the send
    // button are the strong berry/teal/violet and not a washed-out tint of it.
    primary: brightness == Brightness.light ? palette.seed : palette.bubbleMine(brightness),
    onPrimary: Colors.white,
    secondary: palette.accent,
    onSecondary: const Color(0xDD000000),
  );
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: palette.background(brightness),
    fontFamily: 'NotoArabic',
  );
  return base.copyWith(
    appBarTheme: AppBarTheme(
      backgroundColor: palette.seed,
      foregroundColor: Colors.white,
      elevation: 0,
      centerTitle: false,
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: palette.accent,
      foregroundColor: Colors.black87,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.surface(brightness),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
    ),
    listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 6)),
  );
}
