import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

TextStyle? cardSubtitleStyle(BuildContext context) => Theme.of(context)
    .textTheme
    .bodyMedium
    ?.copyWith(color: context.tibaneColors.textMuted, height: 1.5)
    .apply(fontSizeFactor: 1.15);

/// Tibane Labs design system - matching tibane.net theme
class TibaneColors {
  // Core palette
  static const black = Color(0xFF030305);
  static const dark = Color(0xFF08080D);
  static const darker = Color(0xFF0E0E16);
  static const card = Color(0xFF111119);
  static const cardHover = Color(0xFF181823);
  static const surface = Color(0xFF1A1A26);

  // Brand
  static const orange = Color(0xFFFF843A);
  static const gold = Color(0xFFFFAD42);
  static const amber = Color(0xFFFFD666);

  // Accents
  static const purple = Color(0xFFA855F7);
  static const pink = Color(0xFFF472B6);
  static const cyan = Color(0xFF22D3A7);
  static const blue = Color(0xFF38BDF8);

  // Text
  static const text = Color(0xFFEAEAF0);
  static const textMuted = Color(0xFF7B7B96);
  static const textDim = Color(0xFF4A4A62);

  // Borders
  static const border = Color(0x0DFFFFFF); // 5% white
  static const borderHover = Color(0x1AFFFFFF); // 10% white

  // Gradients
  static const _gradientOrange = Color(0xFFFF6B2C);

  static const brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [_gradientOrange, gold, amber],
  );

  static const primaryButtonGradient = LinearGradient(
    colors: [gold, _gradientOrange],
  );

  static const purpleGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [purple, pink],
  );

  // Semantic
  static const success = cyan;
  static const error = Color(0xFFEF4444);
  static const warning = gold;

  // Per-chain accent colors for labels/badges. Saturated brand hues chosen to
  // read clearly on the dark tile backgrounds (the muted-gray default washes
  // out). See [chainColor].
  static const solana = Color(0xFFA78BFA); // Solana lilac
  static const ethereum = Color(0xFF627EEA); // Ethereum brand blue
  static const bitcoin = Color(0xFFD9820A); // bitcoin orange (deep)
  static const bitcoinCash = Color(0xFF34D7B1);
  static const dogecoin = Color(0xFFC99722);
  static const litecoin = Color(0xFF3B82C4);
}

class TibanePalette {
  const TibanePalette._({
    required this.background,
    required this.navigation,
    required this.inset,
    required this.card,
    required this.cardHover,
    required this.surface,
    required this.text,
    required this.textMuted,
    required this.textDim,
    required this.border,
    required this.borderHover,
    required this.orange,
    required this.cyan,
    required this.error,
    required this.warning,
  });

  final Color background, navigation, inset, card, cardHover, surface;
  final Color text, textMuted, textDim, border, borderHover;
  final Color orange, cyan, error, warning;

  static const dark = TibanePalette._(
    background: TibaneColors.black,
    navigation: TibaneColors.dark,
    inset: TibaneColors.darker,
    card: TibaneColors.card,
    cardHover: TibaneColors.cardHover,
    surface: TibaneColors.surface,
    text: TibaneColors.text,
    textMuted: TibaneColors.textMuted,
    textDim: TibaneColors.textDim,
    border: TibaneColors.border,
    borderHover: TibaneColors.borderHover,
    orange: TibaneColors.orange,
    cyan: TibaneColors.cyan,
    error: TibaneColors.error,
    warning: TibaneColors.warning,
  );

  static const light = TibanePalette._(
    background: Color(0xFFF5F6F8),
    navigation: Colors.white,
    inset: Color(0xFFEDEFF3),
    card: Colors.white,
    cardHover: Color(0xFFF6F7FA),
    surface: Color(0xFFE4E7EE),
    text: Color(0xFF1A1B22),
    textMuted: Color(0xFF50566A),
    textDim: Color(0xFF636A7D),
    border: Color(0x1F202535),
    borderHover: Color(0x37202535),
    orange: Color(0xFFA6420A),
    cyan: Color(0xFF116D50),
    error: Color(0xFFB52532),
    warning: Color(0xFF865800),
  );

  static TibanePalette forBrightness(Brightness brightness) =>
      brightness == Brightness.light ? light : dark;
}

extension TibanePaletteContext on BuildContext {
  TibanePalette get tibaneColors =>
      TibanePalette.forBrightness(Theme.of(this).brightness);

  TextStyle tibaneMono({
    double fontSize = 13,
    Color? color,
    FontWeight? fontWeight,
  }) => monoStyle(
    fontSize: fontSize,
    color: color ?? tibaneColors.text,
    fontWeight: fontWeight,
  );

  TextStyle tibaneSerif({double fontSize = 18, Color? color}) =>
      serifStyle(fontSize: fontSize, color: color ?? tibaneColors.textMuted);
}

/// Brand accent color for a chain `type` (`solana` / `ethereum` / `bitcoin`),
/// used to color the chain name in lists so each chain is instantly legible on
/// the dark surfaces. Falls back to muted text for unknown chains.
Color chainColor(String chain) {
  switch (chain) {
    case 'solana':
      return TibaneColors.solana;
    case 'ethereum':
      return TibaneColors.ethereum;
    case 'bitcoin':
      return TibaneColors.bitcoin;
    case 'bitcoin-cash':
      return TibaneColors.bitcoinCash;
    case 'dogecoin':
      return TibaneColors.dogecoin;
    case 'litecoin':
      return TibaneColors.litecoin;
    default:
      return TibaneColors.textMuted;
  }
}

/// CJK fallback family so Japanese text renders instead of tofu boxes (□).
///
/// DM Sans has no CJK glyphs, so
/// any Japanese run falls back to Noto Sans JP. French/Portuguese accents are
/// covered by the primary fonts, so this only matters for the `ja` locale.
/// Cached: the family name is resolved once. Empty when the font can't be
/// resolved (e.g. offline in tests), in which case Flutter uses its own default
/// fallbacks.
List<String>? _cjkFallbackCache;
List<String> get cjkFallback {
  final cached = _cjkFallbackCache;
  if (cached != null) return cached;
  final jp = GoogleFonts.notoSansJp().fontFamily;
  return _cjkFallbackCache = jp == null ? const <String>[] : <String>[jp];
}

class TibaneTheme {
  /// Offline UI tests use a system theme and skip font cache access for
  /// detail text that would otherwise request its own Google Font.
  @visibleForTesting
  static bool useSystemDetailFont = false;

  static Widget _primaryButtonBackground(
    BuildContext context,
    Set<WidgetState> states,
    Widget? child,
  ) {
    if (states.contains(WidgetState.disabled)) return child!;
    return Builder(
      builder: (context) {
        // Read the resolved fill so per-screen gray and red buttons keep it.
        final surface = context.findAncestorWidgetOfExactType<Material>();
        if (surface?.color != context.tibaneColors.orange &&
            surface?.color != TibaneColors.orange) {
          return child!;
        }
        final shape = surface?.shape;
        if (shape is! OutlinedBorder) return child!;
        return Ink(
          decoration: ShapeDecoration(
            gradient: TibaneColors.primaryButtonGradient,
            shape: shape.copyWith(side: BorderSide.none),
          ),
          child: child,
        );
      },
    );
  }

  static ThemeData get darkTheme => _build(Brightness.dark);
  static ThemeData get lightTheme => _build(Brightness.light);

  static SystemUiOverlayStyle systemOverlay(Brightness brightness) {
    final light = brightness == Brightness.light;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: light ? Brightness.dark : Brightness.light,
      statusBarBrightness: brightness,
      systemNavigationBarColor: TibanePalette.forBrightness(
        brightness,
      ).navigation,
      systemNavigationBarIconBrightness: light
          ? Brightness.dark
          : Brightness.light,
    );
  }

  static ThemeData _build(Brightness brightness) {
    final palette = TibanePalette.forBrightness(brightness);
    final light = brightness == Brightness.light;
    final textTheme = GoogleFonts.dmSansTextTheme(
      ThemeData(brightness: brightness).textTheme,
    ).apply(fontFamilyFallback: cjkFallback);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: palette.background,
      colorScheme:
          (light ? const ColorScheme.light() : const ColorScheme.dark())
              .copyWith(
                primary: palette.orange,
                secondary: TibaneColors.gold,
                surface: palette.card,
                error: palette.error,
                onPrimary: TibaneColors.black,
                onSecondary: TibaneColors.black,
                onSurface: palette.text,
                onSurfaceVariant: light ? palette.textMuted : null,
                surfaceContainerLow: light ? palette.card : null,
                surfaceContainer: light ? palette.inset : null,
                surfaceContainerHigh: light ? palette.inset : null,
                surfaceContainerHighest: light ? palette.surface : null,
                outline: light ? palette.textDim : null,
                outlineVariant: light ? const Color(0xFFCED2DC) : null,
                secondaryContainer: light ? const Color(0xFFFFE7D7) : null,
                onSecondaryContainer: light ? palette.orange : null,
                onError: Colors.white,
              ),
      textTheme: textTheme.copyWith(
        displayLarge: textTheme.displayLarge?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w700,
          letterSpacing: -1.5,
        ),
        displayMedium: textTheme.displayMedium?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w700,
          letterSpacing: -1.0,
        ),
        headlineLarge: textTheme.headlineLarge?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
        ),
        headlineMedium: textTheme.headlineMedium?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
        ),
        titleLarge: textTheme.titleLarge?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w600,
        ),
        titleMedium: textTheme.titleMedium?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: textTheme.bodyLarge?.copyWith(
          color: palette.text,
          height: 1.6,
        ),
        bodyMedium: textTheme.bodyMedium?.copyWith(
          color: palette.textMuted,
          height: 1.6,
        ),
        labelLarge: textTheme.labelLarge?.copyWith(
          color: palette.text,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
        ),
        labelSmall: textTheme.labelSmall?.copyWith(
          color: palette.textMuted,
          letterSpacing: 1.0,
        ),
      ),
      appBarTheme: AppBarTheme(
        systemOverlayStyle: systemOverlay(brightness),
        backgroundColor: palette.background.withValues(alpha: 0.8),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: GoogleFonts.dmSans(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: palette.text,
        ).copyWith(fontFamilyFallback: cjkFallback),
        iconTheme: IconThemeData(color: palette.text),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: palette.navigation,
        selectedItemColor: palette.orange,
        unselectedItemColor: palette.textDim,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),
      cardTheme: CardThemeData(
        color: palette.card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: palette.border),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: palette.orange,
          foregroundColor: TibaneColors.black,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: GoogleFonts.dmSans(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ).copyWith(fontFamilyFallback: cjkFallback),
        ).copyWith(backgroundBuilder: _primaryButtonBackground),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: const ButtonStyle().copyWith(
          backgroundBuilder: _primaryButtonBackground,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: palette.orange,
          side: BorderSide(color: palette.orange.withValues(alpha: 0.4)),
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: GoogleFonts.dmSans(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ).copyWith(fontFamilyFallback: cjkFallback),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.inset,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: palette.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: palette.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: palette.orange),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        hintStyle: GoogleFonts.dmSans(
          color: palette.textDim,
          fontSize: 14,
        ).copyWith(fontFamilyFallback: cjkFallback),
      ),
      dividerTheme: DividerThemeData(color: palette.border, thickness: 1),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: palette.card,
        contentTextStyle: GoogleFonts.dmSans(
          color: palette.text,
        ).copyWith(fontFamilyFallback: cjkFallback),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        behavior: SnackBarBehavior.floating,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: palette.orange,
        unselectedLabelColor: palette.textMuted,
        indicatorColor: palette.orange,
        labelStyle: GoogleFonts.dmSans(
          fontWeight: FontWeight.w600,
          fontSize: 14,
        ).copyWith(fontFamilyFallback: cjkFallback),
        unselectedLabelStyle: GoogleFonts.dmSans(
          fontWeight: FontWeight.w400,
          fontSize: 14,
        ).copyWith(fontFamilyFallback: cjkFallback),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: palette.inset,
        selectedColor: palette.orange.withValues(alpha: 0.15),
        side: BorderSide(color: palette.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        labelStyle: GoogleFonts.dmSans(
          fontSize: 11,
          letterSpacing: 0,
        ).copyWith(fontFamilyFallback: cjkFallback),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: palette.orange,
        linearTrackColor: palette.inset,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: palette.border),
        ),
      ),
    );
  }
}

/// Shared detail style: DM Sans for addresses, amounts and technical text.
TextStyle monoStyle({
  double fontSize = 13,
  Color color = TibaneColors.text,
  FontWeight? fontWeight,
}) {
  if (TibaneTheme.useSystemDetailFont) {
    return TextStyle(
      fontSize: fontSize,
      color: color,
      fontWeight: fontWeight,
      letterSpacing: 0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }
  return GoogleFonts.dmSans(
    fontSize: fontSize,
    color: color,
    fontWeight: fontWeight,
    letterSpacing: 0,
  ).copyWith(
    fontFamilyFallback: cjkFallback,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

/// Serif italic for decorative accents
TextStyle serifStyle({
  double fontSize = 18,
  Color color = TibaneColors.textMuted,
}) {
  return GoogleFonts.instrumentSerif(
    fontSize: fontSize,
    fontStyle: FontStyle.italic,
    color: color,
  ).copyWith(fontFamilyFallback: cjkFallback);
}
