import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../library/cbz.dart';

/// Covers are the first page of the first chapter, cached for the session.
class CoverCache {
  static final _cache = <String, Future<Uint8List?>>{};
  static final _hues = <String, double?>{};

  static Future<Uint8List?> get(String chapterPath) =>
      _cache.putIfAbsent(chapterPath, () => loadFirstPage(chapterPath));

  /// The cover's main hue, or null for a black and white (or missing) one.
  static Future<double?> hue(String chapterPath) async {
    if (_hues.containsKey(chapterPath)) return _hues[chapterPath];
    double? hue;
    try {
      final bytes = await get(chapterPath);
      if (bytes != null) hue = await _hueOfImage(bytes);
    } catch (_) {
      // Not a readable picture: the same as having no colour.
    }
    return _hues[chapterPath] = hue;
  }

  /// [hue] if it is already worked out, so a book scrolled back into view
  /// has its colour on the first frame.
  static double? knownHue(String chapterPath) => _hues[chapterPath];

  static void clear() {
    _cache.clear();
    _hues.clear();
  }
}

Future<double?> _hueOfImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: 24); // plenty for one colour
  final image = (await codec.getNextFrame()).image;
  final pixels = await image.toByteData();
  image.dispose();
  codec.dispose();
  return pixels == null ? null : mainHue(pixels.buffer.asUint8List());
}

/// The hue (0-360) with the most colour behind it in RGBA [pixels], or null
/// if there is next to no colour. Vivid pixels count for more than pale ones,
/// so a small bright title beats a large cream background.
double? mainHue(Uint8List pixels) {
  const bins = 12;
  final weight = List.filled(bins, 0.0), x = List.filled(bins, 0.0), y = List.filled(bins, 0.0);
  for (var i = 0; i + 3 < pixels.length; i += 4) {
    final r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
    final chroma = (math.max(r, math.max(g, b)) - math.min(r, math.min(g, b))) / 255;
    if (chroma < 0.12) continue; // paper, ink and scanning tints
    final hue = HSVColor.fromColor(Color.fromARGB(255, r, g, b)).hue;
    final bin = (hue / 360 * bins).round() % bins;
    weight[bin] += chroma;
    x[bin] += chroma * math.cos(hue * math.pi / 180);
    y[bin] += chroma * math.sin(hue * math.pi / 180);
  }
  var best = 0;
  for (var i = 1; i < bins; i++) {
    if (weight[i] > weight[best]) best = i;
  }
  if (weight[best] <= pixels.length / 4 * 0.02) return null;
  return (math.atan2(y[best], x[best]) * 180 / math.pi) % 360;
}

class Cover extends StatelessWidget {
  const Cover({super.key, required this.chapterPath, this.cacheWidth = 340, this.placeholder});
  final String chapterPath;

  /// Width in pixels to decode at.
  final int cacheWidth;

  /// Shown until the cover is in, or for good if there is none.
  final Widget? placeholder;

  @override
  Widget build(BuildContext context) {
    final blank =
        placeholder ??
        ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: const Icon(Icons.menu_book_outlined, size: 40),
        );
    return FutureBuilder<Uint8List?>(
      future: CoverCache.get(chapterPath),
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null) return blank;
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
        );
      },
    );
  }
}
