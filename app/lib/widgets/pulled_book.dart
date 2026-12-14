import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../library/library.dart';
import '../theme.dart';
import 'bookshelf.dart';
import 'cover.dart';

/// A book taken off the shelf: it slides out, comes to the middle of the
/// screen and turns from its spine to its cover, with what there is to do
/// with it below. Leaving the route runs it all backwards.
class PulledBookRoute extends PopupRoute<void> {
  PulledBookRoute({
    required this.looks,
    required this.restyled,
    required this.spineSize,
    required this.slot,
    required this.onOpen,
    required this.onChangeCover,
    required this.veil,
    required this.still,
  });

  /// The book and its binding. Both change when another cover is picked
  /// while it is out, which [restyled] tells.
  final (ShelfBook, Binding) Function() looks;
  final Listenable restyled;
  final Size spineSize;

  /// Where the book's place on the shelf is now, if it is on screen.
  final Rect? Function() slot;
  final Future<void> Function(Series series, {bool resume}) onOpen;
  final void Function(Series series) onChangeCover;

  /// Laid over the shelf while the book is out.
  final Color veil;

  /// The device asks for no animations: the book only fades in.
  final bool still;

  @override
  Color get barrierColor => veil;
  @override
  bool get barrierDismissible => true;
  @override
  String get barrierLabel => 'Put the book back';
  @override
  Duration get transitionDuration => Duration(milliseconds: still ? 120 : 620);
  @override
  Duration get reverseTransitionDuration => Duration(milliseconds: still ? 120 : 460);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      _PulledBook(route: this, animation: animation);
}

class _PulledBook extends StatelessWidget {
  const _PulledBook({required this.route, required this.animation});
  final PulledBookRoute route;
  final Animation<double> animation;

  /// Back from the series, the book goes back on the shelf by itself.
  Future<void> _open(BuildContext context, {bool resume = false}) async {
    if (!route.isCurrent) return; // already opening, or on its way back
    final navigator = Navigator.of(context);
    await route.onOpen(route.looks().$1.series, resume: resume);
    if (route.isCurrent) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final area = MediaQuery.paddingOf(context).deflateRect(Offset.zero & MediaQuery.sizeOf(context));
    // On its side a phone has no room below the book, so the text goes beside it.
    final beside = area.width > area.height && area.height < 560;
    final double height;
    final Offset center;
    final Rect infoArea;
    if (beside) {
      height = math.min(area.height * 0.76, 340);
      center = Offset(area.left + area.width * 0.3, area.center.dy);
      infoArea = Rect.fromLTRB(area.left + area.width * 0.5, area.top + 16, area.right - 24, area.bottom - 16);
    } else {
      height = math.min(math.min(area.height * 0.48, 420), area.width * 0.62 / Book.aspect);
      center = Offset(area.center.dx, area.top + area.height * 0.1 + height / 2);
      infoArea = Rect.fromLTRB(area.left + 24, center.dy + height / 2 + 36, area.right - 24, area.bottom - 8);
    }
    final info = animation.drive(CurveTween(curve: const Interval(0.6, 1, curve: Curves.easeOut)));

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          AnimatedBuilder(
            animation: Listenable.merge([animation, route.restyled]),
            builder: (context, _) {
              final (book, binding) = route.looks();
              final t = animation.value;
              final slot = route.still ? null : route.slot();
              // Out of the row first, then across the room while it turns.
              final fly = slot == null ? 1.0 : const Interval(0.18, 1, curve: Curves.easeInOutCubic).transform(t);
              final out = const Interval(0, 0.3, curve: Curves.easeOut).transform(t) * (1 - fly);
              final at = slot == null ? center : Offset.lerp(slot.center, center, fly)! - Offset(0, 8 * out);
              final thick = route.spineSize.aspectRatio;
              return Positioned(
                left: at.dx - height,
                top: at.dy - height,
                width: height * 2,
                height: height * 2,
                child: Opacity(
                  opacity: slot == null ? t : 1,
                  child: Book(
                    height: slot == null
                        ? height
                        : lerpDouble(slot.height / Book.spineOnScale, height, fly)! * (1 + 0.1 * out),
                    // A real book is slimmer than the spines, which need room for a title.
                    thickness: lerpDouble(thick, thick * 0.6, fly)!,
                    turn: lerpDouble(-math.pi / 2, -0.4, fly)!,
                    shade: fly,
                    spine: SizedBox.fromSize(
                      size: route.spineSize,
                      child: BookSpine(book: book, binding: binding),
                    ),
                    front: _Front(book: book, binding: binding),
                    onTap: () => _open(context),
                  ),
                ),
              );
            },
          ),
          Positioned.fromRect(
            rect: infoArea,
            child: Align(
              alignment: beside ? Alignment.centerLeft : Alignment.topCenter,
              child: FadeTransition(
                opacity: info,
                child: SlideTransition(
                  position: info.drive(Tween(begin: const Offset(0, 0.12), end: Offset.zero)),
                  child: SingleChildScrollView(child: _info(context, beside)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _info(BuildContext context, bool beside) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (book, _) = route.looks();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: beside ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          Text(
            book.series.name,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: beside ? TextAlign.start : TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 6),
          Text.rich(
            TextSpan(
              text: book.label,
              children: [
                if (book.newChapters > 0)
                  TextSpan(
                    text: '  ·  ${book.newChapters} new',
                    style: TextStyle(color: scheme.tertiary, fontWeight: FontWeight.bold),
                  ),
              ],
            ),
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (book.fraction case final fraction?) ...[
            const SizedBox(height: 12),
            SizedBox(width: 180, child: LinearProgressIndicator(value: fraction, minHeight: 3)),
          ],
          const SizedBox(height: 20),
          Wrap(
            alignment: beside ? WrapAlignment.start : WrapAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              if (book.canResume) ...[
                FilledButton.icon(
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Continue'),
                  onPressed: () => _open(context, resume: true),
                ),
                OutlinedButton(onPressed: () => _open(context), child: const Text('Chapters')),
              ] else
                FilledButton(onPressed: () => _open(context), child: const Text('Chapters')),
            ],
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            icon: const Icon(Icons.image_outlined, size: 18),
            label: const Text('Change cover'),
            onPressed: () {
              if (route.isCurrent) route.onChangeCover(book.series);
            },
          ),
        ],
      ),
    );
  }
}

/// The cover, or plain cloth with the title on it while there is none.
class _Front extends StatelessWidget {
  const _Front({required this.book, required this.binding});
  final ShelfBook book;
  final Binding binding;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Cover(
          cover: book.cover,
          cacheWidth: 720,
          alignment: binding.art.alignment(Book.aspect),
          placeholder: ColoredBox(
            color: binding.cloth,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: Text(
                  book.series.name,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(color: clothInk),
                ),
              ),
            ),
          ),
        ),
        // The groove where the cover folds, on the spine's side.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0x00000000), Color(0x38000000), Color(0x1AFFFFFF), Color(0x00000000)],
              stops: [0.93, 0.955, 0.97, 1],
            ),
          ),
        ),
      ],
    );
  }
}

/// A closed book as a box seen in perspective, centred in its space. The
/// spine is on the right, as on a Japanese volume.
///
/// Only the spine and the front are drawn: [turn] goes from -90° (spine to
/// the viewer) to just short of 0° (cover to the viewer), where the other
/// sides never show.
class Book extends StatelessWidget {
  const Book({
    super.key,
    required this.height,
    required this.thickness,
    required this.turn,
    required this.shade,
    required this.spine,
    required this.front,
    this.onTap,
  });
  final double height;

  /// As a share of the height.
  final double thickness;

  /// Radians around the upright.
  final double turn;

  /// 0-1: how far the spine has fallen into shadow.
  final double shade;
  final Widget spine;
  final Widget front;
  final VoidCallback? onTap;

  /// Width of the cover for a height of 1.
  static const aspect = 0.7;

  /// How far away it is seen from, in heights.
  static const _distance = 4.0;

  /// How much larger than [height] the spine looks when it faces the viewer:
  /// it is half a cover's width nearer than the middle of the book.
  static const spineOnScale = _distance / (_distance - aspect / 2);

  @override
  Widget build(BuildContext context) {
    final w = height * aspect, d = height * thickness;
    final view = Matrix4.identity()
      ..setEntry(3, 2, -1 / (height * _distance))
      ..rotateY(turn);
    // Whether the cover has turned far enough to be seen.
    final frontShows = _distance * math.cos(turn) > thickness / 2;

    Widget face(Matrix4 place, double width, Widget child) => Transform(
      alignment: Alignment.center,
      transform: view.multiplied(place),
      child: SizedBox(
        width: width,
        height: height,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: child),
      ),
    );

    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        // Its shadow, as if it floated just above the page.
        Transform.translate(
          offset: Offset(0, height * 0.53),
          child: Container(
            width: w * 0.8,
            height: 2,
            decoration: BoxDecoration(
              boxShadow: [
                BoxShadow(color: Colors.black.withValues(alpha: 0.35 * shade), blurRadius: 14, spreadRadius: 3),
              ],
            ),
          ),
        ),
        face(
          Matrix4.rotationY(math.pi / 2).multiplied(Matrix4.translationValues(0, 0, w / 2)),
          d,
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.25 * shade)),
            child: FittedBox(fit: BoxFit.fill, child: spine),
          ),
        ),
        // Kept in the tree while hidden, so the cover is ready once it turns.
        Visibility.maintain(
          visible: frontShows,
          child: Semantics(
            button: true,
            label: 'Open',
            child: face(Matrix4.translationValues(0, 0, d / 2), w, front),
          ),
        ),
      ],
    );
  }
}
