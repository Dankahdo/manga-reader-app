import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_reader/library/auto_backup.dart';
import 'package:manga_reader/library/backup.dart';
import 'package:manga_reader/library/cbz.dart';
import 'package:manga_reader/library/ripper.dart';
import 'package:manga_reader/library/store.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// A PNG header claiming [width] x [height], padded like a real file.
Uint8List fakePng(int width, int height) {
  final b = Uint8List(2000)..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  ByteData.sublistView(b)
    ..setUint32(16, width)
    ..setUint32(20, height);
  return b;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mr_integrations'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('page sizes come from the image headers, stored or deflated', () async {
    final archive = Archive()
      ..addFile(ArchiveFile.noCompress('001.png', 2000, fakePng(800, 1200)))
      ..addFile(ArchiveFile.noCompress('002.png', 2000, fakePng(1600, 1200)))
      ..addFile(ArchiveFile('003.png', 2000, fakePng(810, 1190))); // deflated
    final path = p.join(tmp.path, 'c.cbz');
    File(path).writeAsBytesSync(ZipEncoder().encode(archive));
    final info = (await loadChapters([path])).single;
    expect(await loadPageSizes(path, info.entries), [(800, 1200), (1600, 1200), (810, 1190)]);
  });

  group('automatic backups', () {
    test('write the latest and a daily copy, skip when nothing changed, keep a week', () async {
      final dir = p.join(tmp.path, 'Sync', 'manga');
      SharedPreferences.setMockInitialValues({'libraryPath': tmp.path, 'page:x': 1});
      final store = await AppStore.load();
      final day = DateTime(2026, 12, 10, 9);

      expect(await runAutoBackup(store, now: day), isNull); // off until a folder is set
      await store.setAutoBackupDir(dir);
      // Old daily copies from earlier weeks.
      Directory(dir).createSync(recursive: true);
      for (var d = 1; d <= 9; d++) {
        File(p.join(dir, 'manga-reader-backup-2026-11-0$d.json')).writeAsStringSync('{}');
      }

      expect(await runAutoBackup(store, now: day), p.join(dir, autoBackupFile));
      final latest = decodeBackup(File(p.join(dir, autoBackupFile)).readAsStringSync(), tmp.path);
      expect(latest, {'page:x': 1});
      expect(File(p.join(dir, 'manga-reader-backup-2026-12-10.json')).existsSync(), isTrue);
      final dated = Directory(dir).listSync().map((e) => p.basename(e.path)).where((n) => n.contains('-20')).toList();
      expect(dated, hasLength(keepDays));
      expect(store.lastAutoBackup, day.millisecondsSinceEpoch);

      // Same values an hour later: nothing to do.
      expect(await runAutoBackup(store, now: day.add(const Duration(hours: 1))), isNull);
      // A change: backed up again.
      await store.savePage('x', 5, 10);
      expect(await runAutoBackup(store, now: day.add(const Duration(hours: 2))), isNotNull);
      expect(decodeBackup(File(p.join(dir, autoBackupFile)).readAsStringSync(), tmp.path)['page:x'], 5);
      // Nothing changed but a day went by: backed up.
      expect(await runAutoBackup(store, now: day.add(const Duration(days: 1, hours: 3))), isNotNull);
      expect(File(p.join(dir, 'manga-reader-backup-2026-12-11.json')).existsSync(), isTrue);
    });
  });

  group('cbz-ripper client', () {
    late HttpServer server;
    final requests = <String, Object?>{};

    setUp(() async {
      requests.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        requests[req.uri.path] = body.isEmpty ? null : jsonDecode(body);
        final res = req.response;
        switch (req.uri.path) {
          case '/api/inspect':
            res.headers.contentType = ContentType.json;
            res.write(jsonEncode({
              'title': 'Series',
              'chapters': [
                {'number': 1, 'title': 'Ch. 1', 'url': 'https://example.org/c1'},
                {'number': 2, 'title': 'Ch. 2', 'url': 'https://example.org/c2'},
              ],
            }));
          case '/api/download':
            res.headers.contentType = ContentType.json;
            res.write(jsonEncode({'jobId': 'job-1'}));
          case '/api/jobs/job-1/events':
            res.headers.contentType = ContentType('text', 'event-stream');
            for (final e in [
              {'type': 'chapter', 'index': 0, 'total': 1, 'title': 'Ch. 2'},
              {'type': 'pages', 'done': 1, 'of': 2},
              {'type': 'log', 'msg': 'hi'},
              {'type': 'done', 'ok': 1, 'failed': [], 'incomplete': [], 'folder': '/lib/Series'},
            ]) {
              res.write('data: ${jsonEncode(e)}\n\n');
              await res.flush();
            }
          default:
            res.statusCode = 404;
            res.headers.contentType = ContentType.json;
            res.write(jsonEncode({'error': 'Not found'}));
        }
        await res.close();
      });
    });
    tearDown(() => server.close(force: true));

    test('lists chapters and downloads the new ones with progress', () async {
      final client = RipperClient('http://127.0.0.1:${server.port}');
      addTearDown(client.close);
      const source = SeriesSource(url: 'https://example.org/series', lang: 'en');

      final found = await client.inspect(source);
      expect(found.title, 'Series');
      expect(requests['/api/inspect'], {'urls': 'https://example.org/series', 'lang': 'en'});
      final fresh = newRemoteChapters(found.chapters, {1});
      expect(fresh.single['title'], 'Ch. 2');

      final events = await client.download(seriesTitle: 'Series', chapters: fresh, source: source).toList();
      final sent = requests['/api/download'] as Map;
      expect(sent['seriesTitle'], 'Series');
      expect(sent['mode'], 'per-chapter');
      expect(sent['source'], {'url': 'https://example.org/series', 'lang': 'en'});
      expect(events.map((e) => e.runtimeType), [RipperChapterStarted, RipperPages, RipperLog, RipperDone]);
      final done = events.last as RipperDone;
      expect((done.ok, done.failed, done.folder), (1, 0, '/lib/Series'));
    });

    test('explains when cbz-ripper is not running', () async {
      final port = server.port;
      await server.close(force: true);
      final client = RipperClient('http://127.0.0.1:$port');
      addTearDown(client.close);
      expect(
        () => client.inspect(const SeriesSource(url: 'https://example.org/s')),
        throwsA(isA<RipperException>().having((e) => e.message, 'message', contains('node server.js'))),
      );
    });
  });

  test('series source file round-trips', () {
    expect(SeriesSource.read(tmp.path), isNull);
    const SeriesSource(url: 'https://example.org/s', lang: 'fr', rtl: false).write(tmp.path);
    final read = SeriesSource.read(tmp.path)!;
    expect((read.url, read.lang, read.rtl), ('https://example.org/s', 'fr', false));
  });
}
