import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Talks to tools/cbz-ripper (a local Node server) to find and download a
/// series' new chapters. See tools/cbz-ripper/README.md.

/// Where a series was downloaded from. cbz-ripper writes it to
/// `<series folder>/.source.json`; the app writes it too when the user types
/// the link, so both tools share it.
class SeriesSource {
  const SeriesSource({required this.url, this.lang = 'en', this.rtl = true});

  final String url;
  final String lang;
  final bool rtl;

  static const fileName = '.source.json';

  static SeriesSource? read(String seriesDir) {
    try {
      final file = File(p.join(seriesDir, fileName));
      if (!file.existsSync()) return null;
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final url = j['url'];
      if (url is! String || url.isEmpty) return null;
      return SeriesSource(
        url: url,
        lang: j['lang'] is String ? j['lang'] as String : 'en',
        rtl: j['rtl'] is bool ? j['rtl'] as bool : true,
      );
    } catch (_) {
      return null;
    }
  }

  void write(String seriesDir) => File(p.join(seriesDir, fileName))
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert({'url': url, 'lang': lang, 'rtl': rtl}));
}

class RipperException implements Exception {
  RipperException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What cbz-ripper found for a series link.
class RipperSeries {
  RipperSeries(this.title, this.chapters);
  final String title;

  /// As cbz-ripper returns them; sent back unchanged to download.
  final List<Map<String, dynamic>> chapters;
}

double? remoteChapterNumber(Map<String, dynamic> chapter) => switch (chapter['number']) {
      final num n => n.toDouble(),
      _ => null,
    };

/// The chapters of [remote] whose numbers aren't in [have], one per number
/// (the first, which is the one cbz-ripper pre-selects when several groups
/// translated a chapter), in reading order. Chapters without a number can't
/// be matched, so they are left out.
List<Map<String, dynamic>> newRemoteChapters(List<Map<String, dynamic>> remote, Set<double> have) {
  final picked = <double, Map<String, dynamic>>{};
  for (final c in remote) {
    final n = remoteChapterNumber(c);
    if (n == null || have.contains(n) || c['dup'] == true) continue;
    picked.putIfAbsent(n, () => c);
  }
  return (picked.entries.toList()..sort((a, b) => a.key.compareTo(b.key))).map((e) => e.value).toList();
}

/// One progress event from a download job (see lib/jobs.js in cbz-ripper).
sealed class RipperEvent {
  const RipperEvent();

  static RipperEvent? parse(Map<String, dynamic> e) => switch (e['type']) {
        'chapter' => RipperChapterStarted((e['index'] as num).toInt(), (e['total'] as num).toInt(), '${e['title']}'),
        'pages' => RipperPages((e['done'] as num).toInt(), (e['of'] as num).toInt()),
        'log' => RipperLog('${e['msg']}'),
        'done' => RipperDone(
            folder: '${e['folder']}',
            ok: (e['ok'] as num?)?.toInt() ?? 0,
            failed: (e['failed'] as List?)?.length ?? 0,
          ),
        'error' => RipperError('${e['msg']}'),
        _ => null,
      };
}

class RipperChapterStarted extends RipperEvent {
  const RipperChapterStarted(this.index, this.total, this.title);
  final int index, total;
  final String title;
}

class RipperPages extends RipperEvent {
  const RipperPages(this.done, this.of);
  final int done, of;
}

class RipperLog extends RipperEvent {
  const RipperLog(this.message);
  final String message;
}

class RipperDone extends RipperEvent {
  const RipperDone({required this.folder, required this.ok, required this.failed});
  final String folder;
  final int ok, failed;
}

class RipperError extends RipperEvent {
  const RipperError(this.message);
  final String message;
}

class RipperClient {
  RipperClient(String baseUrl) : _base = Uri.parse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/');

  final Uri _base;
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 3);

  void close() => _http.close(force: true);

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> body) async {
    final HttpClientResponse res;
    try {
      final req = await _http.postUrl(_base.resolve(path));
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
      res = await req.close();
    } on SocketException {
      throw RipperException("Can't reach cbz-ripper at $_base.\nStart it with: node server.js (in tools/cbz-ripper).");
    } on HttpException catch (e) {
      throw RipperException("Can't reach cbz-ripper at $_base: ${e.message}");
    }
    final text = await res.transform(utf8.decoder).join();
    Object? json;
    try {
      json = jsonDecode(text);
    } catch (_) {
      throw RipperException('cbz-ripper sent an unexpected reply (HTTP ${res.statusCode}).');
    }
    if (json is! Map<String, dynamic>) throw RipperException('cbz-ripper sent an unexpected reply.');
    if (res.statusCode != 200) throw RipperException('${json['error'] ?? 'HTTP ${res.statusCode}'}');
    return json;
  }

  /// Lists the chapters behind a series link.
  Future<RipperSeries> inspect(SeriesSource source) async {
    final r = await _post('api/inspect', {'urls': source.url, 'lang': source.lang});
    final chapters = [for (final c in (r['chapters'] as List? ?? const [])) (c as Map).cast<String, dynamic>()];
    return RipperSeries('${r['title'] ?? ''}', chapters);
  }

  /// Starts downloading [chapters] into the folder named [seriesTitle], one
  /// CBZ per chapter. Returns the job's progress.
  Stream<RipperEvent> download({
    required String seriesTitle,
    required List<Map<String, dynamic>> chapters,
    required SeriesSource source,
  }) async* {
    final r = await _post('api/download', {
      'seriesTitle': seriesTitle,
      'chapters': chapters,
      'mode': 'per-chapter',
      'rtl': source.rtl,
      'source': {'url': source.url, 'lang': source.lang},
    });
    final HttpClientResponse res;
    try {
      res = await (await _http.getUrl(_base.resolve('api/jobs/${r['jobId']}/events'))).close();
    } on SocketException {
      throw RipperException('Lost the connection to cbz-ripper.');
    }
    // Server-sent events: "data: {json}" lines, one blank line between events.
    await for (final line in res.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final event = RipperEvent.parse(jsonDecode(line.substring(5).trim()) as Map<String, dynamic>);
      if (event == null) continue;
      yield event;
      if (event is RipperDone || event is RipperError) return;
    }
  }
}
