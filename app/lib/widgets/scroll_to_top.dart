import 'package:material_ui/material_ui.dart';

/// Wraps a scroll view and shows a small "back to top" button once it is
/// scrolled down more than a screen. Tapping it scrolls back to the top.
class ScrollToTop extends StatefulWidget {
  const ScrollToTop({
    super.key,
    required this.controller,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.left = false,
  });

  /// The scroll view's controller.
  final ScrollController controller;
  final Widget child;

  /// Space between the button and its bottom corner, e.g. to sit above a
  /// floating action button.
  final EdgeInsets padding;

  /// In the bottom left corner instead of the right, for left-handed use.
  final bool left;

  @override
  State<ScrollToTop> createState() => _ScrollToTopState();
}

class _ScrollToTopState extends State<ScrollToTop> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_update);
    // A view that opens already scrolled down (series screen) shows it at once.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _update();
    });
  }

  @override
  void didUpdateWidget(ScrollToTop old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_update);
      widget.controller.addListener(_update);
      _update();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_update);
    super.dispose();
  }

  void _update() {
    final c = widget.controller;
    final visible = c.hasClients && c.positions.length == 1 && c.offset > c.position.viewportDimension;
    if (visible != _visible) setState(() => _visible = visible);
  }

  void _toTop() {
    final c = widget.controller;
    if (!c.hasClients) return;
    // From far down, jump most of the way first so the animation stays short.
    final screen = c.position.viewportDimension;
    if (c.offset > 4 * screen) c.jumpTo(4 * screen);
    c.animateTo(0, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        Positioned(
          left: widget.left ? widget.padding.left : null,
          right: widget.left ? null : widget.padding.right,
          bottom: widget.padding.bottom,
          child: IgnorePointer(
            ignoring: !_visible,
            child: AnimatedScale(
              scale: _visible ? 1 : 0,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              child: FloatingActionButton.small(
                heroTag: null, // screens may have their own FAB
                tooltip: 'Back to top',
                onPressed: _toTop,
                child: const Icon(Icons.vertical_align_top),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
