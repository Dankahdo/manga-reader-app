import 'package:material_ui/material_ui.dart';

/// A quiet painted coast for behind the library's title: a low sun, a
/// headland with one house, and street lamps standing in the risen sea. It
/// fades into the page at the bottom. Purely decorative.
class Coast extends StatelessWidget {
  const Coast({super.key, required this.horizon});

  /// How far below the status bar the sea begins.
  final double horizon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: CustomPaint(
        painter: _CoastPainter(
          dusk: scheme.brightness == Brightness.dark,
          page: scheme.surface,
          horizon: MediaQuery.paddingOf(context).top + horizon,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _CoastPainter extends CustomPainter {
  const _CoastPainter({required this.dusk, required this.page, required this.horizon});
  final bool dusk;
  final Color page;
  final double horizon;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.clipRect(Offset.zero & size);

    Paint wash(Rect area, List<Color> colors) => Paint()
      ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: colors)
          .createShader(area);

    final sky = Rect.fromLTRB(0, 0, w, horizon);
    canvas.drawRect(
      sky,
      wash(sky, dusk
          ? const [Color(0xFF1B2C33), Color(0xFF2B4044), Color(0xFF66563F)]
          : const [Color(0xFFC6DAD8), Color(0xFFDDE5D8), Color(0xFFF6E3C3)]),
    );

    // The sun on the horizon, its lower half already in the sea.
    final sun = Offset(w * 0.62, horizon);
    canvas.drawCircle(
      sun,
      58,
      Paint()
        ..shader = RadialGradient(
          colors: dusk
              ? const [Color(0x80E8B67C), Color(0x00E8B67C)]
              : const [Color(0xB3FFF3D6), Color(0x00FFF3D6)],
        ).createShader(Rect.fromCircle(center: sun, radius: 58)),
    );
    canvas.drawCircle(sun, 11, Paint()..color = dusk ? const Color(0xFFE8B67C) : const Color(0xFFF3C98F));

    final sea = Rect.fromLTRB(0, horizon, w, h);
    canvas.drawRect(
      sea,
      wash(sea, dusk
          ? [const Color(0xFF2E4A4A), const Color(0xFF20332F), page]
          : [const Color(0xFF9DC0B6), const Color(0xFFC6D9CB), page]),
    );
    // Its light on the water.
    final glint = Paint()
      ..color = dusk ? const Color(0x66E8B67C) : const Color(0x99FFF3D6)
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (final (dy, half) in const [(3.0, 12.0), (7.0, 8.0), (11.0, 10.0)]) {
      canvas.drawLine(sun + Offset(-half, dy), sun + Offset(half, dy), glint);
    }

    // Far hills, then the near headland with the house.
    final far = Path()
      ..moveTo(w * 0.62, horizon)
      ..cubicTo(w * 0.72, horizon - 9, w * 0.80, horizon - 5, w * 0.87, horizon - 12)
      ..quadraticBezierTo(w * 0.95, horizon - 17, w, horizon - 13)
      ..lineTo(w, horizon)
      ..close();
    canvas.drawPath(far, Paint()..color = dusk ? const Color(0xFF30494C) : const Color(0xFFA5C2BF));

    final land = Paint()..color = dusk ? const Color(0xFF1F3A33) : const Color(0xFF7FA894);
    final near = Path()
      ..moveTo(0, horizon - 8)
      ..cubicTo(w * 0.18, horizon - 9, w * 0.38, horizon - 17, w * 0.53, horizon + 2)
      ..lineTo(0, horizon + 2)
      ..close();
    canvas.drawPath(near, land);

    final house = Offset(w * 0.36, horizon - 10);
    canvas.drawRect(
      Rect.fromLTWH(house.dx, house.dy - 7, 15, 8),
      Paint()..color = dusk ? const Color(0xFF3D4C48) : const Color(0xFFF7F0DF),
    );
    canvas.drawPath(
      Path()
        ..moveTo(house.dx - 2, house.dy - 7)
        ..lineTo(house.dx + 4, house.dy - 12)
        ..lineTo(house.dx + 11, house.dy - 12)
        ..lineTo(house.dx + 17, house.dy - 7)
        ..close(),
      Paint()..color = dusk ? const Color(0xFF2A3735) : const Color(0xFFB5785A),
    );
    final light = Paint()..color = dusk ? const Color(0xFFF2C88E) : const Color(0xFF7F9C9A);
    canvas.drawRect(Rect.fromLTWH(house.dx + 3, house.dy - 5, 3, 3), light);
    canvas.drawRect(Rect.fromLTWH(house.dx + 9, house.dy - 5, 3, 3), light);

    // Street lamps of the drowned road, smaller as they go out.
    final pole = Paint()
      ..color = dusk ? const Color(0xFF7E8F88) : const Color(0xFF5F7F78)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final (x, base, height) in const [(0.75, 8.0, 21.0), (0.825, 5.5, 15.0), (0.88, 3.5, 10.5), (0.915, 2.0, 7.0)]) {
      final foot = Offset(w * x, horizon + base);
      final head = foot + Offset(-height * 0.28, -height);
      canvas.drawPath(
        Path()
          ..moveTo(foot.dx, foot.dy)
          ..lineTo(foot.dx, foot.dy - height * 0.85)
          ..quadraticBezierTo(foot.dx, head.dy, head.dx, head.dy),
        pole,
      );
      if (dusk) {
        canvas.drawCircle(head, height * 0.22, Paint()..color = const Color(0x40F2C88E));
        canvas.drawCircle(head, height * 0.08, Paint()..color = const Color(0xFFF2C88E));
      }
      canvas.drawLine(foot + const Offset(-3, 0.5), foot + const Offset(3, 0.5), glint);
    }
  }

  @override
  bool shouldRepaint(_CoastPainter old) => old.dusk != dusk || old.page != page || old.horizon != horizon;
}
