import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../library/cbz.dart';

/// Covers, cached for the session.
class CoverCache {
  static final _cache = <CoverRef, Future<Uint8List?>>{};
  static final _loaded = <CoverRef, Uint8List?>{};
  static final _colors = <CoverRef, CoverColors>{};

  static Future<Uint8List?> get(CoverRef cover) => _cache.putIfAbsent(cover, () async {
    final bytes = await loadCover(cover.path, page: cover.page);
    return _loaded[cover] = bytes;
  });

  /// The cover if it is already in, so one shown again is there on the first frame.
  static Uint8List? known(CoverRef cover) => _loaded[cover];

  /// The cover's main colours; none for a black and white (or missing) one.
  static Future<CoverColors> colors(CoverRef cover) async {
    if (_colors[cover] case final known?) return known;
    var colors = const CoverColors();
    try {
      final bytes = await get(cover);
      if (bytes != null) colors = await _colorsOfImage(bytes);
    } catch (_) {
      // Not a readable picture: the same as having no colour.
    }
    return _colors[cover] = colors;
  }

  /// [colors] if they are already worked out.
  static CoverColors? knownColors(CoverRef cover) => _colors[cover];

  static void clear() {
    _cache.clear();
    _loaded.clear();
    _colors.clear();
  }
}

/// The strongest colour of a cover, and the strongest one clearly unlike it.
class CoverColors {
  const CoverColors({this.main, this.accent, this.focus = 0, this.pageHeight = 0});
  final Color? main;
  final Color? accent;

  /// Where the part worth showing starts, and how tall the whole page is,
  /// both in page widths. See [coverFocus].
  final double focus;
  final double pageHeight;

  /// Lines the part worth showing up with the top of a box of [boxAspect]
  /// that the page fills across.
  Alignment alignment(double boxAspect) {
    final spare = pageHeight - 1 / boxAspect;
    return spare <= 0 ? Alignment.topCenter : Alignment(0, (focus / spare).clamp(0, 1) * 2 - 1);
  }
}

Future<CoverColors> _colorsOfImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: 24); // plenty for two colours
  final image = (await codec.getNextFrame()).image;
  final width = image.width, height = image.height;
  final data = await image.toByteData();
  image.dispose();
  codec.dispose();
  if (data == null) return const CoverColors();
  final pixels = data.buffer.asUint8List();
  final colors = coverColors(pixels);
  return CoverColors(
    main: colors.main,
    accent: colors.accent,
    focus: coverFocus(pixels, width, height) / width,
    pageHeight: height / width,
  );
}

/// The row of an RGBA picture to show a cover from: where its blank top ends,
/// or 0 if there is hardly any. Webtoon pages are cut without regard to what
/// is on them, so a drawing may only start halfway down.
int coverFocus(Uint8List pixels, int width, int height) {
  for (var y = 0; y < height; y++) {
    for (var i = y * width * 4; i < (y + 1) * width * 4; i += 4) {
      for (var c = 0; c < 3; c++) {
        // Compared with the top left corner, allowing for scanning noise.
        if ((pixels[i + c] - pixels[c]).abs() > 24) return y < height * 0.12 ? 0 : y;
      }
    }
  }
  return 0;
}

/// Finds the colours with the most behind them in RGBA [pixels]. Vivid pixels
/// count for more than pale ones, so a small bright title beats a large cream
/// background.
CoverColors coverColors(Uint8List pixels) {
  const bins = 12;
  final weight = List.filled(bins, 0.0);
  final red = List.filled(bins, 0.0), green = List.filled(bins, 0.0), blue = List.filled(bins, 0.0);
  for (var i = 0; i + 3 < pixels.length; i += 4) {
    final r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
    final chroma = (math.max(r, math.max(g, b)) - math.min(r, math.min(g, b))) / 255;
    if (chroma < 0.12) continue; // paper, ink and scanning tints
    final bin = (HSVColor.fromColor(Color.fromARGB(255, r, g, b)).hue / 360 * bins).round() % bins;
    weight[bin] += chroma;
    red[bin] += chroma * r;
    green[bin] += chroma * g;
    blue[bin] += chroma * b;
  }
  int strongest(bool Function(int bin) allowed) {
    var best = -1;
    for (var i = 0; i < bins; i++) {
      if (allowed(i) && (best < 0 || weight[i] > weight[best])) best = i;
    }
    return best;
  }

  Color average(int i) => Color.fromARGB(
    255,
    (red[i] / weight[i]).round(),
    (green[i] / weight[i]).round(),
    (blue[i] / weight[i]).round(),
  );

  final main = strongest((_) => true);
  if (weight[main] <= pixels.length / 4 * 0.02) return const CoverColors();
  final accent = strongest((i) {
    final apart = (i - main).abs();
    return math.min(apart, bins - apart) >= 2; // 60° or more around the colour wheel
  });
  return CoverColors(main: average(main), accent: weight[accent] < weight[main] * 0.08 ? null : average(accent));
}

class Cover extends StatelessWidget {
  const Cover({
    super.key,
    required this.cover,
    this.cacheWidth = 340,
    this.placeholder,
    this.alignment = Alignment.topCenter,
  });
  final CoverRef cover;

  /// Width in pixels to decode at.
  final int cacheWidth;

  /// Shown until the cover is in, or for good if there is none.
  final Widget? placeholder;

  /// Which part to show of a page that doesn't fit.
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final blank =
        placeholder ??
        ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: const Icon(Icons.menu_book_outlined, size: 40),
        );
    return FutureBuilder<Uint8List?>(
      future: CoverCache.get(cover),
      initialData: CoverCache.known(cover),
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null) return blank;
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          alignment: alignment,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
        );
      },
    );
  }
}
