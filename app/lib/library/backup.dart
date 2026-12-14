import 'dart:convert';

import 'package:path/path.dart' as p;

/// Backups of progress, bookmarks, arcs and settings.
///
/// Saved values are keyed by file paths (`page:<chapter path>`), which differ
/// between a PC and a phone. In a backup every path inside the library folder
/// is written relative to it ("{library}/One Piece/One Piece - c0001.cbz"),
/// and restoring puts it back under the library folder of the device it is
/// restored on, so a backup moves between devices.

const _format = 'manga_reader-backup';
const _version = 1;
const _libraryToken = '{library}';

/// Saved keys whose part after the prefix is a series or chapter path.
const _pathKeyPrefixes = [
  'page:', 'pages:', 'last:', 'mode:', 'bookmarks:', 'read:', 'arcs:', 'seen:', 'readAt:', 'fit:', 'spread:', 'cover:', //
];

class BackupException implements Exception {
  BackupException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// "D:\lib\One Piece\x.cbz#0003" -> "{library}/One Piece/x.cbz#0003".
/// Paths outside [root] are kept as they are.
String relativizePath(String path, String root) {
  if (root.isEmpty || !path.startsWith(root)) return path;
  final rest = path.substring(root.length);
  if (rest.isNotEmpty && rest[0] != '/' && rest[0] != r'\') return path; // "D:\lib2" is not inside "D:\lib"
  // Only the file path part has OS separators; a "#group" suffix is a zip folder name.
  final hash = rest.indexOf('#');
  final filePart = hash < 0 ? rest : rest.substring(0, hash);
  final group = hash < 0 ? '' : rest.substring(hash);
  final segments = filePart.split(RegExp(r'[\\/]+')).where((s) => s.isNotEmpty);
  return [_libraryToken, ...segments].join('/') + group;
}

/// The reverse of [relativizePath], joining with this device's separator the
/// way the library scan builds paths.
String absolutizePath(String path, String root) {
  if (!path.startsWith('$_libraryToken/') && path != _libraryToken) return path;
  final rest = path.substring(_libraryToken.length);
  final hash = rest.indexOf('#');
  final filePart = hash < 0 ? rest : rest.substring(0, hash);
  final group = hash < 0 ? '' : rest.substring(hash);
  final segments = filePart.split('/').where((s) => s.isNotEmpty);
  return p.joinAll([root, ...segments]) + group;
}

Object _mapValue(String key, Object value, String Function(String) mapPath) {
  if (key.startsWith('last:') && value is String) return mapPath(value);
  if ((key.startsWith('bookmarks:') || key.startsWith('read:')) && value is List) return [for (final v in value) mapPath(v as String)];
  // A cover is a file and the name of a page inside it.
  if (key.startsWith('cover:') && value is List && value.length == 2) return [mapPath(value[0] as String), value[1] as String];
  if (key.startsWith('arcs:') && value is String) {
    final arcs = jsonDecode(value) as List;
    return jsonEncode([
      for (final a in arcs.cast<Map<String, dynamic>>())
        {...a, 'start': mapPath(a['start'] as String), 'end': mapPath(a['end'] as String)},
    ]);
  }
  return value;
}

String _mapKey(String key, String Function(String) mapPath) {
  for (final prefix in _pathKeyPrefixes) {
    if (key.startsWith(prefix)) return prefix + mapPath(key.substring(prefix.length));
  }
  return key;
}

Map<String, Object> _mapAll(Map<String, Object> values, String Function(String) mapPath) => {
      for (final MapEntry(:key, :value) in values.entries) _mapKey(key, mapPath): _mapValue(key, value, mapPath),
    };

/// The backup file's text for saved [values] of a library at [root].
String encodeBackup(Map<String, Object> values, String root, {DateTime? now}) {
  return const JsonEncoder.withIndent(' ').convert({
    'format': _format,
    'version': _version,
    'exported': (now ?? DateTime.now()).toIso8601String(),
    'values': _mapAll(values, (path) => relativizePath(path, root)),
  });
}

/// The values in a backup file, with paths under the library folder [root].
/// Throws [BackupException] if the text is not a backup.
Map<String, Object> decodeBackup(String text, String root) {
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    throw BackupException('This file is not a Manga Reader backup.');
  }
  if (json is! Map || json['format'] != _format || json['values'] is! Map) {
    throw BackupException('This file is not a Manga Reader backup.');
  }
  if ((json['version'] as int? ?? 0) > _version) {
    throw BackupException('This backup was made by a newer version of the app.');
  }
  final values = <String, Object>{
    for (final MapEntry(:key, :value) in (json['values'] as Map).entries)
      if (value is bool || value is num || value is String)
        key as String: value as Object
      else if (value is List)
        key as String: [for (final v in value) '$v'],
  };
  return _mapAll(values, (path) => absolutizePath(path, root));
}
