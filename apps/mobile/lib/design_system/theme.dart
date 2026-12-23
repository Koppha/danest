import 'package:flutter/material.dart';

/// De Nest brand tokens — navy/blue, card-based, matching the reference
/// prototype's design language.
class DnColors {
  static const navy = Color(0xFF0A1F44);
  static const navyDeep = Color(0xFF071634);
  static const navySoft = Color(0xFF12305C);
  static const blue = Color(0xFF1B6BE3);
  static const blueDark = Color(0xFF1552B5);
  static const blueSoft = Color(0xFFEAF2FE);
  static const green = Color(0xFF16A34A);
  static const greenSoft = Color(0xFFE7F6EC);
  static const amber = Color(0xFFE08A0B);
  static const amberSoft = Color(0xFFFDF3E2);
  static const red = Color(0xFFDC2626);
  static const redSoft = Color(0xFFFDECEC);
  static const purpleSoft = Color(0xFFF1ECFD);
  static const bg = Color(0xFFF4F6FA);
  static const card = Color(0xFFFFFFFF);
  static const line = Color(0xFFE3E8EF);
  static const ink = Color(0xFF0D1B2A);
  static const muted = Color(0xFF667788);
}

class DnStatus {
  final String label;
  final Color color;
  final Color background;
  const DnStatus(this.label, this.color, this.background);

  static const waiting = DnStatus('Waiting', DnColors.amber, DnColors.amberSoft);
  static const washing = DnStatus('Washing', DnColors.blue, DnColors.blueSoft);
  static const ready = DnStatus('Ready', DnColors.green, DnColors.greenSoft);
  static const completed = DnStatus('Completed', DnColors.muted, Color(0xFFEEF1F5));
  static const cancelled = DnStatus('Cancelled', DnColors.red, DnColors.redSoft);

  static DnStatus forWashStatus(String status) => switch (status) {
    'WAITING' => waiting,
    'WASHING' => washing,
    'READY' => ready,
    'COMPLETED' => completed,
    'CANCELLED' => cancelled,
    _ => waiting,
  };
}

/// Soft, layered shadow used instead of hard card borders.
const dnShadow = [
  BoxShadow(color: Color(0x0F0A1F44), blurRadius: 18, offset: Offset(0, 6)),
  BoxShadow(color: Color(0x080A1F44), blurRadius: 3, offset: Offset(0, 1)),
];

/// Brand gradient for hero surfaces (login, headline figures).
const dnHeroGradient = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF12305C), DnColors.navy, DnColors.navyDeep]);

const _radius = 16.0;
const _fieldRadius = 12.0;

ThemeData buildDnTheme() {
  final base = ThemeData(useMaterial3: true, brightness: Brightness.light);
  final text = base.textTheme.apply(bodyColor: DnColors.ink, displayColor: DnColors.ink);
  final buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(_fieldRadius));
  const buttonText = TextStyle(fontWeight: FontWeight.w600, fontSize: 15, letterSpacing: 0.1);
  return base.copyWith(
    scaffoldBackgroundColor: DnColors.bg,
    colorScheme: base.colorScheme.copyWith(
      primary: DnColors.blue,
      secondary: DnColors.navy,
      surface: DnColors.card,
      surfaceTint: Colors.transparent,
      error: DnColors.red,
      outlineVariant: DnColors.line,
    ),
    appBarTheme: const AppBarTheme(backgroundColor: DnColors.navy, foregroundColor: Colors.white, elevation: 0, scrolledUnderElevation: 0, centerTitle: false),
    cardTheme: CardThemeData(
      color: DnColors.card,
      elevation: 0,
      margin: EdgeInsets.zero,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_radius),
        side: const BorderSide(color: Color(0xFFEDF1F6)),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: DnColors.blue,
        foregroundColor: Colors.white,
        disabledBackgroundColor: const Color(0xFFC9D6EA),
        disabledForegroundColor: Colors.white,
        elevation: 0,
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: buttonShape,
        textStyle: buttonText,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(backgroundColor: DnColors.blue, minimumSize: const Size(64, 48), shape: buttonShape, textStyle: buttonText),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: DnColors.blue,
        backgroundColor: Colors.white,
        side: const BorderSide(color: Color(0xFFD5E2F6)),
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: buttonShape,
        textStyle: buttonText,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: DnColors.blue, shape: buttonShape, textStyle: buttonText),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: DnColors.blue,
      foregroundColor: Colors.white,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(_radius)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFFF3F6FA),
      labelStyle: const TextStyle(color: DnColors.muted),
      floatingLabelStyle: const TextStyle(color: DnColors.blue, fontWeight: FontWeight.w600),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(_fieldRadius), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_fieldRadius),
        borderSide: const BorderSide(color: Color(0xFFE6EBF2)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_fieldRadius),
        borderSide: const BorderSide(color: DnColors.blue, width: 1.6),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_fieldRadius),
        borderSide: const BorderSide(color: DnColors.red),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: DnColors.ink),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: DnColors.ink,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(_fieldRadius)),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      side: const BorderSide(color: DnColors.line),
      backgroundColor: Colors.white,
      selectedColor: DnColors.blueSoft,
    ),
    listTileTheme: const ListTileThemeData(contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2), iconColor: DnColors.muted),
    dividerTheme: const DividerThemeData(color: Color(0xFFEDF1F6), thickness: 1, space: 1),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : null),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? DnColors.blue : null),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: DnColors.blue),
    textTheme: text.copyWith(
      headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.5),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    ),
  );
}
