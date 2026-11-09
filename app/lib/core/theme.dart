import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'models.dart';

/// NYT-inspired palette.
abstract final class Palette {
  static const ink = Color(0xFF121212);
  static const paper = Color(0xFFFFFFFF);
  static const page = Color(0xFFF7F7F5);
  static const gridLine = Color(0xFF959595);
  static const selected = Color(0xFFFFDA00);
  static const activeWord = Color(0xFFA7D8FF);
  static const clueHighlight = Color(0xFFDCEFFD);
  static const graphite = Color(0xFF7B7B7B);
  static const revealed = Color(0xFF2860D8);
  static const incorrect = Color(0xFFD0021B);
  static const muted = Color(0xFF6B6B6B);
  static const border = Color(0xFFDCDCDC);
  static const accent = Color(0xFF4F85E5);
  static const success = Color(0xFF6AAA64);

  static Color difficulty(Difficulty d) => switch (d) {
        Difficulty.easy => const Color(0xFF6AAA64),
        Difficulty.medium => const Color(0xFF4F85E5),
        Difficulty.hard => const Color(0xFFE08A1E),
        Difficulty.expert => const Color(0xFF8E44AD),
      };
}

abstract final class Fonts {
  /// Serif for headings.
  static TextStyle serif({double? size, FontWeight weight = FontWeight.w700, Color? color}) =>
      GoogleFonts.libreCaslonText(fontSize: size, fontWeight: weight, color: color ?? Palette.ink);

  /// Display serif for big titles.
  static TextStyle display({double? size, Color? color}) =>
      GoogleFonts.playfairDisplay(fontSize: size, fontWeight: FontWeight.w800, color: color ?? Palette.ink);

  /// Sans for clues, labels and grid letters.
  static TextStyle sans({double? size, FontWeight weight = FontWeight.w400, Color? color}) =>
      GoogleFonts.libreFranklin(fontSize: size, fontWeight: weight, color: color ?? Palette.ink);

  /// Handwriting for pencil entries.
  static TextStyle pencil({double? size, Color? color}) =>
      GoogleFonts.caveat(fontSize: size, fontWeight: FontWeight.w600, color: color ?? Palette.graphite);
}

ThemeData buildTheme() {
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: Palette.ink,
      primary: Palette.ink,
      onPrimary: Palette.paper,
      secondary: Palette.accent,
      surface: Palette.paper,
    ),
    scaffoldBackgroundColor: Palette.page,
  );
  final text = GoogleFonts.libreFranklinTextTheme(base.textTheme).copyWith(
    displayLarge: Fonts.display(size: 44),
    displayMedium: Fonts.display(size: 34),
    headlineLarge: Fonts.serif(size: 30),
    headlineMedium: Fonts.serif(size: 24),
    headlineSmall: Fonts.serif(size: 20),
    titleLarge: Fonts.serif(size: 20),
  );
  return base.copyWith(
    textTheme: text,
    appBarTheme: AppBarTheme(
      backgroundColor: Palette.paper,
      foregroundColor: Palette.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: Fonts.serif(size: 22),
      shape: const Border(bottom: BorderSide(color: Palette.border)),
    ),
    cardTheme: CardThemeData(
      color: Palette.paper,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: const BorderSide(color: Palette.border),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Palette.ink,
        foregroundColor: Palette.paper,
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        textStyle: Fonts.sans(size: 15, weight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Palette.ink,
        shape: const StadiumBorder(),
        side: const BorderSide(color: Palette.ink),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        textStyle: Fonts.sans(size: 14, weight: FontWeight.w600),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
      isDense: true,
    ),
    dividerTheme: const DividerThemeData(color: Palette.border, space: 1),
  );
}

String formatDuration(int seconds) {
  final h = seconds ~/ 3600, m = (seconds % 3600) ~/ 60, s = seconds % 60;
  final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0'), ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

class DifficultyBadge extends StatelessWidget {
  const DifficultyBadge(this.difficulty, {super.key, this.locked = false});

  final Difficulty difficulty;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final color = locked ? Palette.muted : Palette.difficulty(difficulty);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (locked) ...[Icon(Icons.lock, size: 11, color: color), const SizedBox(width: 3)],
        Text(difficulty.label, style: Fonts.sans(size: 11, weight: FontWeight.w600, color: color)),
      ]),
    );
  }
}
