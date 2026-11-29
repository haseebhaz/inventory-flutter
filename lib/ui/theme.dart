// Clean business-app look (Zoho Books-like on PC, card style on phones).
import 'package:flutter/material.dart';

class Brand {
  static const blue = Color(0xFF408DFB);
  static const blueDark = Color(0xFF2F74DE);
  static const navy = Color(0xFF1F2433);
  static const navy2 = Color(0xFF2A3043);
  static const text = Color(0xFF21263C);
  static const muted = Color(0xFF6B7385);
  static const border = Color(0xFFDFE3EA);
  static const bg = Color(0xFFF6F7FB);
  // status colours (same meaning as the Windows app)
  static const green = Color(0xFFD9F2D9);
  static const yellow = Color(0xFFFFF3C4);
  static const orange = Color(0xFFFFD9B3);
  static const grey = Color(0xFFEEEEEE);
  static const newBlue = Color(0xFFCFE3FF);
  static const red = Color(0xFFB00000);
}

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
        shape: RoundedRectangleBorder(side: BorderSide(color: Brand.border), borderRadius: BorderRadius.all(Radius.circular(8)))),
    inputDecorationTheme: const InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: Colors.white,
      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      border: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFFCCD2DC))),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: Color(0xFFCCD2DC))),
      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: Brand.blue)),
    ),
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(backgroundColor: Brand.blue, foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(foregroundColor: Brand.text, side: const BorderSide(color: Color(0xFFCCD2DC)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14))),
    dividerTheme: const DividerThemeData(color: Brand.border, space: 1),
    tabBarTheme: const TabBarThemeData(labelColor: Brand.blueDark, unselectedLabelColor: Brand.muted, indicatorColor: Brand.blue),
  );
}
