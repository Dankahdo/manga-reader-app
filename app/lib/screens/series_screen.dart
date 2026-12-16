import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../library/arcs.dart';
import '../library/cbz.dart';
import '../library/library.dart';
import '../library/store.dart';
import '../widgets/scroll_to_top.dart';
import '../widgets/seaside.dart';
import 'arcs_screen.dart';
import 'cover_picker_screen.dart';
import 'new_chapters_dialog.dart';
import 'reader_screen.dart';

/// Fixed sizes in the chapter list, so the screen can open scrolled to the
/// current chapter without building everything above it.
const _tileExtent = 73.0; // list tile 72 + divider 1
const _headerExtent = 44.0;
const _gridColumns = 10;
const _gridSpacing = 4.0;
const _gridPadding = 8.0;

class SeriesScreen extends StatefulWidget {
  const SeriesScreen({super.key, required this.series, required this.store, this.resume = false});
  final Series series;
  final AppStore store;

  /// Open the reader at the last chapter read as soon as the chapters load
  /// (from the library's "Continue reading" row).
  final bool resume;

  @override
  State<SeriesScreen> createState() => _SeriesScreenState();
}

class _SeriesScreenState extends State<SeriesScreen> {
  /// Always in reading order; the newest-first view only changes how it is shown.
  List<CbzInfo>? _chapters;

  /// Made once the chapters are in, starting at the current chapter.
  ScrollController? _scroll;

  /// The series as on disk; changes when new chapters are downloaded.
  late Series _series = widget.series;

  /// How the chapters were last laid out, to scroll to one of them.
  ({List<ArcSegment> segments, bool grid, double width, double height})? _layout;

  /// Chapter just jumped to, shown highlighted for a moment.
  int? _flash;
  Timer? _flashTimer;

  AppStore get _store => widget.store;
  String get _seriesPath => _series.path;

  @override
  void initState() {
    super.initState();
    // Everything here now counts as seen for the "new chapters" badge.
    _store.setSeenChapters(_seriesPath, _series.chapterPaths.length);
    loadChapters(_series.chapterPaths, cacheKey: _seriesPath).then((c) {
      if (!mounted) return;
      setState(() => _chapters = c);
      if (widget.resume) {
        if (_resumePoint(c) case (final i, final page) when c[i].pages.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _open(i, page: page);
          });
        }
      }
    });
  }

  @override
  void dispose() {
    _scroll?.dispose();
    _flashTimer?.cancel();
    super.dispose();
  }

  int _lastIndex(List<CbzInfo> chapters) {
    final last = _store.lastChapter(_seriesPath);
    return last == null ? -1 : chapters.indexWhere((c) => c.key == last);
  }

  /// Where Continue picks up: the last chapter opened, at its saved page, or
  /// the start of the next one once that chapter was read to the end (rather
  /// than its last page again). Null if nothing was read yet.
  (int, int)? _resumePoint(List<CbzInfo> chapters) {
    final i = _lastIndex(chapters);
    if (i < 0) return null;
    final next = i + 1;
    if (next < chapters.length &&
        chapters[next].pages.isNotEmpty &&
        _store.isFinished(chapters[i].key, series: _seriesPath)) {
      return (next, 0);
    }
    return (i, _store.savedPage(chapters[i].key) ?? 0);
  }

  Future<void> _open(int index, {int? page}) async {
    final chapter = _chapters![index];
    // Resume where we left off, unless the chapter was finished: then start over.
    final start =
        page ?? (_store.isFinished(chapter.key, series: _seriesPath) ? 0 : _store.savedPage(chapter.key) ?? 0);
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ReaderScreen(series: _series, chapters: _chapters!, chapterIndex: index, initialPage: start, store: _store),
      ),
    );
    if (mounted) setState(() {}); // refresh progress marks and bookmarks
  }

  Future<void> _toggleBookmark(int index, {bool announce = false}) async {
    final chapter = _chapters![index];
    final added = await _store.toggleBookmark(_seriesPath, chapter.key);
    if (!mounted) return;
    setState(() {});
    if (announce) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('${added ? 'Bookmarked' : 'Removed bookmark'}: ${chapter.displayTitle}'),
            duration: const Duration(milliseconds: 1500),
          ),
        );
    }
  }

  /// Long-press menu for a chapter.
  Future<void> _chapterActions(int index) async {
    final chapters = _chapters!;
    final chapter = chapters[index];
    final bookmarked = _store.isBookmarked(_seriesPath, chapter.key);
    final action = await showModalBottomSheet<_ChapterAction>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(chapter.displayTitle, style: Theme.of(context).textTheme.titleMedium),
              subtitle: Text('Chapter ${chapterLabel(chapter, index)}'),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(bookmarked ? Icons.bookmark_remove : Icons.bookmark_add_outlined),
              title: Text(bookmarked ? 'Remove bookmark' : 'Bookmark'),
              onTap: () => Navigator.pop(context, _ChapterAction.bookmark),
            ),
            ListTile(
              leading: const Icon(Icons.check_circle_outline),
              title: const Text('Mark as read'),
              enabled: chapter.pages.isNotEmpty,
              onTap: () => Navigator.pop(context, _ChapterAction.read),
            ),
            ListTile(
              leading: const Icon(Icons.radio_button_unchecked),
              title: const Text('Mark as unread'),
              onTap: () => Navigator.pop(context, _ChapterAction.unread),
            ),
            if (index > 0)
              ListTile(
                leading: const Icon(Icons.done_all),
                title: Text('Mark read up to here (${index + 1} chapters)'),
                onTap: () => Navigator.pop(context, _ChapterAction.readUpTo),
              ),
            if (index < chapters.length - 1)
              ListTile(
                leading: const Icon(Icons.remove_done),
                title: Text('Mark unread from here on (${chapters.length - index} chapters)'),
                onTap: () => Navigator.pop(context, _ChapterAction.unreadFrom),
              ),
          ],
        ),
      ),
    );
    if (action == null) return;
    switch (action) {
      case _ChapterAction.bookmark:
        await _toggleBookmark(index, announce: true);
        return;
      case _ChapterAction.read:
        await _store.markRead(chapter.key, chapter.pages.length);
      case _ChapterAction.unread:
        await _store.markUnread(chapter.key, series: _seriesPath);
      case _ChapterAction.readUpTo:
        await _store.markReadMany(_seriesPath, [
          for (final c in chapters.take(index + 1))
            if (c.pages.isNotEmpty) c.key,
        ]);
      case _ChapterAction.unreadFrom:
        await _store.markUnreadMany(_seriesPath, chapters.skip(index).map((c) => c.key));
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final chapters = _chapters;
    final lastIndex = chapters == null ? -1 : _lastIndex(chapters);
    final newestFirst = _store.chaptersNewestFirst;
    final grid = _store.chapterGrid;
    final showArcs = _store.showArcs;
    final marks = _store.bookmarks(_seriesPath);
    final bookmarked = chapters == null
        ? const <int>[]
        : [
            for (var i = 0; i < chapters.length; i++)
              if (marks.contains(chapters[i].key)) i,
          ];

    return Scaffold(
      floatingActionButtonLocation: _store.leftHanded ? FloatingActionButtonLocation.startFloat : null,
      appBar: AppBar(
        title: Text(_series.name),
        actions: [
          IconButton(
            tooltip: 'Go to chapter',
            icon: const Icon(Icons.tag),
            onPressed: chapters == null || chapters.isEmpty ? null : _goToChapter,
          ),
          if (bookmarked.isNotEmpty)
            PopupMenuButton<int>(
              tooltip: 'Bookmarks',
              icon: const Icon(Icons.bookmarks_outlined),
              onSelected: _open,
              itemBuilder: (_) => [
                for (final i in bookmarked)
                  PopupMenuItem(
                    value: i,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.bookmark),
                      title: Text(chapters![i].displayTitle),
                    ),
                  ),
              ],
            ),
          IconButton(
            tooltip: newestFirst ? 'Newest first (tap for oldest first)' : 'Oldest first (tap for newest first)',
            icon: Icon(newestFirst ? Icons.arrow_upward : Icons.arrow_downward),
            onPressed: () async {
              await _store.setChaptersNewestFirst(!newestFirst);
              setState(() {});
            },
          ),
          IconButton(
            tooltip: grid ? 'Show as list' : 'Show as grid',
            icon: Icon(grid ? Icons.view_list : Icons.grid_view),
            onPressed: () async {
              await _store.setChapterGrid(!grid);
              setState(() {});
            },
          ),
          PopupMenuButton<_ArcAction>(
            tooltip: 'Arcs',
            icon: Icon(Icons.segment, color: showArcs ? Theme.of(context).colorScheme.primary : null),
            enabled: chapters != null && chapters.isNotEmpty,
            onSelected: (action) async {
              switch (action) {
                case _ArcAction.toggle:
                  await _store.setShowArcs(!showArcs);
                  setState(() {});
                case _ArcAction.edit:
                  await _editArcs();
              }
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem(value: _ArcAction.toggle, checked: showArcs, child: const Text('Highlight arcs')),
              const PopupMenuItem(
                value: _ArcAction.edit,
                child: ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.edit), title: Text('Edit arcs…')),
              ),
            ],
          ),
          PopupMenuButton<void Function()>(
            tooltip: 'More',
            enabled: chapters != null,
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _chooseCover,
                child: const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.image_outlined),
                  title: Text('Choose cover…'),
                ),
              ),
              PopupMenuItem(
                value: _checkForNew,
                // A one-file series has no folder to download chapters into.
                enabled: FileSystemEntity.isDirectorySync(_seriesPath),
                child: const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.cloud_download_outlined),
                  title: Text('Check for new chapters'),
                ),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: chapters == null || chapters.isEmpty
          ? null
          : FloatingActionButton.extended(
              icon: const Icon(Icons.play_arrow),
              label: Text(lastIndex >= 0 ? 'Continue' : 'Start reading'),
              onPressed: () => switch (_resumePoint(chapters)) {
                (final i, final page) => _open(i, page: page),
                null => _open(0),
              },
            ),
      body: Seaside(
        child: chapters == null
            ? const Center(child: CircularProgressIndicator())
            : _body(chapters, lastIndex, marks),
      ),
    );
  }

  /// Asks for a chapter number and scrolls to that chapter.
  Future<void> _goToChapter() async {
    final chapters = _chapters!;
    final index = await showDialog<int>(
      context: context,
      builder: (_) => _GoToChapterDialog(chapters: chapters),
    );
    if (index == null || !mounted) return;
    final layout = _layout, scroll = _scroll;
    if (layout != null && scroll != null && scroll.hasClients) {
      final target = _offsetOf(index, layout.segments, layout.grid, layout.width) - layout.height / 3;
      scroll.animateTo(
        target.clamp(0, scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    }
    setState(() => _flash = index);
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  Future<void> _chooseCover() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => CoverPickerScreen(series: _series, store: _store, chapters: _chapters),
      ),
    );
    if (changed != true || !mounted) return;
    // The cover isn't shown on this screen, so say so.
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Cover changed'), duration: Duration(milliseconds: 1500)));
  }

  Future<void> _checkForNew() async {
    final saved = await checkForNewChapters(context, series: _series, chapters: _chapters!, store: _store);
    if (!saved || !mounted) return;
    final series = rescanSeries(_series);
    final chapters = await loadChapters(series.chapterPaths, cacheKey: series.path);
    if (!mounted) return;
    // They're new to the library badge only until seen here, which is now.
    await _store.setSeenChapters(series.path, series.chapterPaths.length);
    setState(() {
      _series = series;
      _chapters = chapters;
    });
  }

  Future<void> _editArcs() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ArcsScreen(series: _series, chapters: _chapters!, store: _store),
      ),
    );
    // Just made some arcs: show them.
    if (_store.arcs(_seriesPath).isNotEmpty && !_store.showArcs) await _store.setShowArcs(true);
    if (mounted) setState(() {});
  }

  /// The chapters in display order, split into a section per arc when arcs
  /// are highlighted (chapters outside any arc form plain sections).
  Widget _body(List<CbzInfo> chapters, int lastIndex, Set<String> marks) {
    final n = chapters.length;
    final order = _store.chaptersNewestFirst ? [for (var i = n - 1; i >= 0; i--) i] : [for (var i = 0; i < n; i++) i];
    final arcs = _store.showArcs ? _store.arcs(_seriesPath) : const <Arc>[];
    final segments = arcSegments(order, arcOfChapters(arcs, chapters));
    final grid = _store.chapterGrid;

    return LayoutBuilder(
      builder: (context, box) {
        // First build with chapters: start scrolled so the current chapter sits
        // a third of the way down.
        _layout = (segments: segments, grid: grid, width: box.maxWidth, height: box.maxHeight);
        _scroll ??= ScrollController(
          initialScrollOffset: lastIndex < 0
              ? 0
              : math.max(0, _offsetOf(lastIndex, segments, grid, box.maxWidth) - box.maxHeight / 3),
        );
        return ScrollToTop(
          controller: _scroll!,
          // Above the Continue button.
          padding: const EdgeInsets.only(left: 16, right: 16, bottom: 84),
          left: _store.leftHanded,
          child: _chapterList(chapters, lastIndex, marks, arcs, segments, grid),
        );
      },
    );
  }

  /// Where chapter [index] starts in the scroll view, from the fixed sizes.
  double _offsetOf(int index, List<ArcSegment> segments, bool grid, double width) {
    final cell = (width - 2 * _gridPadding - (_gridColumns - 1) * _gridSpacing) / _gridColumns;
    double gridHeight(int count) {
      final rows = (count + _gridColumns - 1) ~/ _gridColumns;
      return rows * cell + math.max(0, rows - 1) * _gridSpacing + _gridPadding;
    }

    var offset = grid ? _gridPadding : 0.0;
    for (final seg in segments) {
      if (seg.arc != null) offset += _headerExtent;
      final pos = seg.chapters.indexOf(index);
      if (pos >= 0) {
        return offset + (grid ? (pos ~/ _gridColumns) * (cell + _gridSpacing) : pos * _tileExtent);
      }
      offset += grid ? gridHeight(seg.chapters.length) : seg.chapters.length * _tileExtent;
    }
    return 0;
  }

  Widget _chapterList(
    List<CbzInfo> chapters,
    int lastIndex,
    Set<String> marks,
    List<Arc> arcs,
    List<ArcSegment> segments,
    bool grid,
  ) {
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        if (grid) const SliverToBoxAdapter(child: SizedBox(height: _gridPadding)),
        for (final seg in segments) ...[
          if (seg.arc != null)
            SliverToBoxAdapter(
              child: SizedBox(
                height: _headerExtent,
                child: _ArcHeader(arc: arcs[seg.arc!], count: seg.chapters.length),
              ),
            ),
          if (grid)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(_gridPadding, 0, _gridPadding, _gridPadding),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: _gridColumns,
                  mainAxisSpacing: _gridSpacing,
                  crossAxisSpacing: _gridSpacing,
                ),
                itemCount: seg.chapters.length,
                itemBuilder: (context, pos) {
                  final i = seg.chapters[pos];
                  return _ChapterCell(
                    info: chapters[i],
                    label: chapterLabel(chapters[i], i),
                    store: _store,
                    seriesPath: _seriesPath,
                    flash: i == _flash,
                    isLast: i == lastIndex,
                    bookmarked: marks.contains(chapters[i].key),
                    arcColor: seg.arc == null ? null : arcs[seg.arc!].colorValue,
                    onTap: chapters[i].pages.isEmpty ? null : () => _open(i),
                    onLongPress: () => _chapterActions(i),
                  );
                },
              ),
            )
          else
            SliverFixedExtentList.builder(
              itemExtent: _tileExtent,
              itemCount: seg.chapters.length,
              itemBuilder: (context, pos) {
                final i = seg.chapters[pos];
                Widget tile = _ChapterTile(
                  info: chapters[i],
                  store: _store,
                  seriesPath: _seriesPath,
                  isLast: i == lastIndex,
                  bookmarked: marks.contains(chapters[i].key),
                  onTap: chapters[i].pages.isEmpty ? null : () => _open(i),
                  onLongPress: () => _chapterActions(i),
                  onBookmark: () => _toggleBookmark(i),
                );
                if (i == _flash) {
                  tile = Material(color: Theme.of(context).colorScheme.secondaryContainer, child: tile);
                } else if (seg.arc != null) {
                  final color = arcs[seg.arc!].colorValue;
                  // A Material (not a plain coloured box) so the tile's tap ripple still shows.
                  tile = Material(
                    color: color.withValues(alpha: 0.06),
                    shape: Border(left: BorderSide(color: color, width: 4)),
                    child: tile,
                  );
                }
                return Column(
                  children: [
                    Expanded(child: Center(child: tile)),
                    const Divider(height: 1),
                  ],
                );
              },
            ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 88)), // room for the button
      ],
    );
  }
}

/// Asks for a chapter number; pops with that chapter's index.
class _GoToChapterDialog extends StatefulWidget {
  const _GoToChapterDialog({required this.chapters});
  final List<CbzInfo> chapters;

  @override
  State<_GoToChapterDialog> createState() => _GoToChapterDialogState();
}

class _GoToChapterDialogState extends State<_GoToChapterDialog> {
  final _number = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  void _submit() {
    final i = findChapter(widget.chapters, _number.text);
    if (i == null) {
      setState(() => _error = 'No chapter ${_number.text.trim()}');
    } else {
      Navigator.pop(context, i);
    }
  }

  @override
  Widget build(BuildContext context) {
    final chapters = widget.chapters;
    return AlertDialog(
      title: const Text('Go to chapter'),
      content: TextField(
        controller: _number,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: 'Chapter number',
          hintText: '${chapterLabel(chapters.first, 0)}–${chapterLabel(chapters.last, chapters.length - 1)}',
          errorText: _error,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Go')),
      ],
    );
  }
}

enum _ArcAction { toggle, edit }

enum _ChapterAction { bookmark, read, unread, readUpTo, unreadFrom }

/// Title row above an arc's chapters.
class _ArcHeader extends StatelessWidget {
  const _ArcHeader({required this.arc, required this.count});
  final Arc arc;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = arc.colorValue;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Container(
            width: 4,
            height: 20,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              arc.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // The bar carries the colour; tinted text would be too faint by day.
              style: theme.textTheme.titleMedium,
            ),
          ),
          Text(count == 1 ? '1 chapter' : '$count chapters', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _ChapterTile extends StatelessWidget {
  const _ChapterTile({
    required this.info,
    required this.store,
    required this.seriesPath,
    required this.isLast,
    required this.bookmarked,
    required this.onBookmark,
    required this.onLongPress,
    this.onTap,
  });
  final CbzInfo info;
  final AppStore store;
  final String seriesPath;
  final bool isLast;
  final bool bookmarked;
  final VoidCallback onBookmark;
  final VoidCallback onLongPress;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final page = store.savedPage(info.key);
    final finished = store.isFinished(info.key, series: seriesPath);
    final String subtitle;
    final Widget icon;
    if (info.error != null) {
      subtitle = info.error!;
      icon = Icon(Icons.error_outline, color: scheme.error);
    } else if (finished) {
      subtitle = '${info.pages.length} pages · read';
      icon = Icon(Icons.check_circle, color: scheme.primary);
    } else if (page != null && page > 0) {
      subtitle = '${info.pages.length} pages · page ${page + 1}';
      icon = Icon(Icons.timelapse, color: scheme.primary);
    } else {
      subtitle = '${info.pages.length} pages';
      icon = const Icon(Icons.radio_button_unchecked);
    }
    return ListTile(
      leading: icon,
      title: Text(
        info.displayTitle,
        style: TextStyle(color: finished ? scheme.onSurfaceVariant : null, fontWeight: isLast ? FontWeight.bold : null),
      ),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: IconButton(
        tooltip: bookmarked ? 'Remove bookmark' : 'Bookmark',
        icon: Icon(bookmarked ? Icons.bookmark : Icons.bookmark_border, color: bookmarked ? scheme.tertiary : null),
        onPressed: onBookmark,
      ),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

/// One chapter in the grid: its number, coloured by progress.
/// Tap opens it, long-press shows its actions.
class _ChapterCell extends StatelessWidget {
  const _ChapterCell({
    required this.info,
    required this.label,
    required this.store,
    required this.seriesPath,
    this.flash = false,
    required this.isLast,
    required this.bookmarked,
    required this.onLongPress,
    this.arcColor,
    this.onTap,
  });
  final CbzInfo info;
  final String label;
  final AppStore store;
  final String seriesPath;

  /// Just jumped to: highlighted for a moment.
  final bool flash;
  final bool isLast;
  final bool bookmarked;

  /// Colour of the arc the chapter is in, shown as a bar along the bottom.
  final Color? arcColor;
  final VoidCallback onLongPress;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final page = store.savedPage(info.key);
    final finished = store.isFinished(info.key, series: seriesPath);
    final (Color bg, Color fg) = flash
        ? (scheme.secondary, scheme.onSecondary)
        : info.error != null
        ? (scheme.errorContainer, scheme.onErrorContainer)
        : finished
        ? (scheme.surfaceContainerHighest, scheme.onSurfaceVariant.withValues(alpha: 0.6))
        : page != null && page > 0
        ? (scheme.primaryContainer, scheme.onPrimaryContainer)
        : (scheme.surfaceContainer, scheme.onSurface);
    return Tooltip(
      message: info.displayTitle,
      // Long-press opens the chapter's actions; the title shows on hover.
      triggerMode: TooltipTriggerMode.manual,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: isLast ? BorderSide(color: scheme.primary, width: 2) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Stack(
            children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      style: TextStyle(color: fg, fontWeight: isLast ? FontWeight.bold : FontWeight.w500),
                    ),
                  ),
                ),
              ),
              if (arcColor != null)
                Positioned(left: 0, right: 0, bottom: 0, height: 3, child: ColoredBox(color: arcColor!)),
              if (bookmarked)
                Positioned(top: 0, right: 1, child: Icon(Icons.bookmark, size: 10, color: scheme.tertiary)),
            ],
          ),
        ),
      ),
    );
  }
}
