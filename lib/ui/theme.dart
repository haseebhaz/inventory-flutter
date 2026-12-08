// Business-app look in the style of Vyapar: deep blue, red for the main action of a screen,
// light blue-grey background, white rounded cards.
import 'package:flutter/material.dart';

class Brand {
  static const blue = Color(0xFF1E5BD8);
  static const blueDark = Color(0xFF1647B0);
  static const blueTint = Color(0xFFE6EEFC);
  static const navy = Color(0xFF12224A);
  static const navy2 = Color(0xFF1C3166);
  static const text = Color(0xFF1B2236);
  static const muted = Color(0xFF5B6475);
  static const border = Color(0xFFDCE3EE);
  static const bg = Color(0xFFEEF2F8);
  /// main action of a screen (Validate issue, Submit, Print)
  static const cta = Color(0xFFE11D3F);
  // status colours (same meaning as the Windows app)
  static const green = Color(0xFFD9F2D9);
  static const yellow = Color(0xFFFFF3C4);
  static const orange = Color(0xFFFFD9B3);
  static const grey = Color(0xFFEEEEEE);
  static const newBlue = Color(0xFFCFE3FF);
  static const red = Color(0xFFB00000);
}

/// Red pill button for the main action of a screen (Vyapar style).
ButtonStyle ctaStyle() => FilledButton.styleFrom(
    backgroundColor: Brand.cta, foregroundColor: Colors.white, shape: const StadiumBorder(),
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14), textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15));

ThemeData appTheme() {
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(seedColor: Brand.blue, primary: Brand.blue, surface: Colors.white),
    scaffoldBackgroundColor: Brand.bg,
    fontFamily: 'Segoe UI',
  );
  return base.copyWith(
    appBarTheme: const AppBarTheme(backgroundColor: Colors.white, foregroundColor: Brand.text, elevation: 0,
        surfaceTintColor: Colors.white, titleTextStyle: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: Brand.text)),
    cardTheme: const CardThemeData(color: Colors.white, elevation: 0, margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(side: BorderSide(color: Brand.border), borderRadius: BorderRadius.all(Radius.circular(12)))),
    inputDecorationTheme: const InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(8)), borderSide: BorderSide(color: Color(0xFFCCD2DC))),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(8)), borderSide: BorderSide(color: Color(0xFFCCD2DC))),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(8)), borderSide: BorderSide(color: Brand.blue, width: 1.5)),
    ),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(backgroundColor: Brand.blue, foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(foregroundColor: Brand.text, side: const BorderSide(color: Color(0xFFCCD2DC)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14))),
    dividerTheme: const DividerThemeData(color: Brand.border, space: 1),
    navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.white,
        indicatorColor: Brand.blueTint,
        surfaceTintColor: Colors.white,
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(color: s.contains(WidgetState.selected) ? Brand.blue : Brand.muted)),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
            fontSize: 12, color: s.contains(WidgetState.selected) ? Brand.blue : Brand.muted,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.normal))),
    tabBarTheme: const TabBarThemeData(labelColor: Brand.blueDark, unselectedLabelColor: Brand.muted, indicatorColor: Brand.blue),
  );
}
