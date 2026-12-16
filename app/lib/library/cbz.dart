import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart' hide ZLibDecoder;
import 'package:path/path.dart' as p;

import '../util/background.dart';
import '../util/natural_sort.dart';

const imageExtensions = {'.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp'};

/// Where one page lives inside its CBZ, taken from the zip's central directory.
/// Lets a page be read with one seek instead of parsing the zip again.
class PageEntry {
  const PageEntry({
    required this.name,
    required this.offset,
    required this.compressedSize,
    required this.method,
    required this.flags,
  });

  final String name;

  /// Position of the entry's local header in the file.
  final int offset;
  final int compressedSize;

  /// Zip compression method: 0 stored, 8 deflate (others go through the archive package).
  final int method;

  /// Zip general-purpose flags (bit 0: encrypted).
  final int flags;

  List<Object> toJson() => [name, offset, compressedSize, method, flags];

  factory PageEntry.fromJson(List<dynamic> j) => PageEntry(
        name: j[0] as String,
        offset: j[1] as int,
        compressedSize: j[2] as int,
        method: j[3] as int,
        flags: j[4] as int,
      );
}

/// One readable chapter. Usually a whole CBZ file, but a combined CBZ holds
/// many chapters, each one a subset of the file's pages.
class CbzInfo {
  CbzInfo({
    required this.path,
    required this.entries,
    String? key,
    this.title,
    this.number,
    this.error,
  })  : key = key ?? path,
        pages = List.unmodifiable([for (final e in entries) e.name]);

  /// The CBZ file the pages live in.
  final String path;

  /// Stable id for progress tracking: the file path, plus `#group` for a
  /// chapter inside a combined CBZ.
  final String key;

  /// The pages in reading order, and their entry names.
  final List<PageEntry> entries;
  final List<String> pages;
  final String? title;
  final double? number;
  final String? error;

  String get fileTitle => p.basenameWithoutExtension(path);
  String get displayTitle => (title != null && title!.isNotEmpty) ? title! : fileTitle;

  Map<String, Object?> toJson() => {
        'k': key,
        't': title,
        'n': number,
        'e': [for (final e in entries) e.toJson()],
      };

  factory CbzInfo.fromJson(String path, Map<String, dynamic> j) => CbzInfo(
        path: path,
        key: j['k'] as String,
        title: j['t'] as String?,
        number: (j['n'] as num?)?.toDouble(),
        entries: [for (final e in j['e'] as List) PageEntry.fromJson(e as List)],
      );
}

/// "One Piece - c1053.1", "Ch. 12", "chapter_7": the number at the end of a file name.
final _fileChapterNumber = RegExp(r'(?:^|[\s_\-])c(?:h(?:apter)?)?[\s._]*(\d+(?:\.\d+)?)\s*$', caseSensitive: false);

/// A chapter's number: from ComicInfo.xml, otherwise from a file name like
/// "Series - c0012" (for a whole-file chapter). Null if neither has one.
double? chapterNumber(CbzInfo info) {
  if (info.number != null) return info.number;
  if (info.key != info.path) return null; // a part of a combined file: the file name is not its number
  return chapterNumberFromFile(info.path);
}

/// The chapter number in a CBZ's file name ("Series - c0012.cbz" -> 12), or null.
double? chapterNumberFromFile(String path) {
  final m = _fileChapterNumber.firstMatch(p.basenameWithoutExtension(path));
  return m == null ? null : double.tryParse(m[1]!);
}

/// Short label for a chapter: its number when it has one ("12", "12.5"),
/// otherwise its position in the series ([index] + 1).
String chapterLabel(CbzInfo info, int index) {
  final n = chapterNumber(info);
  if (n == null) return '${index + 1}';
  return formatChapterNumber(n);
}

/// Index of the chapter numbered [text] ("1053", "12.5", "ch 7"), by the
/// same numbers [chapterLabel] shows. Null if no chapter has that number.
int? findChapter(List<CbzInfo> chapters, String text) {
  final n = double.tryParse(text.trim().replaceFirst(RegExp(r'^(?:ch(?:apter)?\.?|c|#)\s*', caseSensitive: false), ''));
  if (n == null) return null;
  for (var i = 0; i < chapters.length; i++) {
    if ((chapterNumber(chapters[i]) ?? i + 1) == n) return i;
  }
  return null;
}

String formatChapterNumber(double n) => n == n.truncateToDouble() ? '${n.toInt()}' : '$n';

bool _isPageEntry(String name) {
  if (name.startsWith('__MACOSX/')) return false;
  final base = p.basename(name);
  if (base.startsWith('.')) return false;
  return imageExtensions.contains(p.extension(base).toLowerCase());
}

String? _tag(String xml, String tag) {
  final m = RegExp('<$tag>(.*?)</$tag>', dotAll: true).firstMatch(xml);
  if (m == null) return null;
  return m[1]!
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&')
      .trim();
}

/// Old cbz-ripper combined files: "0001_001.png" = chapter 1, page 1.
final _prefixedPage = RegExp(r'^(\d+)_\d+\.\w+$');

/// "0012 - Vol. 2 Ch. 12" -> "Vol. 2 Ch. 12" (the leading number only orders folders).
String _folderTitle(String folder) {
  final stripped = folder.replaceFirst(RegExp(r'^c?\d+(\.\d+)?\s*-\s*'), '');
  return stripped.isEmpty ? folder : stripped;
}

/// Splits a CBZ's pages into chapters:
///  - pages in several folders  -> one chapter per folder (named after it)
///  - "NNNN_page" file names    -> one chapter per NNNN prefix
///  - anything else             -> the whole file is one chapter
List<CbzInfo> _splitChapters(String path, List<PageEntry> pages, String? title, double? number) {
  final byFolder = <String, List<PageEntry>>{};
  for (final page in pages) {
    byFolder.putIfAbsent(p.posix.dirname(page.name), () => []).add(page);
  }
  if (byFolder.length > 1) {
    final folders = byFolder.keys.toList()..sort(compareNatural);
    return [
      for (final folder in folders)
        CbzInfo(path: path, key: '$path#$folder', entries: byFolder[folder]!, title: _folderTitle(p.posix.basename(folder))),
    ];
  }

  final byPrefix = <String, List<PageEntry>>{};
  for (final page in pages) {
    final m = _prefixedPage.firstMatch(p.posix.basename(page.name));
    if (m == null) {
      byPrefix.clear();
      break;
    }
    byPrefix.putIfAbsent(m[1]!, () => []).add(page);
  }
  if (byPrefix.length > 1) {
    final prefixes = byPrefix.keys.toList()..sort(compareNatural);
    return [
      for (final prefix in prefixes)
        CbzInfo(
          path: path,
          key: '$path#$prefix',
          entries: byPrefix[prefix]!,
          // These files never stored chapter titles: the prefix is the position in the file.
          title: 'Chapter ${int.parse(prefix)}',
        ),
    ];
  }

  return [CbzInfo(path: path, entries: pages, title: title, number: number)];
}

/// Reads the zip's central directory (at the end of the file) and
/// ComicInfo.xml, and returns the chapters the file holds. Touches nothing
/// else in the file: the per-entry local headers are only read when a page is
/// opened. Synchronous: call through [loadChapters] to keep it off the UI thread.
List<CbzInfo> readCbzChapters(String path) {
  InputFileStream? input;
  try {
    input = InputFileStream(path);
    final pages = <PageEntry>[];
    ZipFileHeader? comicInfo;
    for (final h in ZipDirectory().headers(input)) {
      final name = h.filename;
      if (name.endsWith('/')) continue;
      if (p.basename(name).toLowerCase() == 'comicinfo.xml') {
        comicInfo = h;
      } else if (_isPageEntry(name)) {
        pages.add(PageEntry(
          name: name,
          offset: h.localHeaderOffset,
          compressedSize: h.compressedSize,
          method: h.compressionMethod,
          flags: h.generalPurposeBitFlag,
        ));
      }
    }
    if (pages.isEmpty) return [CbzInfo(path: path, entries: const [], error: 'No images found in this archive')];
    pages.sort((a, b) => compareNatural(a.name, b.name));
    final xml = comicInfo == null ? null : utf8.decode(comicInfo.file?.readBytes() ?? const [], allowMalformed: true);
    return _splitChapters(
      path,
      pages,
      xml == null ? null : _tag(xml, 'Title'),
      xml == null ? null : double.tryParse(_tag(xml, 'Number') ?? ''),
    );
  } catch (e) {
    return [CbzInfo(path: path, entries: const [], error: 'Could not open archive: $e')];
  } finally {
    input?.closeSync();
  }
}

/// Reads one image entry's bytes by name, parsing the zip to find it. The slow
/// path: pages are normally read through [readPageSync] / [loadPage].
Uint8List readCbzEntry(String path, String entryName) {
  final input = InputFileStream(path);
  try {
    final archive = ZipDecoder().decodeStream(input);
    final file = archive.findFile(entryName);
    final bytes = file?.readBytes();
    if (bytes == null) throw StateError('Page "$entryName" is missing from $path');
    return bytes;
  } finally {
    input.closeSync();
  }
}

// ------------------------------------------------------------- page reads

const _localHeaderSignature = 0x04034b50;
const _localHeaderSize = 30;

/// Stored and deflated, unencrypted pages (practically every CBZ) are read
/// directly; anything else falls back to the archive package.
bool _canReadDirect(PageEntry e) => e.flags & 1 == 0 && (e.method == 0 || e.method == 8);

/// Where the entry's data starts, from its local header; null if the header
/// is not where the central directory said.
int? _dataStart(PageEntry e, Uint8List header) {
  if (header.length < _localHeaderSize) return null;
  final d = ByteData.sublistView(header);
  if (d.getUint32(0, Endian.little) != _localHeaderSignature) return null;
  return e.offset + _localHeaderSize + d.getUint16(26, Endian.little) + d.getUint16(28, Endian.little);
}

Uint8List _inflate(Uint8List raw) {
  final out = ZLibDecoder(raw: true).convert(raw);
  return out is Uint8List ? out : Uint8List.fromList(out);
}

/// The entry's stored bytes, or only the first [limit] of them.
Uint8List? _readRawSync(String path, PageEntry e, {int? limit}) {
  final f = File(path).openSync();
  try {
    f.setPositionSync(e.offset);
    final start = _dataStart(e, f.readSync(_localHeaderSize));
    if (start == null) return null;
    f.setPositionSync(start);
    final want = limit == null ? e.compressedSize : math.min(limit, e.compressedSize);
    final data = f.readSync(want);
    return data.length == want ? data : null;
  } finally {
    f.closeSync();
  }
}

Future<Uint8List?> _readRaw(String path, PageEntry e) async {
  final f = await File(path).open();
  try {
    await f.setPosition(e.offset);
    final start = _dataStart(e, await f.read(_localHeaderSize));
    if (start == null) return null;
    await f.setPosition(start);
    final data = await f.read(e.compressedSize);
    return data.length == e.compressedSize ? data : null;
  } finally {
    await f.close();
  }
}

// ------------------------------------------------------------- page sizes

/// Width and height of each page, from the image headers; null where unknown.
/// Stored pages (what cbz-ripper writes) need only their first bytes read.
Future<List<(int, int)?>> loadPageSizes(String path, List<PageEntry> entries) =>
    runInBackground(() => [for (final e in entries) _pageSizeSync(path, e)], debugLabel: 'page sizes');

(int, int)? _pageSizeSync(String path, PageEntry e) {
  try {
    if (_canReadDirect(e) && e.method == 0) {
      // JPEG headers can sit after a large EXIF/ICC block: 64 KB is plenty.
      final head = _readRawSync(path, e, limit: 64 * 1024);
      if (head != null) {
        final size = imageSize(head);
        if (size != null) return size;
      }
    }
    return imageSize(readPageSync(path, e));
  } catch (_) {
    return null;
  }
}

/// (width, height) of a JPEG, PNG, GIF or WebP image from its first bytes.
(int, int)? imageSize(Uint8List b) {
  final d = ByteData.sublistView(b);
  bool has(int n) => b.length >= n;
  // PNG: signature, then the IHDR chunk.
  if (has(24) && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
    return (d.getUint32(16), d.getUint32(20));
  }
  // GIF
  if (has(10) && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return (d.getUint16(6, Endian.little), d.getUint16(8, Endian.little));
  }
  // WebP: RIFF....WEBP and a VP8 / VP8L / VP8X chunk.
  if (has(30) && b[0] == 0x52 && b[1] == 0x49 && b[8] == 0x57 && b[9] == 0x45) {
    final chunk = String.fromCharCodes(b, 12, 16);
    if (chunk == 'VP8 ') return (d.getUint16(26, Endian.little) & 0x3fff, d.getUint16(28, Endian.little) & 0x3fff);
    if (chunk == 'VP8L') {
      final bits = d.getUint32(21, Endian.little);
      return (1 + (bits & 0x3fff), 1 + ((bits >> 14) & 0x3fff));
    }
    if (chunk == 'VP8X') {
      int u24(int o) => b[o] | b[o + 1] << 8 | b[o + 2] << 16;
      return (1 + u24(24), 1 + u24(27));
    }
    return null;
  }
  // JPEG: walk the segments to a start-of-frame marker.
  if (has(4) && b[0] == 0xFF && b[1] == 0xD8) {
    var i = 2;
    while (i + 9 < b.length) {
      if (b[i] != 0xFF) return null;
      final marker = b[i + 1];
      if (marker == 0xFF) {
        i++; // fill byte
        continue;
      }
      if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2; // no length
        continue;
      }
      final isFrame = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
      if (isFrame) return (d.getUint16(i + 7), d.getUint16(i + 5));
      i += 2 + d.getUint16(i + 2);
    }
  }
  return null;
}

/// One page's bytes: one seek and one read.
Uint8List readPageSync(String path, PageEntry e) {
  final raw = _canReadDirect(e) ? _readRawSync(path, e) : null;
  if (raw == null) return readCbzEntry(path, e.name);
  return e.method == 0 ? raw : _inflate(raw);
}

/// One page's bytes. The file reads are async (dart:io does them off the UI
/// thread), so a stored page needs no isolate; only inflating does.
Future<Uint8List> loadPage(String path, PageEntry e) async {
  final raw = _canReadDirect(e) ? await _readRaw(path, e) : null;
  if (raw == null) return runInBackground(() => readCbzEntry(path, e.name));
  if (e.method == 0) return raw;
  return runInBackground(() => _inflate(raw));
}

/// Where a cover comes from: a page of a CBZ by its entry name, or with no
/// page the first suitable one.
typedef CoverRef = ({String path, String? page});

/// Cover of a CBZ: the given page, or without one its first page. Null if the archive has no images.
///
/// Webtoons cut into pages often open on empty ones, so those are passed
/// over. They give themselves away without being decoded: they take next to
/// no bytes for their size.
Future<Uint8List?> loadCover(String path, {String? page}) => runInBackground(() {
      final chapters = readCbzChapters(path);
      if (page != null) {
        for (final entry in chapters.expand((c) => c.entries)) {
          if (entry.name == page) return readPageSync(path, entry);
        }
        // The file was replaced and has no such page now: pick one again.
      }
      final pages = chapters.first.entries;
      for (final page in pages.take(8)) {
        final bytes = readPageSync(path, page);
        final size = imageSize(bytes);
        if (size == null || bytes.length >= size.$1 * size.$2 * 0.02) return bytes;
      }
      return pages.isEmpty ? null : readPageSync(path, pages.first);
    });

// ---------------------------------------------------------- chapter lists

/// Folder for saved chapter lists, so a title opens without reading its
/// files again. Set at startup; null (as in tests) keeps nothing.
String? chapterCacheDir;

/// The latest background save of a chapter list (never fails), so tests can
/// wait for it before checking or deleting the cache folder.
Future<void> chapterCacheSaved = Future.value();

/// Bump when the saved format or what [readCbzChapters] returns changes.
const _cacheVersion = 1;

/// All chapters in the given CBZ files, in order. With a [cacheKey] (the
/// series path) the lists are saved and reused while each file's
/// modification time and size stay the same.
Future<List<CbzInfo>> loadChapters(List<String> paths, {String? cacheKey}) async {
  final dir = chapterCacheDir;
  final cacheFile = dir == null || cacheKey == null ? null : p.join(dir, '${_hash(cacheKey)}.json');
  if (cacheFile == null) {
    final parsed = await _readParallel(paths);
    return [for (final path in paths) ...parsed[path]!];
  }

  final (:hits, :stamps) = await runInBackground(() => _readCache(cacheFile, paths));
  final misses = [for (final path in paths) if (!hits.containsKey(path)) path];
  final byPath = {...hits, ...await _readParallel(misses)};
  if (misses.isNotEmpty) {
    // Saving can finish after the screen shows; a failed save only costs a re-read next time.
    chapterCacheSaved = runInBackground(() => _writeCache(cacheFile, byPath, stamps)).then((_) {}, onError: (_) {});
  }
  return [for (final path in paths) ...byPath[path]!];
}

/// Reads the CBZs across a few isolates: on phone storage most of the time
/// goes to waiting on the disk, so reads in parallel overlap that wait.
Future<Map<String, List<CbzInfo>>> _readParallel(List<String> paths) async {
  if (paths.isEmpty) return {};
  final workers = math.min(
    math.min(4, math.max(1, Platform.numberOfProcessors - 1)),
    (paths.length + 3) ~/ 4, // not worth an isolate for fewer than ~4 files
  );
  final chunks = [
    for (var w = 0; w < workers; w++) [for (var i = w; i < paths.length; i += workers) paths[i]],
  ];
  final results = await Future.wait([
    for (final chunk in chunks) runInBackground(() => {for (final path in chunk) path: readCbzChapters(path)}),
  ]);
  return {for (final r in results) ...r};
}

String? _stamp(String path) {
  try {
    final s = File(path).statSync();
    if (s.type == FileSystemEntityType.notFound) return null;
    return '${s.modified.millisecondsSinceEpoch}:${s.size}';
  } catch (_) {
    return null;
  }
}

({Map<String, List<CbzInfo>> hits, Map<String, String> stamps}) _readCache(String cacheFile, List<String> paths) {
  final stamps = <String, String>{for (final path in paths) path: ?_stamp(path)};
  final hits = <String, List<CbzInfo>>{};
  try {
    final file = File(cacheFile);
    if (!file.existsSync()) return (hits: hits, stamps: stamps);
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    if (json['v'] != _cacheVersion) return (hits: hits, stamps: stamps);
    final files = json['files'] as Map<String, dynamic>;
    for (final path in paths) {
      final entry = files[path] as Map<String, dynamic>?;
      if (entry == null || stamps[path] == null || entry['s'] != stamps[path]) continue;
      hits[path] = [for (final c in entry['c'] as List) CbzInfo.fromJson(path, c as Map<String, dynamic>)];
    }
  } catch (_) {
    hits.clear(); // unreadable cache: read every file again
  }
  return (hits: hits, stamps: stamps);
}

void _writeCache(String cacheFile, Map<String, List<CbzInfo>> byPath, Map<String, String> stamps) {
  final files = <String, Object>{};
  for (final MapEntry(key: path, value: chapters) in byPath.entries) {
    final stamp = stamps[path];
    // Errors are not saved, so a file that failed is tried again next time.
    if (stamp == null || chapters.any((c) => c.error != null)) continue;
    files[path] = {'s': stamp, 'c': [for (final c in chapters) c.toJson()]};
  }
  final file = File(cacheFile);
  file.parent.createSync(recursive: true);
  final tmp = File('$cacheFile.${DateTime.now().microsecondsSinceEpoch}.tmp');
  tmp.writeAsStringSync(jsonEncode({'v': _cacheVersion, 'files': files}));
  tmp.renameSync(cacheFile);
}

/// FNV-1a, for a file name that stays the same across runs.
String _hash(String s) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode(s)) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16).padLeft(8, '0');
}
