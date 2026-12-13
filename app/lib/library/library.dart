import 'dart:io';

import 'package:path/path.dart' as p;

import '../util/background.dart';
import '../util/natural_sort.dart';

/// A title in the library. Layout on disk (matches what tools/cbz-ripper writes):
///
///     library/Series name/*.cbz   -> one series, each CBZ is a chapter
///     library/Name.cbz            -> a one-file series (oneshot or combined volume)
class Series {
  const Series({required this.name, required this.path, required this.chapterPaths});

  final String name;

  /// Folder path, or the CBZ path for one-file series. Used as a stable key.
  final String path;
  final List<String> chapterPaths;
}

class LibraryException implements Exception {
  LibraryException(this.message);
  final String message;
  @override
  String toString() => message;
}

bool isComicArchive(String path) {
  final ext = p.extension(path).toLowerCase();
  return ext == '.cbz' || ext == '.zip';
}

List<Series> scanLibrarySync(String root) {
  final dir = Directory(root);
  if (!dir.existsSync()) throw LibraryException('Folder not found:\n$root');
  final series = <Series>[];
  for (final entity in dir.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    if (name.startsWith('.')) continue;
    if (entity is Directory) {
      final chapters = _chapterFiles(entity);
      if (chapters.isNotEmpty) series.add(Series(name: name, path: entity.path, chapterPaths: chapters));
    } else if (entity is File && isComicArchive(entity.path)) {
      series.add(Series(name: p.basenameWithoutExtension(name), path: entity.path, chapterPaths: [entity.path]));
    }
  }
  series.sort((a, b) => compareNatural(a.name, b.name));
  return series;
}

Future<List<Series>> scanLibrary(String root) => runInBackground(() => scanLibrarySync(root), debugLabel: 'library scan');

/// Reads one series' chapter files again (after new chapters were downloaded).
Series rescanSeries(Series series) {
  final dir = Directory(series.path);
  if (!dir.existsSync()) return series;
  return Series(name: series.name, path: series.path, chapterPaths: _chapterFiles(dir));
}

List<String> _chapterFiles(Directory dir) => dir
    .listSync(followLinks: false)
    .whereType<File>()
    .map((f) => f.path)
    .where(isComicArchive)
    .toList()
  ..sort((a, b) => compareNatural(p.basename(a), p.basename(b)));
