import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'arcs.dart';
import 'cbz.dart' show CoverRef;
import 'library.dart' show Series;

enum ReadingMode {
  rightToLeft('Right to left'),
  leftToRight('Left to right'),
  vertical('Vertical scroll');

  const ReadingMode(this.label);
  final String label;

  static ReadingMode? parse(String? name) {
    for (final m in values) {
      if (m.name == name) return m;
    }
    return null;
  }
}

/// How a page fills the screen in the paged modes.
enum PageFit {
  screen('Fit screen'),
  width('Fit width');

  const PageFit(this.label);
  final String label;

  static PageFit parse(String? name) => values.firstWhere((f) => f.name == name, orElse: () => screen);
}

/// Light or dark colours.
enum Appearance {
  system('Match the device'),
  day('Day'),
  dusk('Dusk');

  const Appearance(this.label);
  final String label;

  static Appearance parse(String? name) => values.firstWhere((a) => a.name == name, orElse: () => system);
}

/// Library screen filter.
enum LibraryFilter {
  all('All'),
  reading('Reading'),
  unread('Unread'),
  finished('Finished');

  const LibraryFilter(this.label);
  final String label;

  static LibraryFilter parse(String? name) => values.firstWhere((f) => f.name == name, orElse: () => all);
}

/// Library screen order.
enum LibrarySort {
  title('Name'),
  recent('Recently read'),
  newChapters('Most new chapters');

  const LibrarySort(this.label);
  final String label;

  static LibrarySort parse(String? name) => values.firstWhere((f) => f.name == name, orElse: () => title);
}

/// Settings that belong to one device and stay out of backups.
const _deviceKeys = {'libraryPath', 'autoBackupDir', 'lastAutoBackup', 'ripperUrl'};

/// Settings and reading progress, kept in SharedPreferences.
class AppStore {
  AppStore(this._prefs);

  static Future<AppStore> load() async => AppStore(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  // ---- settings ----

  String get libraryPath => _prefs.getString('libraryPath') ?? defaultLibraryPath();
  Future<void> setLibraryPath(String path) => _prefs.setString('libraryPath', path);

  /// Reading mode for a series: its own choice if it has one, otherwise the
  /// mode picked most recently anywhere (right-to-left to start with).
  ReadingMode readingMode(String seriesPath) =>
      ReadingMode.parse(_prefs.getString('mode:$seriesPath')) ??
      ReadingMode.parse(_prefs.getString('readingMode')) ??
      ((_prefs.getBool('rtl') ?? true) ? ReadingMode.rightToLeft : ReadingMode.leftToRight);

  Future<void> setReadingMode(String seriesPath, ReadingMode mode) async {
    await _prefs.setString('mode:$seriesPath', mode.name);
    await _prefs.setString('readingMode', mode.name);
  }

  /// Chapter list order on the series screen: newest (last) chapter first.
  bool get chaptersNewestFirst => _prefs.getBool('chaptersNewestFirst') ?? false;
  Future<void> setChaptersNewestFirst(bool value) => _prefs.setBool('chaptersNewestFirst', value);

  /// Series screen shows chapters as a compact grid of numbers instead of a list.
  bool get chapterGrid => _prefs.getBool('chapterGrid') ?? false;
  Future<void> setChapterGrid(bool value) => _prefs.setBool('chapterGrid', value);

  /// Series screen highlights chapter arcs.
  bool get showArcs => _prefs.getBool('showArcs') ?? false;
  Future<void> setShowArcs(bool value) => _prefs.setBool('showArcs', value);

  /// Light or dark colours. Listenable, because the whole app repaints on a change.
  ValueListenable<Appearance> get appearance => _appearance;
  late final _appearance = ValueNotifier(_savedAppearance);
  Appearance get _savedAppearance => Appearance.parse(_prefs.getString('appearance'));
  Future<void> setAppearance(Appearance value) async {
    await _prefs.setString('appearance', value.name);
    _appearance.value = value;
  }

  /// Keep the screen from dimming and locking while the reader is open.
  bool get keepScreenOn => _prefs.getBool('keepScreenOn') ?? true;
  Future<void> setKeepScreenOn(bool value) => _prefs.setBool('keepScreenOn', value);

  /// Puts the controls a thumb reaches for (the reader's buttons, Continue,
  /// back to top) on the left, for holding the device in the left hand.
  bool get leftHanded => _prefs.getBool('leftHanded') ?? false;
  Future<void> setLeftHanded(bool value) => _prefs.setBool('leftHanded', value);

  /// Paged modes: double-tap a page to zoom in.
  bool get doubleTapZoom => _prefs.getBool('doubleTapZoom') ?? true;
  Future<void> setDoubleTapZoom(bool value) => _prefs.setBool('doubleTapZoom', value);

  /// Paged modes: how a page fills the screen, per series.
  PageFit pageFit(String seriesPath) => PageFit.parse(_prefs.getString('fit:$seriesPath'));
  Future<void> setPageFit(String seriesPath, PageFit fit) => _prefs.setString('fit:$seriesPath', fit.name);

  /// Paged modes: show two pages side by side when the screen has room for them, per series.
  bool spreads(String seriesPath) => _prefs.getBool('spread:$seriesPath') ?? false;
  Future<void> setSpreads(String seriesPath, bool value) => _prefs.setBool('spread:$seriesPath', value);

  /// Library screen: which titles to show and in what order.
  LibraryFilter get libraryFilter => LibraryFilter.parse(_prefs.getString('libraryFilter'));
  Future<void> setLibraryFilter(LibraryFilter value) => _prefs.setString('libraryFilter', value.name);
  LibrarySort get librarySort => LibrarySort.parse(_prefs.getString('librarySort'));
  Future<void> setLibrarySort(LibrarySort value) => _prefs.setString('librarySort', value.name);

  /// Library screen shows titles as books on a shelf instead of a grid of covers.
  bool get libraryShelf => _prefs.getBool('libraryShelf') ?? false;
  Future<void> setLibraryShelf(bool value) => _prefs.setBool('libraryShelf', value);

  /// Where cbz-ripper runs, to check series for new chapters.
  String get ripperUrl => _prefs.getString('ripperUrl') ?? 'http://127.0.0.1:4317';
  Future<void> setRipperUrl(String value) => _prefs.setString('ripperUrl', value);

  /// Automatic backups: the folder they go to (null = off), and when the
  /// last one was made (milliseconds since epoch).
  String? get autoBackupDir => _prefs.getString('autoBackupDir');
  Future<void> setAutoBackupDir(String? value) =>
      value == null ? _prefs.remove('autoBackupDir') : _prefs.setString('autoBackupDir', value);
  int? get lastAutoBackup => _prefs.getInt('lastAutoBackup');
  Future<void> setLastAutoBackup(int value) => _prefs.setInt('lastAutoBackup', value);

  // ---- library ----

  /// How many chapter files a series had when it was last opened (or first
  /// seen), to tell how many are new since.
  int? seenChapters(String seriesPath) => _prefs.getInt('seen:$seriesPath');
  Future<void> setSeenChapters(String seriesPath, int count) => _prefs.setInt('seen:$seriesPath', count);

  /// When a chapter of the series was last opened (milliseconds since epoch).
  int? readAt(String seriesPath) => _prefs.getInt('readAt:$seriesPath');

  /// The page picked as a series' cover, or null to use the default.
  CoverRef? cover(String seriesPath) => switch (_prefs.getStringList('cover:$seriesPath')) {
        [final path, final page] => (path: path, page: page),
        _ => null,
      };
  Future<void> setCover(String seriesPath, CoverRef? cover) => cover?.page == null
      ? _prefs.remove('cover:$seriesPath')
      : _prefs.setStringList('cover:$seriesPath', [cover!.path, cover.page!]);

  /// The cover to show for a series: the picked page while its file is still
  /// there, otherwise the start of the first chapter.
  CoverRef coverOf(Series series) {
    final picked = cover(series.path);
    return picked != null && series.chapterPaths.contains(picked.path)
        ? picked
        : (path: series.chapterPaths.first, page: null);
  }

  // ---- arcs ----

  /// The user's arcs for a series, in the order they were made.
  List<Arc> arcs(String seriesPath) {
    final raw = _prefs.getString('arcs:$seriesPath');
    if (raw == null) return [];
    try {
      return [for (final a in jsonDecode(raw) as List) Arc.fromJson(a as Map<String, dynamic>)];
    } catch (_) {
      return [];
    }
  }

  Future<void> setArcs(String seriesPath, List<Arc> arcs) => arcs.isEmpty
      ? _prefs.remove('arcs:$seriesPath')
      : _prefs.setString('arcs:$seriesPath', jsonEncode([for (final a in arcs) a.toJson()]));

  // ---- bookmarks ----

  /// Chapter keys bookmarked in a series.
  Set<String> bookmarks(String seriesPath) => (_prefs.getStringList('bookmarks:$seriesPath') ?? const []).toSet();

  bool isBookmarked(String seriesPath, String chapterKey) => bookmarks(seriesPath).contains(chapterKey);

  /// Adds or removes a bookmark; returns whether the chapter is now bookmarked.
  Future<bool> toggleBookmark(String seriesPath, String chapterKey) async {
    final marks = bookmarks(seriesPath);
    final added = marks.add(chapterKey);
    if (!added) marks.remove(chapterKey);
    await _prefs.setStringList('bookmarks:$seriesPath', marks.toList());
    return added;
  }

  // ---- progress ----

  int? savedPage(String chapterPath) => _prefs.getInt('page:$chapterPath');
  int? savedPageCount(String chapterPath) => _prefs.getInt('pages:$chapterPath');

  /// Whether a chapter was read to the end, or marked read. Pass the series
  /// to also count chapters marked read in bulk ([markReadMany]).
  bool isFinished(String chapterPath, {String? series}) {
    if (series != null && readChapters(series).contains(chapterPath)) return true;
    final page = savedPage(chapterPath), count = savedPageCount(chapterPath);
    return page != null && count != null && page >= count - 1;
  }

  /// Chapters marked read in bulk, one list per series: marking a thousand
  /// chapters is one write instead of two per chapter (on Windows every
  /// write rewrites the whole settings file).
  Set<String> readChapters(String seriesPath) =>
      _readSets[seriesPath] ??= (_prefs.getStringList('read:$seriesPath') ?? const []).toSet();
  final _readSets = <String, Set<String>>{};

  Future<void> _setReadChapters(String seriesPath, Set<String> keys) {
    _readSets[seriesPath] = keys;
    return keys.isEmpty ? _prefs.remove('read:$seriesPath') : _prefs.setStringList('read:$seriesPath', keys.toList());
  }

  /// Marks chapters read in one write. Their saved pages stay: a chapter
  /// marked read opens at its start again.
  Future<void> markReadMany(String seriesPath, Iterable<String> chapterKeys) async {
    final read = readChapters(seriesPath);
    final added = {...read, ...chapterKeys.where((k) => !isFinished(k))};
    if (added.length != read.length) await _setReadChapters(seriesPath, added);
  }

  /// Forgets chapters' progress: one write for the bulk list, plus one per
  /// chapter that has a saved page.
  Future<void> markUnreadMany(String seriesPath, Iterable<String> chapterKeys) async {
    final keys = chapterKeys.toSet();
    final read = readChapters(seriesPath);
    if (read.any(keys.contains)) await _setReadChapters(seriesPath, read.difference(keys));
    for (final k in keys) {
      if (savedPage(k) != null || savedPageCount(k) != null) await markUnread(k);
    }
  }

  /// Called on every page turn, so it writes only what changed: on Windows
  /// every write rewrites the whole settings file.
  Future<void> savePage(String chapterPath, int page, int pageCount) async {
    if (savedPage(chapterPath) != page) await _prefs.setInt('page:$chapterPath', page);
    if (savedPageCount(chapterPath) != pageCount) await _prefs.setInt('pages:$chapterPath', pageCount);
  }

  /// Marks a chapter as read to its last page.
  Future<void> markRead(String chapterKey, int pageCount) =>
      pageCount > 0 ? savePage(chapterKey, pageCount - 1, pageCount) : Future.value();

  /// Forgets a chapter's progress. Pass the series to also take it off the
  /// bulk-read list.
  Future<void> markUnread(String chapterKey, {String? series}) async {
    if (series != null) {
      final read = readChapters(series);
      if (read.contains(chapterKey)) await _setReadChapters(series, {...read}..remove(chapterKey));
    }
    if (savedPage(chapterKey) != null) await _prefs.remove('page:$chapterKey');
    if (savedPageCount(chapterKey) != null) await _prefs.remove('pages:$chapterKey');
  }

  String? lastChapter(String seriesPath) => _prefs.getString('last:$seriesPath');
  Future<void> setLastChapter(String seriesPath, String chapterPath) async {
    await _prefs.setString('last:$seriesPath', chapterPath);
    await _prefs.setInt('readAt:$seriesPath', DateTime.now().millisecondsSinceEpoch);
  }

  // ---- backup ----

  /// Everything saved, as a backup (see backup.dart). The library folder is
  /// left out: it differs between devices.
  Map<String, Object> snapshot() => {
        for (final key in _prefs.getKeys())
          if (!_deviceKeys.contains(key))
            if (_prefs.get(key) case final Object value) key: value,
      };

  /// Writes backed-up values over the current ones; others are kept.
  Future<void> restore(Map<String, Object> values) async {
    _readSets.clear();
    for (final MapEntry(:key, :value) in values.entries) {
      switch (value) {
        case bool v:
          await _prefs.setBool(key, v);
        case int v:
          await _prefs.setInt(key, v);
        case double v:
          await _prefs.setDouble(key, v);
        case String v:
          await _prefs.setString(key, v);
        case List v:
          await _prefs.setStringList(key, v.cast<String>());
      }
    }
    _appearance.value = _savedAppearance;
  }
}

/// Where to look for CBZs until the user picks a folder.
/// Desktop debugging: pass `--dart-define=LIBRARY_DIR=...` (see .vscode/launch.json).
String defaultLibraryPath() {
  const fromDefine = String.fromEnvironment('LIBRARY_DIR');
  if (fromDefine.isNotEmpty) return fromDefine;
  if (Platform.isAndroid) return '/storage/emulated/0/Manga';
  final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '.';
  return p.join(home, 'Manga');
}
