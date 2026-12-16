import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Puts a faint picture behind [child], along the bottom of the screen: a
/// figure sitting in the shallows, looking out to sea. It stays put while the
/// child scrolls over it.
///
/// The picture's paper is pure white, so tinting it gives exactly the page
/// colour and no edge shows. The fading is drawn over it as plain gradients,
/// which is cheaper on a small device than masking it on every frame.
class Seaside extends StatelessWidget {
  const Seaside({super.key, required this.child});
  final Widget child;

  static const asset = 'assets/seaside.jpg';
  static const _aspect = 1400 / 1087;

  /// Free space to leave after a list of covers, which would otherwise hide
  /// the figure: scrolled to the end, she comes into view.
  static double clearing(BuildContext context) => MediaQuery.sizeOf(context).height * 0.32;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dusk = scheme.brightness == Brightness.dark;
    final page = scheme.surface;
    // How much page colour lies over the picture, to keep text on it readable.
    final veil = dusk ? 0.55 : 0.58;
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth, h = box.maxHeight;
        // Across the whole width, unless that gets too tall (a wide window).
        final height = (w / _aspect).clamp(h * 0.5, h * 0.75);
        final width = math.min(w, height * _aspect);
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              bottom: 0,
              left: (w - width) / 2,
              width: width,
              height: height,
              child: ExcludeSemantics(
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [page, page.withValues(alpha: veil), page.withValues(alpha: veil)],
                      stops: const [0, 0.35, 1],
                    ),
                  ),
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      gradient: width < w
                          ? LinearGradient(
                              colors: [page, page.withValues(alpha: 0), page.withValues(alpha: 0), page],
                              stops: const [0, 0.25, 0.75, 1],
                            )
                          : null,
                    ),
                    // Kept just inside the fading, or its edge shows as a hairline.
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(width < w ? 2 : 0, 2, width < w ? 2 : 0, 0),
                      child: Image.asset(
                        asset,
                        // Decoded only as large as it is shown: in full it takes 6 MB.
                        cacheWidth: (width * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 1400),
                        fit: BoxFit.cover,
                        // At dusk its white becomes moonlit water.
                        color: dusk ? const Color(0xFF49676C) : page,
                        colorBlendMode: BlendMode.modulate,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            child,
          ],
        );
      },
    );
  }
}
