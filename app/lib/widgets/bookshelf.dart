import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../library/library.dart';
import '../theme.dart';
import 'cover.dart';
import 'pulled_book.dart';

/// A series as it stands on the shelf.
class ShelfBook {
  const ShelfBook({
    required this.series,
    required this.label,
    this.fraction,
    this.canResume = false,
    this.newChapters = 0,
  });
  final Series series;

  /// Where the reader is in it, or how long it is.
  final String label;

  /// Share of the series read, if known.
  final double? fraction;
  final bool canResume;
  final int newChapters;
}

const _shelfHeight = 176.0;
const _gap = 1.5;

/// The library as books on floating shelves, spines out. Tapping one pulls it
/// out and turns it to show its cover ([PulledBookRoute]); its place on the
/// shelf stays empty until it is put back. A sliver.
class Bookshelf extends StatefulWidget {
  const Bookshelf({super.key, required this.books, required this.onOpen});
  final List<ShelfBook> books;

  /// Opens a series. Completes once the reader is back from it.
  final Future<void> Function(Series series, {bool resume}) onOpen;

  @override
  State<Bookshelf> createState() => _BookshelfState();
}

class _BookshelfState extends State<Bookshelf> {
  /// The spines on screen by series path, to find where a book goes back to:
  /// the order may have changed while it was out.
  final _spines = <String, _SpineState>{};

  /// Path of the series that is off the shelf.
  String? _out;

  Rect? _slot(String path) {
    final box = _spines[path]?.context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
  }

  Future<void> _pull(ShelfBook book, Color cloth) async {
    if (_out != null) return;
    final path = book.series.path;
    final slot = _slot(path);
    if (slot == null) return;
    final route = PulledBookRoute(
      book: book,
      cloth: cloth,
      spineSize: slot.size,
      slot: () => _slot(path),
      onOpen: widget.onOpen,
      veil: Theme.of(context).colorScheme.surface.withValues(alpha: 0.94),
      still: MediaQuery.disableAnimationsOf(context),
    );
    setState(() => _out = path);
    Navigator.push(context, route);
    await route.completed; // back in its place, not just on its way
    if (mounted) setState(() => _out = null);
  }

  @override
  Widget build(BuildContext context) {
    final widths = [for (final b in widget.books) spineWidth(b.series.chapterPaths.length)];
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          const margin = 10.0; // board showing past the books at each end
          final shelves = packShelves(widths, constraints.crossAxisExtent - margin * 2, _gap);
          return SliverList.builder(
            itemCount: shelves.length,
            itemBuilder: (context, i) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: _shelfHeight,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: margin),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      spacing: _gap,
                      children: [
                        for (final b in shelves[i])
                          _Spine(
                            key: ValueKey(widget.books[b].series.path),
                            shelf: this,
                            book: widget.books[b],
                            width: widths[b],
                          ),
                      ],
                    ),
                  ),
                ),
                const _Board(),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Longer series make thicker books, levelling off so a thousand chapters
/// still leave room for others.
double spineWidth(int chapters) => 34 + 24 * math.sqrt(math.min(1, chapters / 1000));

/// Fills shelves of [room] with books of [widths] in order. Returns the
/// indexes on each shelf.
List<List<int>> packShelves(List<double> widths, double room, double gap) {
  final shelves = <List<int>>[];
  var used = 0.0;
  for (var i = 0; i < widths.length; i++) {
    if (shelves.isEmpty || used + gap + widths[i] > room) {
      shelves.add([i]);
      used = widths[i];
    } else {
      shelves.last.add(i);
      used += gap + widths[i];
    }
  }
  return shelves;
}

/// A number that stays the same for a title, for small differences between books.
int _steady(String title) => title.codeUnits.fold(7, (h, c) => (h * 31 + c) & 0x3FFFFFFF);

class _Spine extends StatefulWidget {
  const _Spine({super.key, required this.shelf, required this.book, required this.width});
  final _BookshelfState shelf;
  final ShelfBook book;
  final double width;

  @override
  State<_Spine> createState() => _SpineState();
}

class _SpineState extends State<_Spine> {
  late double? _hue = CoverCache.knownHue(_cover);
  String get _cover => widget.book.series.chapterPaths.first;
  String get _path => widget.book.series.path;

  @override
  void initState() {
    super.initState();
    widget.shelf._spines[_path] = this; // the key is the path, so it never changes
    CoverCache.hue(_cover).then((hue) {
      if (mounted && hue != _hue) setState(() => _hue = hue);
    });
  }

  @override
  void dispose() {
    if (widget.shelf._spines[_path] == this) widget.shelf._spines.remove(_path);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final name = book.series.name;
    final seed = _steady(name);
    final cloth = clothColor(_hue, seed, Theme.of(context).brightness);
    void pull() => widget.shelf._pull(book, cloth);
    return Visibility(
      visible: widget.shelf._out != _path,
      maintainState: true,
      maintainAnimation: true,
      maintainSize: true,
      child: Semantics(
        button: true,
        label: '$name, ${book.label}${book.newChapters > 0 ? ', ${book.newChapters} new' : ''}',
        excludeSemantics: true,
        onTap: pull,
        child: SizedBox(
          width: widget.width,
          height: _shelfHeight * (0.84 + (seed >> 4) % 13 / 100),
          child: Stack(
            fit: StackFit.expand,
            children: [
              BookSpine(title: name, cloth: cloth, newChapters: book.newChapters),
              Material(
                type: MaterialType.transparency,
                child: InkWell(onTap: pull),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The spine of a clothbound book: two rules and the title running down it.
class BookSpine extends StatelessWidget {
  const BookSpine({super.key, required this.title, required this.cloth, this.newChapters = 0});
  final String title;
  final Color cloth;
  final int newChapters;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rule = Container(height: 1, color: clothInk.withValues(alpha: 0.5));
    return DecoratedBox(
      decoration: BoxDecoration(color: cloth, borderRadius: BorderRadius.circular(2)),
      child: DecoratedBox(
        // Light from the left over a slightly rounded back.
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(2),
          gradient: const LinearGradient(
            colors: [Color(0x1A000000), Color(0x1FFFFFFF), Color(0x00FFFFFF), Color(0x33000000)],
            stops: [0, 0.2, 0.55, 1],
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 9),
            rule,
            Expanded(
              child: RotatedBox(
                quarterTurns: 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  child: Center(
                    // The spine can't grow with the text.
                    child: MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.15,
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(color: clothInk, fontSize: 13, height: 1.15),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (newChapters > 0)
              Container(
                color: theme.colorScheme.tertiaryContainer,
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '+$newChapters',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onTertiaryContainer,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              )
            else
              rule,
            const SizedBox(height: 9),
          ],
        ),
      ),
    );
  }
}

/// A plank of driftwood with its shadow on the wall below.
class _Board extends StatelessWidget {
  const _Board();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dusk = scheme.brightness == Brightness.dark;
    final wood = Color.alphaBlend(scheme.tertiary.withValues(alpha: dusk ? 0.34 : 0.28), scheme.surfaceContainerHighest);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 8,
          decoration: BoxDecoration(
            color: wood,
            border: Border(top: BorderSide(color: Color.lerp(wood, Colors.white, dusk ? 0.12 : 0.4)!)),
          ),
        ),
        Container(
          height: 9,
          margin: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black.withValues(alpha: dusk ? 0.35 : 0.14), Colors.black.withValues(alpha: 0)],
            ),
          ),
        ),
        const SizedBox(height: 10),
      ],
    );
  }
}
