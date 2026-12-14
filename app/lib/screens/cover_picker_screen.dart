import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../library/cbz.dart';
import '../library/library.dart';
import '../library/store.dart';

/// Picks a title's cover from its own pages, one chapter at a time. Pops true
/// once the cover was changed.
class CoverPickerScreen extends StatefulWidget {
  const CoverPickerScreen({super.key, required this.series, required this.store, this.chapters});
  final Series series;
  final AppStore store;

  /// The series' chapters if they are already loaded.
  final List<CbzInfo>? chapters;

  @override
  State<CoverPickerScreen> createState() => _CoverPickerScreenState();
}

class _CoverPickerScreenState extends State<CoverPickerScreen> {
  List<CbzInfo>? _chapters;
  int _index = 0;
  late final CoverRef? _chosen = widget.store.cover(widget.series.path);

  @override
  void initState() {
    super.initState();
    if (widget.chapters case final chapters?) {
      _show(chapters);
    } else {
      loadChapters(widget.series.chapterPaths, cacheKey: widget.series.path).then((chapters) {
        if (mounted) setState(() => _show(chapters));
      });
    }
  }

  /// Starts at the chapter the current cover was picked from.
  void _show(List<CbzInfo> chapters) {
    _chapters = chapters;
    final chosen = _chosen;
    if (chosen == null) return;
    _index = math.max(0, chapters.indexWhere((c) => c.path == chosen.path && c.pages.contains(chosen.page)));
  }

  Future<void> _pick(CoverRef? cover) async {
    await widget.store.setCover(widget.series.path, cover);
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _chooseChapter() async {
    const extent = 52.0;
    final chapters = _chapters!;
    final scroll = ScrollController(initialScrollOffset: math.max(0, _index - 2) * extent);
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListView.builder(
        controller: scroll,
        itemExtent: extent,
        itemCount: chapters.length,
        itemBuilder: (context, i) => ListTile(
          selected: i == _index,
          title: Text(chapters[i].displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () => Navigator.pop(context, i),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _index = picked);
  }

  @override
  Widget build(BuildContext context) {
    final chapters = _chapters;
    final ready = chapters != null && chapters.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Choose a cover'),
        actions: [
          if (_chosen != null) TextButton(onPressed: () => _pick(null), child: const Text('Use default')),
          const SizedBox(width: 8),
        ],
        bottom: !ready
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Previous chapter',
                      icon: const Icon(Icons.chevron_left),
                      onPressed: _index > 0 ? () => setState(() => _index--) : null,
                    ),
                    Expanded(
                      child: TextButton(
                        onPressed: _chooseChapter,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Text(
                                chapters[_index].displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const Icon(Icons.arrow_drop_down),
                          ],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Next chapter',
                      icon: const Icon(Icons.chevron_right),
                      onPressed: _index < chapters.length - 1 ? () => setState(() => _index++) : null,
                    ),
                  ],
                ),
              ),
      ),
      body: chapters == null
          ? const Center(child: CircularProgressIndicator())
          : !ready || chapters[_index].pages.isEmpty
          ? const Center(child: Text('No pages here'))
          : _pages(chapters[_index]),
    );
  }

  Widget _pages(CbzInfo chapter) {
    return GridView.builder(
      key: ValueKey(chapter.key), // a new chapter starts at its top
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12) + EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 150,
        childAspectRatio: 0.7,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: chapter.entries.length,
      itemBuilder: (context, i) {
        final CoverRef cover = (path: chapter.path, page: chapter.entries[i].name);
        return _PageTile(
          path: chapter.path,
          entry: chapter.entries[i],
          number: i + 1,
          chosen: cover == _chosen,
          onTap: () => _pick(cover),
        );
      },
    );
  }
}

class _PageTile extends StatefulWidget {
  const _PageTile({
    required this.path,
    required this.entry,
    required this.number,
    required this.chosen,
    required this.onTap,
  });
  final String path;
  final PageEntry entry;
  final int number;
  final bool chosen;
  final VoidCallback onTap;

  @override
  State<_PageTile> createState() => _PageTileState();
}

class _PageTileState extends State<_PageTile> {
  /// Kept only while the tile is on screen: a chapter's pages add up.
  late final Future<Uint8List> _bytes = loadPage(widget.path, widget.entry);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const broken = Center(child: Icon(Icons.broken_image_outlined));
    return Semantics(
      button: true,
      selected: widget.chosen,
      label: 'Page ${widget.number}',
      excludeSemantics: true,
      onTap: widget.onTap,
      child: Card(
        key: ValueKey('cover page ${widget.number}'),
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: widget.chosen
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: scheme.primary, width: 3),
              )
            : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder<Uint8List>(
              future: _bytes,
              builder: (context, snap) {
                if (snap.hasError) return broken;
                final bytes = snap.data;
                if (bytes == null) return const SizedBox.shrink();
                return Image.memory(
                  bytes,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  cacheWidth: 340,
                  errorBuilder: (_, _, _) => broken,
                );
              },
            ),
            Align(
              alignment: Alignment.bottomRight,
              child: Container(
                margin: const EdgeInsets.all(5),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.surface.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text('${widget.number}', style: Theme.of(context).textTheme.labelSmall),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(onTap: widget.onTap),
            ),
          ],
        ),
      ),
    );
  }
}
