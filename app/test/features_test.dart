import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Brightness, Color, Size;

import 'package:flutter/painting.dart' show Alignment, HSLColor;
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_reader/library/arcs.dart';
import 'package:manga_reader/library/backup.dart';
import 'package:manga_reader/library/cbz.dart';
import 'package:manga_reader/library/ripper.dart';
import 'package:manga_reader/library/store.dart';
import 'package:manga_reader/screens/reader_screen.dart';
import 'package:manga_reader/theme.dart';
import 'package:manga_reader/widgets/bookshelf.dart';
import 'package:manga_reader/widgets/cover.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

CbzInfo chapter(String file, {double? number}) =>
    CbzInfo(path: p.join('lib', 'S', file), entries: const [], number: number);

void main() {
  group('chapter numbers', () {
    test('come from ComicInfo, else the file name', () {
      expect(chapterNumber(chapter('One Piece - c1053.1.cbz')), 1053.1);
      expect(chapterNumber(chapter('Hunter X Hunter - c0001.cbz')), 1);
      expect(chapterNumber(chapter('Some Ch. 12.cbz')), 12);
      expect(chapterNumber(chapter('chapter_7.cbz')), 7);
      expect(chapterNumber(chapter('x - c0005.cbz', number: 9)), 9); // ComicInfo wins
      expect(chapterNumber(chapter('Volume One.cbz')), isNull);
      expect(chapterNumber(chapter('Arc 3.cbz')), isNull); // a bare number isn't a chapter marker
      // A chapter inside a combined file doesn't take the file's number.
      expect(chapterNumber(CbzInfo(path: 'Zatch - c0003.cbz', key: 'Zatch - c0003.cbz#0001', entries: const [])), isNull);
    });

    test('labels', () {
      expect(chapterLabel(chapter('One Piece - c1053.1.cbz'), 0), '1053.1');
      expect(chapterLabel(chapter('One Piece - c0007.cbz'), 0), '7');
      expect(chapterLabel(chapter('Oneshot.cbz'), 4), '5');
    });
  });

  group('arc text import', () {
    test('parses the common shapes and skips the rest', () {
      final (:arcs, :skipped) = parseArcText('''
Romance Dawn 1-7
Water 7: 322-374
Loguetown (ch. 96-100)
Enies Lobby\t375 – 430
Magic 5-9
Elbaph 1126-
Levely c903 to 908
Single 42

Chapters 	1-7 	101-105 	Filler arc
just words
''');
      expect([for (final a in arcs) (a.name, a.start, a.end, a.openEnded)], [
        ('Romance Dawn', 1.0, 7.0, false),
        ('Water 7', 322.0, 374.0, false),
        ('Loguetown', 96.0, 100.0, false),
        ('Enies Lobby', 375.0, 430.0, false),
        ('Magic', 5.0, 9.0, false), // keeps its "c"
        ('Elbaph', 1126.0, null, true),
        ('Levely', 903.0, 908.0, false),
        ('Single', 42.0, null, false),
      ]);
      expect(skipped, ['Chapters \t1-7 \t101-105 \tFiller arc', 'just words']);
    });

    test('resolves numbers against chapter numbers, including extras like 1053.1', () {
      final chapters = [
        for (final n in ['1051', '1052', '1053', '1053.1', '1053.2', '1054', '1055'])
          chapter('One Piece - c${n.padLeft(4, '0')}.cbz'),
      ];
      ArcLine line(double a, double? b, {bool open = false}) => ArcLine('x', a, b, openEnded: open);
      expect(resolveArcLine(line(1052, 1053.2), chapters), (1, 4));
      expect(resolveArcLine(line(1053, 1053), chapters), (2, 2));
      expect(resolveArcLine(line(1054, null, open: true), chapters), (5, 6));
      expect(resolveArcLine(line(1054, null), chapters), (5, 5)); // single chapter
      expect(resolveArcLine(line(2000, 2010), chapters), isNull);
      // Chapters without numbers use their position.
      expect(resolveArcLine(line(2, 3), [chapter('a.cbz'), chapter('b.cbz'), chapter('c.cbz')]), (1, 2));
    });
  });

  group('backup', () {
    final pc = p.join('D:', 'manga');
    final phone = p.join('storage', 'Manga');
    String under(String root, List<String> parts) => p.joinAll([root, ...parts]);

    test('paths are made relative to the library and back', () {
      final path = under(pc, ['One Piece', 'One Piece - c0001.cbz']);
      expect(relativizePath(path, pc), '{library}/One Piece/One Piece - c0001.cbz');
      expect(relativizePath('$path#0003 - Vol 1/x', pc), '{library}/One Piece/One Piece - c0001.cbz#0003 - Vol 1/x');
      expect(absolutizePath('{library}/One Piece/One Piece - c0001.cbz#0003', phone),
          '${under(phone, ['One Piece', 'One Piece - c0001.cbz'])}#0003');
      expect(relativizePath(under('${pc}2', ['x.cbz']), pc), under('${pc}2', ['x.cbz'])); // not inside
      expect(relativizePath('/elsewhere/x.cbz', pc), '/elsewhere/x.cbz');
    });

    test('a backup made on one device restores onto another library folder', () {
      final series = under(pc, ['One Piece']);
      final ch1 = under(pc, ['One Piece', 'One Piece - c0001.cbz']);
      final ch7 = under(pc, ['One Piece', 'One Piece - c0007.cbz']);
      final values = <String, Object>{
        'page:$ch1': 3,
        'pages:$ch1': 20,
        'last:$series': ch1,
        'bookmarks:$series': [ch7],
        'read:$series': [ch1, ch7],
        'cover:$series': [ch7, 'vol 1/003.jpg'],
        'arcs:$series': jsonEncode([
          {'name': 'Romance Dawn', 'start': ch1, 'end': ch7, 'color': 0},
        ]),
        'readingMode': 'rightToLeft',
        'showArcs': true,
      };
      final text = encodeBackup(values, pc);
      expect(text, isNot(contains(pc))); // nothing device-specific left
      final restored = decodeBackup(text, phone);

      final pSeries = under(phone, ['One Piece']);
      final pCh1 = under(phone, ['One Piece', 'One Piece - c0001.cbz']);
      final pCh7 = under(phone, ['One Piece', 'One Piece - c0007.cbz']);
      expect(restored['page:$pCh1'], 3);
      expect(restored['pages:$pCh1'], 20);
      expect(restored['last:$pSeries'], pCh1);
      expect(restored['bookmarks:$pSeries'], [pCh7]);
      expect(restored['read:$pSeries'], [pCh1, pCh7]);
      expect(restored['cover:$pSeries'], [pCh7, 'vol 1/003.jpg']);
      final arc = (jsonDecode(restored['arcs:$pSeries'] as String) as List).single as Map;
      expect((arc['name'], arc['start'], arc['end'], arc['color']), ('Romance Dawn', pCh1, pCh7, 0));
      expect(restored['readingMode'], 'rightToLeft');
      expect(restored['showArcs'], true);
    });

    test('rejects files that are not backups', () {
      expect(() => decodeBackup('not json', pc), throwsA(isA<BackupException>()));
      expect(() => decodeBackup('{"format":"other"}', pc), throwsA(isA<BackupException>()));
      expect(
        () => decodeBackup('{"format":"manga_reader-backup","version":99,"values":{}}', pc),
        throwsA(isA<BackupException>().having((e) => e.message, 'message', contains('newer'))),
      );
    });

    test('store snapshot leaves out the library folder; restore keeps value types', () async {
      SharedPreferences.setMockInitialValues({
        'libraryPath': pc,
        'autoBackupDir': pc,
        'lastAutoBackup': 5,
        'ripperUrl': 'http://x',
        'page:x': 1,
        'showArcs': true,
      });
      final store = await AppStore.load();
      expect(store.snapshot(), {'page:x': 1, 'showArcs': true}); // device settings stay out
      await store.restore({'page:y': 4, 'pages:y': 9, 'chapterGrid': true, 'bookmarks:s': ['a', 'b'], 'mode:s': 'vertical'});
      expect(store.savedPage('y'), 4);
      expect(store.chapterGrid, isTrue);
      expect(store.bookmarks('s'), {'a', 'b'});
      expect(store.readingMode('s'), ReadingMode.vertical);
      expect(store.libraryPath, pc);
    });
  });

  group('store', () {
    test('bulk read marks: one list per series, cleared by unread', () async {
      SharedPreferences.setMockInitialValues({'page:c2': 3, 'pages:c2': 10, 'page:c3': 9, 'pages:c3': 10});
      final store = await AppStore.load();
      await store.markReadMany('s', ['c1', 'c2', 'c3']);
      // c3 was already read to the end: only c1 and c2 go on the list.
      expect(store.readChapters('s'), {'c1', 'c2'});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('read:s'), unorderedEquals(['c1', 'c2']));
      expect(store.isFinished('c1', series: 's'), isTrue);
      expect(store.isFinished('c1'), isFalse); // without the series only saved pages count
      expect(store.isFinished('c3'), isTrue);

      await store.markUnread('c1', series: 's');
      expect(store.isFinished('c1', series: 's'), isFalse);
      await store.markUnreadMany('s', ['c2', 'c3']);
      expect(store.readChapters('s'), isEmpty);
      expect(prefs.containsKey('read:s'), isFalse);
      expect(store.savedPage('c2'), isNull);
      expect(store.savedPage('c3'), isNull);

      await store.markReadMany('s', ['c1']);
      await store.restore({'read:s': ['c9']}); // restore replaces the cached list
      expect(store.readChapters('s'), {'c9'});
    });

    test('mark read / unread, read time, seen count, page options', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await AppStore.load();
      await store.markRead('c1', 20);
      expect(store.isFinished('c1'), isTrue);
      await store.markUnread('c1');
      expect(store.savedPage('c1'), isNull);
      expect(store.isFinished('c1'), isFalse);

      expect(store.readAt('s'), isNull);
      await store.setLastChapter('s', 'c1');
      expect(store.readAt('s'), closeTo(DateTime.now().millisecondsSinceEpoch, 5000));

      await store.setSeenChapters('s', 12);
      expect(store.seenChapters('s'), 12);

      expect(store.keepScreenOn, isTrue);
      expect(store.pageFit('s'), PageFit.screen);
      await store.setPageFit('s', PageFit.width);
      expect(store.pageFit('s'), PageFit.width);
      expect(store.spreads('s'), isFalse);
    });

    test('saving the same page again changes nothing', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await AppStore.load();
      await store.savePage('c1', 3, 10);
      await store.savePage('c1', 3, 10);
      await store.savePage('c1', 4, 10);
      expect((store.savedPage('c1'), store.savedPageCount('c1')), (4, 10));
      expect(store.isFinished('c1'), isFalse);
      await store.savePage('c1', 9, 10);
      expect(store.isFinished('c1'), isTrue);
    });
  });

  test('theme: text is readable on every surface, day and dusk', () {
    double contrast(Color a, Color b) {
      final (x, y) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
      return x > y ? x / y : y / x;
    }

    for (final theme in [dayTheme, duskTheme]) {
      final c = theme.colorScheme;
      for (final (what, fg, bg) in [
        ('text', c.onSurface, c.surface),
        ('text on highest', c.onSurface, c.surfaceContainerHighest),
        ('soft text', c.onSurfaceVariant, c.surface),
        ('soft text on a dialog', c.onSurfaceVariant, c.surfaceContainerHigh),
        ('primary text', c.primary, c.surface),
        ('primary button', c.onPrimary, c.primary),
        ('continue button', c.onPrimaryContainer, c.primaryContainer),
        ('selected chip', c.onSecondaryContainer, c.secondaryContainer),
        ('new badge', c.onTertiaryContainer, c.tertiaryContainer),
        ('bookmark', c.tertiary, c.surface),
        ('error', c.error, c.surface),
      ]) {
        expect(contrast(fg, bg), greaterThanOrEqualTo(4.5), reason: '${theme.brightness.name}: $what');
      }
    }
  });

  test('two-page spreads fit landscape and unfolded foldables, not upright phones or tablets', () {
    expect(fitsSpread(const Size(2400, 1080)), isTrue); // phone on its side
    expect(fitsSpread(const Size(1768, 2208)), isTrue); // Z Fold 2, unfolded
    expect(fitsSpread(const Size(1812, 2176)), isTrue); // Z Fold 5, unfolded
    expect(fitsSpread(const Size(1080, 2400)), isFalse); // phone
    expect(fitsSpread(const Size(1536, 2048)), isFalse); // 3:4 tablet
  });

  test('two-page spreads: cover alone, then pairs; wide pages alone', () {
    expect(spreadLayout(0), isEmpty);
    expect(spreadLayout(1), [
      [0],
    ]);
    expect(spreadLayout(2), [
      [0],
      [1],
    ]);
    expect(spreadLayout(6), [
      [0],
      [1, 2],
      [3, 4],
      [5],
    ]);
    // Page 3 is a double-page scan: it stands alone and the pairing restarts after it.
    expect(spreadLayout(8, wide: {3}), [
      [0],
      [1, 2],
      [3],
      [4, 5],
      [6, 7],
    ]);
    expect(spreadLayout(5, wide: {2}), [
      [0],
      [1],
      [2],
      [3, 4],
    ]);
  });

  group('image sizes', () {
    test('read from JPEG, PNG, GIF and WebP headers', () {
      final png = Uint8List(24)
        ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      ByteData.sublistView(png)
        ..setUint32(16, 1600)
        ..setUint32(20, 1200);
      expect(imageSize(png), (1600, 1200));

      final gif = Uint8List.fromList([...'GIF89a'.codeUnits, 0x20, 0x03, 0x58, 0x02]);
      expect(imageSize(gif), (800, 600));

      // JPEG: SOI, an APP0 segment, then SOF0 with height 1100 and width 1700.
      final jpeg = Uint8List.fromList([
        0xFF, 0xD8, //
        0xFF, 0xE0, 0x00, 0x06, 1, 2, 3, 4, //
        0xFF, 0xC0, 0x00, 0x11, 0x08, 0x04, 0x4C, 0x06, 0xA4, 3, 0, 0, 0, 0, 0, 0, 0, 0,
      ]);
      expect(imageSize(jpeg), (1700, 1100));

      final webp = Uint8List(30)
        ..setAll(0, 'RIFF'.codeUnits)
        ..setAll(8, 'WEBPVP8X'.codeUnits)
        ..setAll(24, [0x1F, 0x03, 0x00, 0x57, 0x04, 0x00]); // 800 x 1112, stored minus one
      expect(imageSize(webp), (800, 1112));

      expect(imageSize(Uint8List.fromList(utf8.encode('not an image'))), isNull);
    });
  });

  group('bookshelf', () {
    test('books fill a shelf in order, then start the next', () {
      expect(packShelves([40, 40, 40], 100, 2), [[0, 1], [2]]);
      expect(packShelves([49, 49], 100, 2), [[0, 1]]); // just fits
      expect(packShelves([200, 40], 100, 2), [[0], [1]]); // too wide anywhere: a shelf of its own
      expect(packShelves([], 100, 2), isEmpty);
    });

    test('longer series are thicker, up to a limit', () {
      expect(spineWidth(400), greaterThan(spineWidth(100)));
      expect(spineWidth(1500), spineWidth(1000));
    });

    test('cover colours: the strongest and an unlike second, none for black and white', () {
      CoverColors of(Map<Color, int> counts) => coverColors(Uint8List.fromList([
        for (final MapEntry(key: c, value: n) in counts.entries)
          for (var i = 0; i < n; i++) ...[(c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round(), 255],
      ]));
      const cream = Color(0xFFFFF8E8), blue = Color(0xFF1040E0), red = Color(0xFFE01010), brick = Color(0xFFC01818);
      expect(of({cream: 80, blue: 20}).main, blue);
      expect(of({cream: 80, blue: 20}).accent, isNull);
      expect(of({red: 50, blue: 15}).main, red);
      expect(of({red: 50, blue: 15}).accent, blue);
      expect(of({red: 50, brick: 20}).accent, isNull); // just another red
      expect(of({const Color(0xFF808080): 50, const Color(0xFFFFFFFF): 50}).main, isNull);
      expect(of({}).main, isNull);
    });

    test('titles stay readable on every cloth', () {
      for (final brightness in Brightness.values) {
        for (final main in [
          null,
          for (var h = 0.0; h < 360; h += 15)
            for (final s in [0.2, 1.0])
              for (final l in [0.1, 0.5, 0.9]) HSLColor.fromAHSL(1, h, s, l).toColor(),
        ]) {
          for (var seed = 0; seed < 20; seed++) {
            final cloth = clothColor(main, seed, brightness);
            final contrast = (clothInk.computeLuminance() + 0.05) / (cloth.computeLuminance() + 0.05);
            expect(contrast, greaterThan(4.5), reason: '$main $seed $brightness');
            for (final accent in [null, main]) {
              final (paper, ink) = clothLabel(cloth, clothAccent(accent, brightness), brightness);
              final onLabel = (paper.computeLuminance() + 0.05) / (ink.computeLuminance() + 0.05);
              expect(onLabel, greaterThan(4.5), reason: 'label: $main $seed $brightness');
            }
          }
        }
      }
    });

    test('a page that opens blank is shown from where the drawing starts', () {
      Uint8List page(int blank) => Uint8List.fromList([
        for (var y = 0; y < 20; y++)
          for (var x = 0; x < 4; x++) ...List.filled(4, y >= blank && x == 2 ? 0 : 250 + x),
      ]);
      expect(coverFocus(page(8), 4, 20), 8);
      expect(coverFocus(page(0), 4, 20), 0);
      expect(coverFocus(page(2), 4, 20), 0); // just a margin
      expect(coverFocus(page(20), 4, 20), 0); // nothing on it at all

      const colors = CoverColors(focus: 3, pageHeight: 6);
      expect(colors.alignment(1).y, closeTo(0.2, 0.001)); // 3 of the 5 widths it can move
      expect(const CoverColors(focus: 5, pageHeight: 6).alignment(0.5).y, 1); // no further than its end
      expect(const CoverColors().alignment(1), Alignment.topCenter);
    });

    test('a dark cover gets a darker cloth than a bright one of the same hue', () {
      final dark = clothColor(const Color(0xFF401010), 0, Brightness.light);
      final bright = clothColor(const Color(0xFFE05050), 0, Brightness.light);
      expect(dark.computeLuminance(), lessThan(bright.computeLuminance() * 0.7));
    });
  });

  test('find a chapter by its number', () {
    final chapters = [chapter('S - c0001.cbz'), chapter('S - c0002.cbz'), chapter('S - c0002.5.cbz'), chapter('Extra.cbz')];
    expect(findChapter(chapters, '2'), 1);
    expect(findChapter(chapters, ' 2.5 '), 2);
    expect(findChapter(chapters, 'ch 1'), 0);
    expect(findChapter(chapters, '#2'), 1);
    // The prefix's dot is optional, and never eats a digit.
    expect(findChapter(chapters, 'ch2.5'), 2);
    expect(findChapter(chapters, 'Ch. 2'), 1);
    expect(findChapter(chapters, 'chapter  2'), 1);
    expect(findChapter(chapters, '4'), 3); // no number: its position
    expect(findChapter(chapters, '9'), isNull);
    expect(findChapter(chapters, 'abc'), isNull);
  });

  test('new chapters from cbz-ripper: numbered, not on disk, one per number, in order', () {
    final remote = [
      {'number': 3, 'title': 'Ch. 3 (group A)'},
      {'number': 1, 'title': 'Ch. 1'},
      {'number': 3, 'title': 'Ch. 3 (group B)'},
      {'number': 2.5, 'title': 'Ch. 2.5'},
      {'number': 4, 'title': 'Ch. 4 dup', 'dup': true},
      {'number': null, 'title': 'Oneshot'},
    ];
    final picked = newRemoteChapters(remote, {1});
    expect([for (final c in picked) c['title']], ['Ch. 2.5', 'Ch. 3 (group A)']);
  });
}
