import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'backup.dart';
import 'store.dart';

/// Automatic backups to a folder the user picks (a synced folder, say, to
/// carry progress between devices). Each run writes `manga-reader-backup.json`
/// (always the latest) and a copy for the day, keeping the last [keepDays].

const autoBackupFile = 'manga-reader-backup.json';
const keepDays = 7;
final _dated = RegExp(r'^manga-reader-backup-\d{4}-\d{2}-\d{2}\.json$');

/// What the last backup this run held, to skip writing the same thing again.
String? _lastWritten;

/// Backs up if automatic backups are on and either something changed since
/// the last backup this run, or the last one is a day old (or [force]).
/// Returns the file written, or null if nothing was due.
Future<String?> runAutoBackup(AppStore store, {bool force = false, DateTime? now}) async {
  final dir = store.autoBackupDir;
  if (dir == null) return null;
  now ??= DateTime.now();
  final values = store.snapshot();
  final fingerprint = jsonEncode(values);
  final last = store.lastAutoBackup;
  final dayOld = last == null || now.millisecondsSinceEpoch - last >= const Duration(days: 1).inMilliseconds;
  if (!force && !dayOld && fingerprint == _lastWritten) return null;

  final text = encodeBackup(values, store.libraryPath);
  await Directory(dir).create(recursive: true);
  final target = p.join(dir, autoBackupFile);
  // Write next to it, then swap in, so a sync client never picks up half a file.
  final temp = File('$target.tmp');
  await temp.writeAsString(text, flush: true);
  await temp.rename(target);
  final day = '${now.year}-${_two(now.month)}-${_two(now.day)}';
  await File(p.join(dir, 'manga-reader-backup-$day.json')).writeAsString(text, flush: true);
  await _prune(dir);

  _lastWritten = fingerprint;
  await store.setLastAutoBackup(now.millisecondsSinceEpoch);
  return target;
}

String _two(int n) => n.toString().padLeft(2, '0');

/// Keeps the [keepDays] newest daily copies.
Future<void> _prune(String dir) async {
  final dated = [
    await for (final e in Directory(dir).list())
      if (e is File && _dated.hasMatch(p.basename(e.path))) e,
  ]..sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
  for (final old in dated.skip(keepDays)) {
    try {
      await old.delete();
    } catch (_) {}
  }
}
