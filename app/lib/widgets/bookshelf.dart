import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../library/cbz.dart' show CoverRef;
import '../library/library.dart';
import '../theme.dart';
import 'cover.dart';
import 'pulled_book.dart';

/// A series as it stands on the shelf.
class ShelfBook {
  const ShelfBook({
    required this.series,
    required this.cover,
    required this.label,
    this.fraction,
    this.canResume = false,
    this.newChapters = 0,
  });
  final Series series;
  final CoverRef cover;

  /// Where the reader is in it, or how long it is.
  final String label;

  /// Share of the series read, if known.
  final double? fraction;
  final bool canResume;
  final int newChapters;
}

const _shelfHeight = 192.0;
const _gap = 1.5;

/// The library as books on floating shelves, spines out. Tapping one pulls it
/// out and turns it to show its cover ([PulledBookRoute]); its place on the
/// shelf stays empty until it is put back. A sliver.
class Bookshelf extends StatefulWidget {
  const Bookshelf({super.key, required this.books, required this.onOpen, required this.onChangeCover});
  final List<ShelfBook> books;

  /// Opens a series. Completes once the reader is back from it.
  final Future<void> Function(Series series, {bool resume}) onOpen;

  /// Lets the reader pick another cover for a series.
  final void Function(Series series) onChangeCover;

  @override
  State<Bookshelf> createState() => _BookshelfState();
}

class _BookshelfState extends State<Bookshelf> {
  /// The spines on screen by series path, to find where a book goes back to:
  /// the order may have changed while it was out.
  final _spines = <String, _SpineState>{};

  /// Path of the series that is off the shelf.
  String? _out;

  /// Counts up when a spine has new looks, so a book that is out changes too.
  final _restyled = ValueNotifier(0);

  Rect? _slot(String path) {
    final box = _spines[path]?.context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
  }

  Future<void> _pull(String path) async {
    final spine = _spines[path], slot = _slot(path);
    if (_out != null || spine == null || slot == null) return;
    var looks = (spine.widget.book, spine._binding);
    final route = PulledBookRoute(
      // As it is on the shelf now, or was last, if it has left the list.
      looks: () => looks = switch (_spines[path]) {
        final spine? => (spine.widget.book, spine._binding),
        null => looks,
      },
      restyled: _restyled,
      spineSize: slot.size,
      slot: () => _slot(path),
      onOpen: widget.onOpen,
      onChangeCover: widget.onChangeCover,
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
  late CoverColors? _colors = CoverCache.knownColors(widget.book.cover);

  /// As last built.
  late Binding _binding;
  String get _path => widget.book.series.path;

  @override
  void initState() {
    super.initState();
    widget.shelf._spines[_path] = this; // the key is the path, so it never changes
    _loadColors();
  }

  @override
  void didUpdateWidget(_Spine old) {
    super.didUpdateWidget(old);
    if (old.book.cover != widget.book.cover) _loadColors();
  }

  Future<void> _loadColors() async {
    final cover = widget.book.cover;
    final colors = await CoverCache.colors(cover);
    // Already drawn with them (known when the spine was made): nothing to redo.
    if (!mounted || cover != widget.book.cover || identical(colors, _colors)) return;
    setState(() => _colors = colors);
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.shelf._restyled.value++);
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
    final brightness = Theme.of(context).brightness;
    final binding = _binding = Binding(
      cloth: clothColor(_colors?.main, seed, brightness),
      accent: clothAccent(_colors?.accent, brightness),
      style: BindingStyle.values[(seed >> 8) % BindingStyle.values.length],
      art: _colors ?? const CoverColors(),
    );
    void pull() => widget.shelf._pull(_path);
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
              BookSpine(book: book, binding: binding),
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

/// How a spine is decorated around its title.
enum BindingStyle {
  /// A thin line at each end.
  ruled,

  /// A broad band at each end.
  banded,

  /// The title on a pasted paper label.
  labelled,
}

/// What a book is bound in.
class Binding {
  const Binding({required this.cloth, required this.accent, required this.style, required this.art});
  final Color cloth;
  final Color accent;
  final BindingStyle style;

  /// Says which part of the cover to show.
  final CoverColors art;
}

/// The spine of a clothbound book: a piece of its cover at the top, like the
/// picture on a manga volume's spine, and the title running down the cloth.
class BookSpine extends StatelessWidget {
  const BookSpine({super.key, required this.book, required this.binding});
  final ShelfBook book;
  final Binding binding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Binding(:cloth, :accent, :style) = binding;
    final labelled = style == BindingStyle.labelled;
    final (paper, ink) = clothLabel(cloth, accent, theme.brightness);
    final name = book.series.name;
    // Long titles in smaller letters, on three lines if the book is thick enough.
    final long = name.length > 18;
    final lines = long && spineWidth(book.series.chapterPaths.length) >= 44 ? 3 : 2;

    Widget title = RotatedBox(
      quarterTurns: 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        child: Center(
          // The spine can't grow with the text.
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.15,
            child: Text(
              name,
              maxLines: lines,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: labelled ? ink : clothInk,
                fontSize: long ? 11.5 : 13,
                height: 1.12,
              ),
            ),
          ),
        ),
      ),
    );
    if (labelled) {
      title = Padding(
        padding: const EdgeInsets.fromLTRB(3, 5, 3, 0),
        child: DecoratedBox(
          decoration: BoxDecoration(color: paper, borderRadius: BorderRadius.circular(1.5)),
          child: title,
        ),
      );
    }
    final end = switch (style) {
      BindingStyle.ruled => Container(height: 1, color: accent),
      BindingStyle.banded => Container(height: 6, color: accent),
      BindingStyle.labelled => const SizedBox.shrink(),
    };

    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        // Light from the left over a slightly rounded back.
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0x1A000000), Color(0x1FFFFFFF), Color(0x00FFFFFF), Color(0x33000000)],
            stops: [0, 0.2, 0.55, 1],
          ),
        ),
        child: ColoredBox(
          color: cloth,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: Cover(
                  cover: book.cover,
                  alignment: binding.art.alignment(1),
                  cacheWidth: 180,
                  placeholder: const ColoredBox(color: Color(0x1A000000)),
                ),
              ),
              Container(height: 2, color: accent),
              if (!labelled) const SizedBox(height: 3),
              Expanded(child: title),
              if (book.newChapters > 0)
                Container(
                  color: theme.colorScheme.tertiaryContainer,
                  margin: const EdgeInsets.only(top: 4),
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '+${book.newChapters}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onTertiaryContainer,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                )
              else
                end,
              const SizedBox(height: 7),
            ],
          ),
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
