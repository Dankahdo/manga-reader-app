import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'cbz.dart';

/// Colours to tell arcs apart; faded tones that show on both the
/// light and the dark theme. Arcs save an index into this list, so keep the order.
const arcColors = <Color>[
  Color(0xFF7BA7C2), // blue
  Color(0xFF7FB093), // green
  Color(0xFFDBA25C), // orange
  Color(0xFFA78DBA), // purple
  Color(0xFF69B0B0), // cyan
  Color(0xFFD48C9C), // pink
  Color(0xFFB7B768), // lime
  Color(0xFFA78B76), // brown
];

/// A named run of chapters, from [startKey] to [endKey] inclusive (chapter
/// keys, so the range survives re-scans and new chapters being added).
class Arc {
  const Arc({required this.name, required this.startKey, required this.endKey, required this.color});

  final String name;
  final String startKey;
  final String endKey;

  /// Index into [arcColors].
  final int color;

  Color get colorValue => arcColors[color % arcColors.length];

  Arc copyWith({String? name, String? startKey, String? endKey, int? color}) => Arc(
        name: name ?? this.name,
        startKey: startKey ?? this.startKey,
        endKey: endKey ?? this.endKey,
        color: color ?? this.color,
      );

  Map<String, Object> toJson() => {'name': name, 'start': startKey, 'end': endKey, 'color': color};

  factory Arc.fromJson(Map<String, dynamic> j) => Arc(
        name: j['name'] as String,
        startKey: j['start'] as String,
        endKey: j['end'] as String,
        color: j['color'] as int,
      );

  /// First and last chapter index, in reading order; null if either chapter
  /// is no longer in the series.
  (int, int)? range(List<CbzInfo> chapters) {
    final a = chapters.indexWhere((c) => c.key == startKey);
    final b = chapters.indexWhere((c) => c.key == endKey);
    if (a < 0 || b < 0) return null;
    return a <= b ? (a, b) : (b, a);
  }
}

/// For each chapter, the index of the arc it belongs to (the first one, if
/// arcs overlap), or null.
List<int?> arcOfChapters(List<Arc> arcs, List<CbzInfo> chapters) {
  final result = List<int?>.filled(chapters.length, null);
  for (var a = 0; a < arcs.length; a++) {
    final r = arcs[a].range(chapters);
    if (r == null) continue;
    for (var i = r.$1; i <= r.$2; i++) {
      result[i] ??= a;
    }
  }
  return result;
}

/// A run of consecutive chapters (in display order) in the same arc, or in
/// no arc ([arc] null).
class ArcSegment {
  ArcSegment(this.arc, this.chapters);
  final int? arc;
  final List<int> chapters;
}

// ------------------------------------------------------- import from text

/// One line of pasted arc text: "Enies Lobby 375-430", "Romance Dawn: 1-7",
/// "Elbaph 1126-" (to the newest chapter), "Loguetown (ch. 96-100)".
class ArcLine {
  const ArcLine(this.name, this.start, this.end, {required this.openEnded});
  final String name;
  final double start;

  /// Null when [openEnded] (runs to the last chapter) or for a single chapter.
  final double? end;
  final bool openEnded;
}

final _arcLine = RegExp(
  // "ch"/"c" only after a space or separator, so "Magic 5-9" keeps its "c".
  r'^(?<name>.*?\S)\s*[:|,(\t]?\s*(?:(?<=[\s:|,(\t])(?:chapters?|chs?|c)\.?\s*)?(?<start>\d+(?:\.\d+)?)'
  r'\s*(?:(?<dash>-|–|—|~|\bto\b)\s*(?<end>\d+(?:\.\d+)?)?)?\s*\)?\s*$',
  caseSensitive: false,
);

/// Parses pasted lines into arcs; lines that don't fit go to `skipped`.
({List<ArcLine> arcs, List<String> skipped}) parseArcText(String text) {
  final arcs = <ArcLine>[];
  final skipped = <String>[];
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final m = _arcLine.firstMatch(line);
    final start = m == null ? null : double.tryParse(m.namedGroup('start')!);
    final name = m?.namedGroup('name')?.replaceAll(RegExp(r'[\s:|,(\-–—]+$'), '').trim();
    if (m == null || start == null || name == null || name.isEmpty) {
      skipped.add(line);
      continue;
    }
    final end = m.namedGroup('end');
    arcs.add(ArcLine(
      name,
      start,
      end == null ? null : double.parse(end),
      openEnded: m.namedGroup('dash') != null && end == null,
    ));
  }
  return (arcs: arcs, skipped: skipped);
}

/// The first and last chapter index an [ArcLine] covers, matching its numbers
/// against the chapters' numbers (or positions, for chapters without one).
/// Null if no chapter falls in it.
(int, int)? resolveArcLine(ArcLine line, List<CbzInfo> chapters) {
  if (chapters.isEmpty) return null;
  double numberAt(int i) => chapterNumber(chapters[i]) ?? (i + 1).toDouble();
  final hi = line.openEnded ? double.infinity : (line.end ?? line.start);
  final lo = math.min(line.start, hi), top = math.max(line.start, hi);
  int? first, last;
  for (var i = 0; i < chapters.length; i++) {
    final n = numberAt(i);
    if (n >= lo && n <= top) {
      first ??= i;
      last = i;
    }
  }
  return first == null ? null : (first, last!);
}

/// Splits [order] (chapter indices as shown) into runs by arc.
List<ArcSegment> arcSegments(List<int> order, List<int?> arcOf) {
  final segments = <ArcSegment>[];
  for (final i in order) {
    final arc = arcOf[i];
    if (segments.isEmpty || segments.last.arc != arc) segments.add(ArcSegment(arc, []));
    segments.last.chapters.add(i);
  }
  return segments;
}
