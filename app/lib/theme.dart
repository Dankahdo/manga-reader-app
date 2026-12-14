import 'package:material_ui/material_ui.dart';

/// The app's look: the faded watercolours of "Yokohama Kaidashi Kikou". By
/// day paper, sea green and hazy sky; at dusk a dark sea with lamplight.
/// Amber (tertiary) is the lamplight in both, kept for the few things that
/// should catch the eye.

/// Serif for titles only, like a book's. 'serif' is Android's own; Windows
/// has no font by that name and falls back to Georgia.
const _titleFont = 'serif';
const _titleFallback = ['Georgia'];

const _day = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF3B6E62), // sea green
  onPrimary: Color(0xFFFBF7EC),
  primaryContainer: Color(0xFFC7DDD0),
  onPrimaryContainer: Color(0xFF17352D),
  secondary: Color(0xFF4C6F80), // hazy sky
  onSecondary: Color(0xFFFBF7EC),
  secondaryContainer: Color(0xFFCFE0E2),
  onSecondaryContainer: Color(0xFF1C343E),
  tertiary: Color(0xFF955523), // lamplight
  onTertiary: Color(0xFFFFF8EC),
  tertiaryContainer: Color(0xFFF2D9B5),
  onTertiaryContainer: Color(0xFF46270C),
  error: Color(0xFF9E3F36),
  onError: Color(0xFFFFF8F2),
  errorContainer: Color(0xFFF1D3CB),
  onErrorContainer: Color(0xFF4A1510),
  surface: Color(0xFFF5F0E3), // paper
  onSurface: Color(0xFF2C3835),
  onSurfaceVariant: Color(0xFF56625C),
  surfaceDim: Color(0xFFDED8C5),
  surfaceBright: Color(0xFFFCF9F0),
  surfaceContainerLowest: Color(0xFFFCF9F0),
  surfaceContainerLow: Color(0xFFF1EBDC),
  surfaceContainer: Color(0xFFEBE5D4),
  surfaceContainerHigh: Color(0xFFE5DFCD),
  surfaceContainerHighest: Color(0xFFDED8C5),
  outline: Color(0xFF7F8A82),
  outlineVariant: Color(0xFFCFCBB9),
  inverseSurface: Color(0xFF2C3835),
  onInverseSurface: Color(0xFFF1EBDC),
  inversePrimary: Color(0xFFA3CFBE),
  surfaceTint: Colors.transparent,
);

const _dusk = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFFA3CFBE),
  onPrimary: Color(0xFF12332A),
  primaryContainer: Color(0xFF2F5548),
  onPrimaryContainer: Color(0xFFCFEBDD),
  secondary: Color(0xFFA9C7D3),
  onSecondary: Color(0xFF16303A),
  secondaryContainer: Color(0xFF2E4853),
  onSecondaryContainer: Color(0xFFD3E6ED),
  tertiary: Color(0xFFE8B67C),
  onTertiary: Color(0xFF452708),
  tertiaryContainer: Color(0xFF5E3D1B),
  onTertiaryContainer: Color(0xFFFBDDB7),
  error: Color(0xFFE9A79B),
  onError: Color(0xFF4F1A13),
  errorContainer: Color(0xFF6B2E26),
  onErrorContainer: Color(0xFFFBDAD3),
  surface: Color(0xFF16211F), // the sea after sunset
  onSurface: Color(0xFFE9E3D3),
  onSurfaceVariant: Color(0xFFA9B5AC),
  surfaceDim: Color(0xFF101918),
  surfaceBright: Color(0xFF384742),
  surfaceContainerLowest: Color(0xFF101918),
  surfaceContainerLow: Color(0xFF1C2926),
  surfaceContainer: Color(0xFF212E2B),
  surfaceContainerHigh: Color(0xFF283633),
  surfaceContainerHighest: Color(0xFF30403B),
  outline: Color(0xFF7A8780),
  outlineVariant: Color(0xFF3A4945),
  inverseSurface: Color(0xFFE9E3D3),
  onInverseSurface: Color(0xFF2C3835),
  inversePrimary: Color(0xFF3B6E62),
  surfaceTint: Colors.transparent,
);

final dayTheme = _theme(_day);
final duskTheme = _theme(_dusk);

/// Lettering on a book's cloth, day and dusk.
const clothInk = Color(0xFFFBF7EC);

/// Cloth for books whose cover has no colour: sea green, sky, straw,
/// terracotta and lamplight.
const _plainCloths = [164.0, 200.0, 46.0, 14.0, 30.0];

/// The cloth a book on the shelf is bound in: the [main] colour of its cover,
/// faded like the rest of the app but still darker or brighter as the cover
/// is. Without one, [seed] picks a plain cloth. Dark enough in every colour
/// for [clothInk] to be read on it.
Color clothColor(Color? main, int seed, Brightness brightness) {
  final dusk = brightness == Brightness.dark;
  final HSLColor of;
  if (main == null) {
    of = HSLColor.fromAHSL(1, _plainCloths[seed % _plainCloths.length], 0.1, 0.3 + (seed % 4) * 0.12);
  } else {
    of = HSLColor.fromColor(main);
  }
  var cloth = HSLColor.fromAHSL(
    1,
    of.hue,
    0.16 + of.saturation * 0.34 - (dusk ? 0.03 : 0),
    (dusk ? 0.16 : 0.2) + of.lightness.clamp(0.1, 0.8) * 0.3,
  );
  while (cloth.toColor().computeLuminance() > 0.155) {
    cloth = cloth.withLightness(cloth.lightness - 0.01);
  }
  return cloth.toColor();
}

/// The second colour on a spine: the [accent] of its cover, light enough to
/// stand out from any cloth.
Color clothAccent(Color? accent, Brightness brightness) {
  if (accent == null) return const Color(0xFFE6D9B8);
  final of = HSLColor.fromColor(accent);
  return HSLColor.fromAHSL(1, of.hue, 0.25 + of.saturation * 0.3, brightness == Brightness.dark ? 0.62 : 0.7).toColor();
}

/// A paper label pasted on cloth, tinted with the spine's [accent], and the
/// [cloth]-coloured ink on it. At dusk it dims with the room.
(Color paper, Color ink) clothLabel(Color cloth, Color accent, Brightness brightness) {
  final paper = Color.lerp(clothInk, accent, 0.45)!;
  return (
    brightness == Brightness.dark ? Color.lerp(paper, Colors.black, 0.22)! : paper,
    Color.lerp(cloth, Colors.black, 0.5)!,
  );
}

/// Reader controls, over the page. The reader is dusk at any hour: its
/// surroundings stay plain black, so no colour tints the artwork.
const readerBar = Color(0xEB16211F);
const readerInk = Color(0xFFF0E9DA);
const readerInkSoft = Color(0xB3F0E9DA);
const readerInkFaint = Color(0x80F0E9DA);

ThemeData _theme(ColorScheme scheme) {
  final base = ThemeData(colorScheme: scheme);
  TextStyle? title(TextStyle? style) => style?.copyWith(
        fontFamily: _titleFont,
        fontFamilyFallback: _titleFallback,
        letterSpacing: 0.2,
      );
  final text = base.textTheme.copyWith(
    headlineSmall: title(base.textTheme.headlineSmall), // dialog titles
    titleLarge: title(base.textTheme.titleLarge),
    titleMedium: title(base.textTheme.titleMedium),
  );
  final hairline = BorderSide(color: scheme.outlineVariant);
  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      // Sizes are only filled in later, by Theme.of, so this needs its own.
      titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface, fontSize: 22),
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    // Flat like prints on a page: a thin edge instead of a shadow.
    cardTheme: base.cardTheme.copyWith(
      color: scheme.brightness == Brightness.light ? scheme.surfaceContainerLowest : scheme.surfaceContainerLow,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: hairline),
    ),
    searchBarTheme: base.searchBarTheme.copyWith(
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStatePropertyAll(
        scheme.brightness == Brightness.light ? scheme.surfaceContainerLowest : scheme.surfaceContainer,
      ),
      side: WidgetStatePropertyAll(hairline),
    ),
    dividerTheme: base.dividerTheme.copyWith(color: scheme.outlineVariant),
  );
}
