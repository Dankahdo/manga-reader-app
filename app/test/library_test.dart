import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_reader/library/arcs.dart';
import 'package:manga_reader/library/cbz.dart';
import 'package:manga_reader/library/library.dart';
import 'package:manga_reader/library/store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:manga_reader/util/natural_sort.dart';
import 'package:path/path.dart' as p;

/// Writes a CBZ like tools/cbz-ripper does: stored pages + ComicInfo.xml.
void writeCbz(String path, List<String> pageNames, {String? comicInfo, bool stored = false}) {
  final archive = Archive();
  for (final name in pageNames) {
    // Repeated text so deflate actually compresses it.
    final bytes = Uint8List.fromList(utf8.encode('image:$name ' * 50));
    archive.addFile(stored ? ArchiveFile.noCompress(name, bytes.length, bytes) : ArchiveFile(name, bytes.length, bytes));
  }
  if (comicInfo != null) {
    final bytes = Uint8List.fromList(utf8.encode(comicInfo));
    archive.addFile(ArchiveFile('ComicInfo.xml', bytes.length, bytes));
  }
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

void main() {
  group('compareNatural', () {
    test('orders numbers by value', () {
      final names = ['Ch 10', 'Ch 2', 'ch 1', 'Ch 2.5', 'c0003'];
      names.sort(compareNatural);
      expect(names, ['c0003', 'ch 1', 'Ch 2', 'Ch 2.5', 'Ch 10']);
    });
    test('handles leading zeros and huge numbers', () {
      expect(compareNatural('p007', 'p7'), 0);
      expect(compareNatural('x99999999999999999999999', 'x100000000000000000000000'), lessThan(0));
    });
    test('edge cases', () {
      expect(compareNatural('', ''), 0);
      expect(compareNatural('', 'a'), lessThan(0));
      expect(compareNatural('a', 'A'), 0);
      expect(compareNatural('0', '00'), 0);
      expect(compareNatural('a1', 'a1b'), lessThan(0));
      expect(compareNatural('abc', 'ab'), greaterThan(0));
      expect(compareNatural('1a', 'a'), lessThan(0)); // digits sort before letters
      final pages = ['img10.png', 'img2.png', 'img1.png', 'IMG01b.png'];
      pages.sort(compareNatural);
      expect(pages, ['img1.png', 'IMG01b.png', 'img2.png', 'img10.png']);
    });
  });

  test('bookmarks toggle per series', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await AppStore.load();
    expect(await store.toggleBookmark('/s', 'a.cbz'), isTrue);
    expect(await store.toggleBookmark('/s', 'b.cbz#2'), isTrue);
    expect(store.bookmarks('/s'), {'a.cbz', 'b.cbz#2'});
    expect(store.bookmarks('/other'), isEmpty);
    expect(await store.toggleBookmark('/s', 'a.cbz'), isFalse);
    expect(store.isBookmarked('/s', 'a.cbz'), isFalse);
    expect(store.isBookmarked('/s', 'b.cbz#2'), isTrue);
  });

  group('arcs', () {
    final chapters = [for (var i = 0; i < 6; i++) CbzInfo(path: 'c$i.cbz', entries: const [])];
    Arc arc(String name, int a, int b) => Arc(name: name, startKey: 'c$a.cbz', endKey: 'c$b.cbz', color: 0);

    test('assigns chapters to arcs and splits the display order into runs', () {
      final arcs = [arc('A', 1, 2), arc('B', 4, 3), arc('Gone', 0, 0).copyWith(endKey: 'missing.cbz')];
      final arcOf = arcOfChapters(arcs, chapters);
      expect(arcOf, [null, 0, 0, 1, 1, null]);
      expect(arcs[1].range(chapters), (3, 4)); // reversed ends are put in order
      expect(arcs[2].range(chapters), isNull);

      String runs(List<int> order) =>
          arcSegments(order, arcOf).map((s) => '${s.arc ?? '-'}:${s.chapters.join(',')}').join(' ');
      expect(runs([0, 1, 2, 3, 4, 5]), '-:0 0:1,2 1:3,4 -:5');
      expect(runs([5, 4, 3, 2, 1, 0]), '-:5 1:4,3 0:2,1 -:0');
    });

    test('are saved per series', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await AppStore.load();
      expect(store.arcs('/s'), isEmpty);
      await store.setArcs('/s', [arc('Intro', 0, 2).copyWith(color: 3)]);
      final loaded = store.arcs('/s').single;
      expect((loaded.name, loaded.startKey, loaded.endKey, loaded.color), ('Intro', 'c0.cbz', 'c2.cbz', 3));
      expect(store.arcs('/other'), isEmpty);
      await store.setArcs('/s', []);
      expect(store.arcs('/s'), isEmpty);
    });

    test('chapter labels use the ComicInfo number when there is one', () {
      expect(chapterLabel(CbzInfo(path: 'x', entries: const [], number: 12), 0), '12');
      expect(chapterLabel(CbzInfo(path: 'x', entries: const [], number: 12.5), 0), '12.5');
      expect(chapterLabel(CbzInfo(path: 'x', entries: const []), 4), '5');
    });
  });

  group('library on disk', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('manga_lib_'));
    tearDown(() => root.deleteSync(recursive: true));

    test('scans series folders and loose CBZs', () {
      writeCbz(p.join(root.path, 'Beta', 'Beta - c0010.cbz'), ['001.jpg']);
      writeCbz(p.join(root.path, 'Beta', 'Beta - c0002.cbz'), ['001.jpg']);
      writeCbz(p.join(root.path, 'alpha oneshot.cbz'), ['001.jpg']);
      Directory(p.join(root.path, 'Empty')).createSync();
      File(p.join(root.path, 'Beta', 'notes.txt')).writeAsStringSync('ignore me');

      final series = scanLibrarySync(root.path);
      expect(series.map((s) => s.name), ['alpha oneshot', 'Beta']);
      expect(series[1].chapterPaths.map(p.basename), ['Beta - c0002.cbz', 'Beta - c0010.cbz']);
    });

    test('missing folder gives a readable error', () {
      expect(() => scanLibrarySync(p.join(root.path, 'nope')), throwsA(isA<LibraryException>()));
    });

    test('reads pages in natural order, skips junk, parses ComicInfo', () {
      final path = p.join(root.path, 'x.cbz');
      writeCbz(path, ['10.jpg', '2.png', '1.webp', '__MACOSX/._1.jpg', '.hidden.jpg', 'readme.txt'],
          comicInfo: '<ComicInfo><Title>Vol. 1 Ch. 2 - Tom &amp; Jerry</Title><Number>2.5</Number></ComicInfo>');
      final chapters = readCbzChapters(path);
      expect(chapters, hasLength(1));
      final info = chapters.single;
      expect(info.key, path);
      expect(info.pages, ['1.webp', '2.png', '10.jpg']);
      expect(info.title, 'Vol. 1 Ch. 2 - Tom & Jerry');
      expect(info.number, 2.5);
      expect(info.error, isNull);
      expect(utf8.decode(readCbzEntry(path, '2.png')), 'image:2.png ' * 50);
    });

    for (final stored in [false, true]) {
      test('reads pages straight from their offsets (${stored ? 'stored' : 'deflated'})', () async {
        final path = p.join(root.path, 'direct.cbz');
        writeCbz(path, ['a/1.jpg', 'a/2.jpg', 'b/1.jpg'], stored: stored, comicInfo: '<ComicInfo/>');
        final chapters = readCbzChapters(path);
        expect(chapters.first.entries.first.method, stored ? 0 : 8);
        for (final chapter in chapters) {
          for (final entry in chapter.entries) {
            final expected = 'image:${entry.name} ' * 50;
            expect(utf8.decode(readPageSync(path, entry)), expected);
            expect(utf8.decode(await loadPage(path, entry)), expected);
          }
        }
        expect(utf8.decode((await loadCover(path))!), 'image:a/1.jpg ' * 50);
      });
    }

    test('the cover is the first page with something on it', () async {
      // Headers of 1000 x 1000 PNGs, padded to the weight of their drawing.
      Uint8List page(int bytes) => Uint8List(bytes)
        ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
        ..setAll(12, [...'IHDR'.codeUnits, 0, 0, 0x03, 0xE8, 0, 0, 0x03, 0xE8]);
      String cbz(String name, List<int> weights) {
        final archive = Archive();
        for (final (i, w) in weights.indexed) {
          archive.addFile(ArchiveFile('${i + 1}.png', w, page(w)));
        }
        final path = p.join(root.path, name);
        File(path).writeAsBytesSync(ZipEncoder().encode(archive));
        return path;
      }

      expect((await loadCover(cbz('webtoon.cbz', [1700, 9900, 72000, 80000])))!.length, 72000);
      expect((await loadCover(cbz('manga.cbz', [90000, 80000])))!.length, 90000);
      expect((await loadCover(cbz('empty.cbz', [1700, 1800])))!.length, 1700); // nothing better: the first

      // A picked page is used whatever is on it, unless it is gone.
      final manga = p.join(root.path, 'manga.cbz');
      expect((await loadCover(manga, page: '2.png'))!.length, 80000);
      expect((await loadCover(manga, page: '9.png'))!.length, 90000);
    });

    test('a picked cover is kept per series and dropped when its file is gone', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await AppStore.load();
      const series = Series(name: 'S', path: 'lib/S', chapterPaths: ['lib/S/1.cbz', 'lib/S/2.cbz']);
      expect(store.coverOf(series), (path: 'lib/S/1.cbz', page: null));
      await store.setCover(series.path, (path: 'lib/S/2.cbz', page: '004.png'));
      expect(store.coverOf(series), (path: 'lib/S/2.cbz', page: '004.png'));
      const shorter = Series(name: 'S', path: 'lib/S', chapterPaths: ['lib/S/1.cbz']);
      expect(store.coverOf(shorter), (path: 'lib/S/1.cbz', page: null));
      await store.setCover(series.path, null);
      expect(store.cover(series.path), isNull);
    });

    test('a wrong offset falls back to finding the page by name', () {
      final path = p.join(root.path, 'x.cbz');
      writeCbz(path, ['1.jpg', '2.jpg']);
      final real = readCbzChapters(path).single.entries[1];
      final bad = PageEntry(name: real.name, offset: 3, compressedSize: real.compressedSize, method: real.method, flags: 0);
      expect(utf8.decode(readPageSync(path, bad)), 'image:2.jpg ' * 50);
    });

    test('chapter lists are cached and re-read when a file changes', () async {
      final cache = p.join(root.path, '_cache');
      chapterCacheDir = cache;
      addTearDown(() => chapterCacheDir = null);
      final a = p.join(root.path, 'S', 'a.cbz'), b = p.join(root.path, 'S', 'b.cbz');
      writeCbz(a, ['1.jpg'], comicInfo: '<ComicInfo><Title>A</Title><Number>1</Number></ComicInfo>');
      writeCbz(b, ['x/1.jpg', 'y/1.jpg', 'y/2.jpg']);
      final key = p.join(root.path, 'S');

      final first = await loadChapters([a, b], cacheKey: key);
      expect(first.map((c) => c.displayTitle), ['A', 'x', 'y']);
      // The save runs in the background; wait for it.
      await chapterCacheSaved;
      expect(Directory(cache).listSync().where((f) => f.path.endsWith('.json')), hasLength(1));

      // From the cache: same chapters, keys, numbers and page offsets.
      final cached = await loadChapters([a, b], cacheKey: key);
      expect(cached.map((c) => c.key), first.map((c) => c.key));
      expect(cached.first.number, 1.0);
      expect(cached[2].pages, first[2].pages);
      expect(cached[2].entries.map((e) => e.offset), first[2].entries.map((e) => e.offset));
      expect(utf8.decode(await loadPage(b, cached[2].entries[1])), 'image:y/2.jpg ' * 50);

      // A changed file is read again (different size, so a different stamp).
      writeCbz(a, ['1.jpg', '2.jpg', '3.jpg']);
      final changed = await loadChapters([a, b], cacheKey: key);
      expect(changed.first.pages, ['1.jpg', '2.jpg', '3.jpg']);
      await chapterCacheSaved;

      // A broken cache file is ignored.
      for (final f in Directory(cache).listSync().whereType<File>()) {
        f.writeAsStringSync('{not json');
      }
      expect((await loadChapters([a, b], cacheKey: key)).map((c) => c.pages.length), [3, 1, 2]);
      await chapterCacheSaved; // before tearDown deletes the folder
    });

    test('broken archive reports an error instead of throwing', () {
      final path = p.join(root.path, 'broken.cbz');
      File(path).writeAsStringSync('not a zip');
      final info = readCbzChapters(path).single;
      expect(info.pages, isEmpty);
      expect(info.error, isNotNull);
      expect(info.displayTitle, 'broken');
    });

    test('combined CBZ with chapter folders splits into named chapters', () {
      final path = p.join(root.path, 'combined.cbz');
      writeCbz(path, [
        '0010 - Vol. 2 Ch. 10/001.jpg',
        '0002 - Vol. 1 Ch. 2/002.jpg',
        '0002 - Vol. 1 Ch. 2/001.jpg',
        '0001 - Vol. 1 Ch. 1/001.jpg',
      ], comicInfo: '<ComicInfo><Title>Whole Series</Title></ComicInfo>');
      final chapters = readCbzChapters(path);
      expect(chapters.map((c) => c.displayTitle), ['Vol. 1 Ch. 1', 'Vol. 1 Ch. 2', 'Vol. 2 Ch. 10']);
      expect(chapters[1].pages, ['0002 - Vol. 1 Ch. 2/001.jpg', '0002 - Vol. 1 Ch. 2/002.jpg']);
      expect(chapters.map((c) => c.key).toSet(), hasLength(3)); // separate progress per chapter
      expect(chapters.every((c) => c.path == path), isTrue);
    });

    test('older combined CBZ with NNNN_page names splits by prefix', () {
      final path = p.join(root.path, 'old.cbz');
      writeCbz(path, ['0001_001.png', '0001_002.png', '0002_001.png', '0010_001.png']);
      final chapters = readCbzChapters(path);
      expect(chapters.map((c) => c.displayTitle), ['Chapter 1', 'Chapter 2', 'Chapter 10']);
      expect(chapters.first.pages, ['0001_001.png', '0001_002.png']);
    });

    test('a single wrapping folder is still one chapter', () {
      final path = p.join(root.path, 'wrapped.cbz');
      writeCbz(path, ['Some Chapter/001.jpg', 'Some Chapter/002.jpg']);
      expect(readCbzChapters(path), hasLength(1));
    });
  });
}
