import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../library/auto_backup.dart';
import '../library/backup.dart';
import '../library/cbz.dart';
import '../library/library.dart';
import '../library/storage_access.dart';
import '../library/store.dart';
import '../widgets/bookshelf.dart';
import '../widgets/coast.dart';
import '../widgets/cover.dart';
import '../widgets/scroll_to_top.dart';
import '../widgets/seaside.dart';
import 'cover_picker_screen.dart';
import 'series_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.store});
  final AppStore store;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  List<Series>? _series;
  String? _error;
  bool _needsPermission = false;
  bool _loading = true;
  String _query = '';
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _reload();
    _autoBackup();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Backs up to the automatic-backup folder if one is set and a backup is due.
  Future<void> _autoBackup({bool force = false}) async {
    try {
      await runAutoBackup(widget.store, force: force);
    } catch (e) {
      if (mounted) _toast('Automatic backup failed: $e');
    }
  }

  Future<void> _setUpAutoBackup() async {
    final store = widget.store;
    final current = store.autoBackupDir;
    final choice = await showDialog<_AutoBackupChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Automatic backups'),
        content: SizedBox(
          width: 440,
          child: Text(
            current == null
                ? 'Back up progress, bookmarks, arcs and settings to a folder after each reading session '
                      'and at least once a day. Pick a synced folder (OneDrive, Google Drive, Syncthing…) '
                      'to carry your progress to another device, then use Restore… there.'
                : 'Backing up to:\n$current\n\nLast backup: ${_ago(store.lastAutoBackup)}',
          ),
        ),
        actions: [
          if (current != null)
            TextButton(onPressed: () => Navigator.pop(context, _AutoBackupChoice.off), child: const Text('Turn off')),
          if (current != null)
            TextButton(
              onPressed: () => Navigator.pop(context, _AutoBackupChoice.now),
              child: const Text('Back up now'),
            ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, _AutoBackupChoice.pick),
            child: Text(current == null ? 'Choose folder…' : 'Change folder…'),
          ),
        ],
      ),
    );
    switch (choice) {
      case null:
        return;
      case _AutoBackupChoice.off:
        await store.setAutoBackupDir(null);
        if (mounted) _toast('Automatic backups off');
        return;
      case _AutoBackupChoice.now:
        await _autoBackup(force: true);
      case _AutoBackupChoice.pick:
        // ignore: deprecated_member_use
        final picked = await FilePicker.getDirectoryPath(dialogTitle: 'Folder for automatic backups');
        if (picked == null) return;
        await store.setAutoBackupDir(picked);
        await _autoBackup(force: true);
    }
    if (mounted && store.autoBackupDir != null) _toast('Backed up to ${store.autoBackupDir}');
  }

  static String _ago(int? millis) {
    if (millis == null) return 'never';
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(millis));
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return d.inDays == 1 ? 'yesterday' : '${d.inDays} days ago';
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
      _needsPermission = false;
    });
    if (!await ensureStorageAccess()) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _needsPermission = true;
        _error = 'The app needs storage access to read your CBZ files.';
      });
      return;
    }
    try {
      final series = await scanLibrary(widget.store.libraryPath);
      CoverCache.clear();
      // A series seen for the first time starts with nothing "new".
      for (final s in series) {
        if (widget.store.seenChapters(s.path) == null) {
          await widget.store.setSeenChapters(s.path, s.chapterPaths.length);
        }
      }
      if (mounted) setState(() => _series = series);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _chooseFolder() async {
    final controller = TextEditingController(text: widget.store.libraryPath);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Library folder'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('A folder with one sub-folder of CBZ files per series.'),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                icon: const Icon(Icons.folder_open),
                label: const Text('Browse…'),
                onPressed: () async {
                  // Plain paths are fine here: the app holds "All files access" on Android.
                  // ignore: deprecated_member_use
                  final picked = await FilePicker.getDirectoryPath();
                  if (picked != null) controller.text = picked;
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (result != null && result.isNotEmpty) {
      await widget.store.setLibraryPath(result);
      await _reload();
    }
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _backup() async {
    final store = widget.store;
    final text = encodeBackup(store.snapshot(), store.libraryPath);
    final now = DateTime.now();
    final date = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    try {
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Save backup',
        fileName: 'manga-reader-backup-$date.json',
        bytes: Uint8List.fromList(utf8.encode(text)),
        mimeType: 'application/json',
      );
      if (saved != null && mounted) _toast('Backup saved');
    } catch (e) {
      if (mounted) _toast('Could not save the backup: $e');
    }
  }

  Future<void> _restore() async {
    final store = widget.store;
    final Map<String, Object> values;
    try {
      final files = await FilePicker.pickFiles(
        dialogTitle: 'Choose a backup',
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (files.isEmpty) return;
      values = decodeBackup(utf8.decode(await files.single.readAsBytes()), store.libraryPath);
    } catch (e) {
      if (mounted) _toast(e is BackupException ? e.message : 'Could not read the backup: $e');
      return;
    }
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore backup?'),
        content: Text(
          'Progress, bookmarks, arcs and settings from the backup (${values.length} saved values) '
          'replace the ones here for the same chapters and series. Everything else is kept.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Restore')),
        ],
      ),
    );
    if (ok != true) return;
    await store.restore(values);
    if (!mounted) return;
    setState(() {});
    _toast('Backup restored');
  }

  Future<void> _chooseAppearance() async {
    final store = widget.store;
    final picked = await showDialog<Appearance>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Appearance'),
        children: [
          for (final value in Appearance.values)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              leading: Icon(switch (value) {
                Appearance.system => Icons.brightness_auto_outlined,
                Appearance.day => Icons.wb_sunny_outlined,
                Appearance.dusk => Icons.nights_stay_outlined,
              }),
              title: Text(value.label),
              trailing: value == store.appearance.value ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, value),
            ),
        ],
      ),
    );
    if (picked != null) await store.setAppearance(picked);
  }

  Future<void> _openSeries(Series series, {bool resume = false}) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SeriesScreen(series: series, store: widget.store, resume: resume),
      ),
    );
    if (!mounted) return;
    // Chapters may have been downloaded from the series screen: re-read just this folder.
    final fresh = rescanSeries(series);
    setState(() {
      final list = _series;
      final i = list?.indexWhere((s) => s.path == series.path) ?? -1;
      if (i >= 0 && fresh.chapterPaths.length != list![i].chapterPaths.length) list[i] = fresh;
    }); // also refreshes progress and "new" badges
    unawaited(_autoBackup()); // after each reading session
  }

  Future<void> _changeCover(Series series) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => CoverPickerScreen(series: series, store: widget.store)),
    );
    if (changed == true && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final filter = store.libraryFilter;
    final sort = store.librarySort;
    final query = _query.toLowerCase();
    final visible = (_series ?? [])
        .where((s) => (query.isEmpty || s.name.toLowerCase().contains(query)) && _matches(s, filter))
        .toList();
    switch (sort) {
      case LibrarySort.title:
        break; // the scan sorts by name
      case LibrarySort.recent:
        visible.sort((a, b) => (store.readAt(b.path) ?? 0).compareTo(store.readAt(a.path) ?? 0));
      case LibrarySort.newChapters:
        visible.sort((a, b) => _newCount(b).compareTo(_newCount(a)));
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Library'),
        toolbarHeight: 78,
        flexibleSpace: const Coast(horizon: 66),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(68),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: SearchBar(
              hintText: 'Find a title',
              leading: const Icon(Icons.search),
              onChanged: (v) => setState(() => _query = v),
              // Here because a fifth button above would cover the coast's house.
              trailing: [
                IconButton(
                  tooltip: store.libraryShelf ? 'Show covers' : 'Show bookshelf',
                  icon: Icon(store.libraryShelf ? Icons.grid_view : Icons.shelves),
                  onPressed: () async {
                    await store.setLibraryShelf(!store.libraryShelf);
                    setState(() {});
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _reload),
          IconButton(tooltip: 'Library folder', icon: const Icon(Icons.folder_outlined), onPressed: _chooseFolder),
          PopupMenuButton<LibrarySort>(
            tooltip: 'Sort: ${sort.label}',
            icon: const Icon(Icons.sort),
            onSelected: (value) async {
              await store.setLibrarySort(value);
              setState(() {});
            },
            itemBuilder: (_) => [
              for (final value in LibrarySort.values)
                CheckedPopupMenuItem(value: value, checked: value == sort, child: Text(value.label)),
            ],
          ),
          PopupMenuButton<_LibraryAction>(
            tooltip: 'More',
            onSelected: (action) async {
              switch (action) {
                case _LibraryAction.appearance:
                  await _chooseAppearance();
                case _LibraryAction.keepScreenOn:
                  await widget.store.setKeepScreenOn(!widget.store.keepScreenOn);
                  setState(() {});
                case _LibraryAction.leftHanded:
                  await widget.store.setLeftHanded(!widget.store.leftHanded);
                  setState(() {});
                case _LibraryAction.backup:
                  await _backup();
                case _LibraryAction.restore:
                  await _restore();
                case _LibraryAction.autoBackup:
                  await _setUpAutoBackup();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _LibraryAction.appearance,
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.wb_twilight),
                  title: const Text('Appearance…'),
                  subtitle: Text(store.appearance.value.label),
                ),
              ),
              CheckedPopupMenuItem(
                value: _LibraryAction.keepScreenOn,
                checked: widget.store.keepScreenOn,
                child: const Text('Keep screen on while reading'),
              ),
              CheckedPopupMenuItem(
                value: _LibraryAction.leftHanded,
                checked: widget.store.leftHanded,
                child: const Text('Left-handed controls'),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: _LibraryAction.backup,
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.save_alt),
                  title: Text('Back up…'),
                ),
              ),
              const PopupMenuItem(
                value: _LibraryAction.restore,
                child: ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.restore), title: Text('Restore…')),
              ),
              PopupMenuItem(
                value: _LibraryAction.autoBackup,
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.backup_outlined),
                  title: const Text('Automatic backups…'),
                  subtitle: Text(store.autoBackupDir == null ? 'Off' : 'On'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Row(
              children: [
                for (final value in LibraryFilter.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(value.label),
                      // Compact, so all four fit across a phone.
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      selected: value == filter,
                      onSelected: (_) async {
                        await store.setLibraryFilter(value);
                        setState(() {});
                      },
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: Seaside(child: _body(visible))),
        ],
      ),
    );
  }

  Widget _body(List<Series> visible) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _Message(
        icon: Icons.folder_off_outlined,
        text: _error!,
        action: _needsPermission
            ? FilledButton(onPressed: openPermissionSettings, child: const Text('Open settings'))
            : FilledButton(onPressed: _chooseFolder, child: const Text('Choose folder')),
      );
    }
    if (_series!.isEmpty) {
      return _Message(
        icon: Icons.auto_stories_outlined,
        text: 'No CBZ files in\n${widget.store.libraryPath}',
        action: FilledButton(onPressed: _chooseFolder, child: const Text('Choose folder')),
      );
    }
    final store = widget.store;
    final filter = store.libraryFilter;
    if (visible.isEmpty) {
      return _Message(
        icon: Icons.search_off,
        text: _query.isNotEmpty
            ? 'No ${filter == LibraryFilter.all ? '' : '${filter.label.toLowerCase()} '}titles match "$_query"'
            : 'No ${filter.label.toLowerCase()} titles',
      );
    }

    // Recently read first; series read before read times were kept come after, by name.
    final recent = _query.isNotEmpty || filter != LibraryFilter.all
        ? const <Series>[]
        : (_series!.where((s) => store.lastChapter(s.path) != null).toList()
            ..sort((a, b) => (store.readAt(b.path) ?? 0).compareTo(store.readAt(a.path) ?? 0)));

    return ScrollToTop(
      left: store.leftHanded,
      controller: _scroll,
      child: RefreshIndicator(
        onRefresh: _reload,
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            if (recent.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text('Continue reading', style: Theme.of(context).textTheme.titleMedium),
                ),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 112,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: recent.length.clamp(0, 12),
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (context, i) => _ContinueCard(
                      series: recent[i],
                      cover: store.coverOf(recent[i]),
                      progress: _progress(recent[i]),
                      onTap: () => _openSeries(recent[i], resume: true),
                    ),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text('All titles', style: Theme.of(context).textTheme.titleMedium),
                ),
              ),
            ],
            if (store.libraryShelf)
              Bookshelf(
                books: [for (final s in visible) _book(s)],
                onOpen: _openSeries,
                onChangeCover: _changeCover,
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 170,
                    childAspectRatio: 0.56,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: visible.length,
                  itemBuilder: (context, i) {
                    final s = visible[i];
                    return _SeriesCard(
                      series: s,
                      cover: store.coverOf(s),
                      progress: _progress(s),
                      newChapters: _newCount(s),
                      onTap: () => _openSeries(s),
                    );
                  },
                ),
              ),
            SliverToBoxAdapter(child: SizedBox(height: Seaside.clearing(context))),
          ],
        ),
      ),
    );
  }

  ShelfBook _book(Series s) {
    final progress = _progress(s);
    return ShelfBook(
      series: s,
      cover: widget.store.coverOf(s),
      label: progress?.label ?? _length(s),
      fraction: progress?.fraction,
      canResume: progress != null,
      newChapters: _newCount(s),
    );
  }

  int _newCount(Series s) {
    final seen = widget.store.seenChapters(s.path);
    return seen == null ? 0 : math.max(0, s.chapterPaths.length - seen);
  }

  bool _matches(Series s, LibraryFilter filter) => switch (filter) {
    LibraryFilter.all => true,
    LibraryFilter.unread => !_started(s),
    LibraryFilter.reading => _started(s) && !_finished(s),
    LibraryFilter.finished => _finished(s),
  };

  bool _started(Series s) => widget.store.lastChapter(s.path) != null || widget.store.readChapters(s.path).isNotEmpty;

  /// Read to the end of the newest chapter file. (A one-file series with
  /// many chapters inside never counts: its chapters aren't known here.)
  bool _finished(Series s) => widget.store.isFinished(s.chapterPaths.last, series: s.path);

  /// Where the reader is in a series, from the last chapter opened. Null if
  /// nothing was read yet.
  _Progress? _progress(Series series) {
    final last = widget.store.lastChapter(series.path);
    if (last == null) return null;
    final files = series.chapterPaths;
    final hash = last.indexOf('#');
    final file = hash < 0 ? last : last.substring(0, hash);
    final index = files.indexOf(file);
    if (index < 0) return null;
    if (files.length == 1) {
      // One file holding many chapters: its chapter count is only known once opened.
      return const _Progress(label: 'In progress', fraction: null);
    }
    final number = chapterNumberFromFile(file);
    final left = files.length - 1 - index;
    return _Progress(
      label:
          'Ch. ${number == null ? index + 1 : formatChapterNumber(number)}'
          '${left == 0 ? ' · latest' : ' · $left left'}',
      fraction: (index + 1) / files.length,
    );
  }
}

/// A single file may hold many chapters; its count is only known once opened.
String _length(Series s) => s.chapterPaths.length == 1 ? 'Single file' : '${s.chapterPaths.length} chapters';

enum _LibraryAction { appearance, keepScreenOn, leftHanded, backup, restore, autoBackup }

enum _AutoBackupChoice { pick, now, off }

class _Progress {
  const _Progress({required this.label, required this.fraction});
  final String label;

  /// Share of the series' chapter files read up to the current one, if known.
  final double? fraction;
}

class _SeriesCard extends StatelessWidget {
  const _SeriesCard({
    required this.series,
    required this.cover,
    required this.onTap,
    this.progress,
    this.newChapters = 0,
  });
  final Series series;
  final CoverRef cover;
  final VoidCallback onTap;
  final _Progress? progress;

  /// Chapter files added since the series was last opened.
  final int newChapters;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Cover(cover: cover),
                  if (newChapters > 0)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.tertiaryContainer,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$newChapters new',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onTertiaryContainer,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (progress?.fraction case final fraction?) LinearProgressIndicator(value: fraction, minHeight: 3),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(series.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                  Text(
                    progress?.label ?? _length(series),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A recently read series: cover, name, where you are. Tapping goes
/// straight back into the reader.
class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.series,
    required this.cover,
    required this.progress,
    required this.onTap,
  });
  final Series series;
  final CoverRef cover;
  final _Progress? progress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 260,
      child: Card(
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        child: InkWell(
          onTap: onTap,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 76, child: Cover(cover: cover)),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        series.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        progress?.label ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Icon(Icons.play_arrow, size: 18, color: theme.colorScheme.primary),
                          const SizedBox(width: 4),
                          Text('Resume', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}
