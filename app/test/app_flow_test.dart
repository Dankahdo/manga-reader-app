import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:manga_reader/library/store.dart';
import 'package:manga_reader/main.dart';
import 'package:manga_reader/widgets/bookshelf.dart';
import 'package:manga_reader/widgets/cover.dart';
import 'package:manga_reader/widgets/pulled_book.dart';
import 'package:manga_reader/widgets/seaside.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

// A real 1x1 PNG so image decoding succeeds.
final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// A valid PNG of [width] x [height] grey pixels.
Uint8List pngOfSize(int width, int height) {
  Uint8List chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    final out = ByteData(12 + data.length)
      ..setUint32(0, data.length)
      ..setUint32(8 + data.length, getCrc32(body));
    final bytes = out.buffer.asUint8List()..setAll(4, body);
    return bytes;
  }

  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 0); // greyscale
  final rows = [
    for (var y = 0; y < height; y++) ...[0, for (var x = 0; x < width; x++) 128],
  ];
  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    ...chunk('IHDR', ihdr.buffer.asUint8List()),
    ...chunk('IDAT', ZLibCodec().encode(rows)),
    ...chunk('IEND', const []),
  ]);
}

void writeChapter(String path, int pages, String title) {
  final archive = Archive();
  for (var i = 1; i <= pages; i++) {
    archive.addFile(ArchiveFile('${'$i'.padLeft(3, '0')}.png', png.length, png));
  }
  final xml = Uint8List.fromList(utf8.encode('<ComicInfo><Title>$title</Title></ComicInfo>'));
  archive.addFile(ArchiveFile('ComicInfo.xml', xml.length, xml));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

/// Lets real async work (isolates, file reads) finish, then renders the
/// result. A page read awaits several file operations in a row, and in a
/// widget test each one only moves on when the test pumps, hence the rounds.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 60)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('manga_ui_');
    writeChapter(p.join(root.path, 'Moon Story', 'Moon Story - c0001.cbz'), 3, 'Ch. 1 - Arrival');
    writeChapter(p.join(root.path, 'Moon Story', 'Moon Story - c0002.cbz'), 2, 'Ch. 2 - Orbit');
    writeChapter(p.join(root.path, 'Sun Tale', 'Sun Tale - c0001.cbz'), 1, 'Ch. 1');
  });
  tearDown(() => root.deleteSync(recursive: true));

  testWidgets('find a title, open a chapter, page through into the next chapter', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'libraryPath': root.path});
    final store = await AppStore.load();

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);

    // Library lists both titles; search narrows it down.
    expect(find.text('Moon Story'), findsOneWidget);
    expect(find.text('Sun Tale'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'moon');
    await tester.pump();
    expect(find.text('Sun Tale'), findsNothing);

    // Series screen shows chapter titles from ComicInfo.xml.
    await tester.tap(find.text('Moon Story'));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(find.text('Ch. 1 - Arrival'), findsOneWidget);
    expect(find.text('Ch. 2 - Orbit'), findsOneWidget);
    expect(find.text('Start reading'), findsOneWidget);

    // Reader: open chapter 1, show the controls (tap middle), check the page counter.
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    final center = tester.getCenter(find.byType(PageView));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
    expect(find.text('1 / 3'), findsOneWidget);

    // Manga order: left arrow = next page. Two more pages, then into chapter 2.
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await settle(tester);
    }
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('Ch. 2 - Orbit'), findsWidgets); // title bar (and the snackbar)

    // Back to the series screen: chapter 1 is read, chapter 2 is where we left off.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('3 pages · read'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
  });

  testWidgets('series screen: sort order, bookmarks, grid view', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'libraryPath': root.path});
    final store = await AppStore.load();
    final seriesPath = p.join(root.path, 'Moon Story');
    final ch1 = p.join(seriesPath, 'Moon Story - c0001.cbz');

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);

    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('Ch. 1 - Arrival'), lessThan(top('Ch. 2 - Orbit')));

    // Newest first, remembered.
    await tester.tap(find.byTooltip('Oldest first (tap for newest first)'));
    await tester.pump();
    expect(top('Ch. 2 - Orbit'), lessThan(top('Ch. 1 - Arrival')));
    expect(store.chaptersNewestFirst, isTrue);

    // Bookmark chapter 1 from its row; the bookmarks menu appears and opens it.
    expect(find.byTooltip('Bookmarks'), findsNothing);
    await tester.tap(
      find.descendant(of: find.widgetWithText(ListTile, 'Ch. 1 - Arrival'), matching: find.byTooltip('Bookmark')),
    );
    await tester.pump();
    expect(store.isBookmarked(seriesPath, ch1), isTrue);
    await tester.tap(find.byTooltip('Bookmarks'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500)); // let the menu finish opening
    await tester.pump();
    await tester.tap(find.text('Ch. 1 - Arrival').last);
    await settle(tester);
    expect(find.byType(PageView), findsOneWidget);
    expect(store.lastChapter(seriesPath), ch1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500)); // let the reader finish closing
    await tester.pump();

    // Grid: numbered cells, still newest first; long-press opens the chapter's actions.
    await tester.tap(find.byTooltip('Show as grid'));
    await tester.pump();
    expect(store.chapterGrid, isTrue);
    expect(find.byType(ListTile), findsNothing);
    expect(tester.getTopLeft(find.text('2')).dx, lessThan(tester.getTopLeft(find.text('1')).dx));
    Future<void> chapterAction(String cell, String action) async {
      await tester.longPress(find.text(cell));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500)); // let the sheet slide up
      await tester.tap(find.text(action));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await chapterAction('1', 'Remove bookmark');
    expect(store.isBookmarked(seriesPath, ch1), isFalse);
    expect(find.byTooltip('Bookmarks'), findsNothing);

    // Mark read up to chapter 2, then unread from chapter 1 on.
    final ch2 = p.join(seriesPath, 'Moon Story - c0002.cbz');
    await chapterAction('2', 'Mark read up to here (2 chapters)');
    expect(store.isFinished(ch1, series: seriesPath) && store.isFinished(ch2, series: seriesPath), isTrue);
    expect(store.readChapters(seriesPath), isNotEmpty); // one bulk write, not one per chapter
    await chapterAction('1', 'Mark unread from here on (2 chapters)');
    expect(store.isFinished(ch1, series: seriesPath) || store.isFinished(ch2, series: seriesPath), isFalse);
    expect(store.savedPage(ch1), isNull);
    expect(store.savedPage(ch2), isNull);

    // Tapping a cell opens that chapter.
    await tester.tap(find.text('2'));
    await settle(tester);
    expect(store.lastChapter(seriesPath), p.join(seriesPath, 'Moon Story - c0002.cbz'));
  });

  testWidgets('arcs: make one, see it highlighted, overlaps refused, toggle off', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'libraryPath': root.path});
    final store = await AppStore.load();
    final seriesPath = p.join(root.path, 'Moon Story');

    Future<void> pumpMenu() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);

    // Arcs menu -> editor -> new arc covering both chapters.
    await tester.tap(find.byTooltip('Arcs'));
    await pumpMenu();
    await tester.tap(find.text('Edit arcs…'));
    await pumpMenu();
    expect(find.textContaining('No arcs yet'), findsOneWidget);
    await tester.tap(find.text('New arc'));
    await pumpMenu();
    await tester.enterText(find.widgetWithText(TextField, 'Arc 1'), 'Lunar Saga');
    await tester.tap(find.text('1 · Ch. 1 - Arrival').last); // the "Last chapter" picker
    await pumpMenu();
    await tester.tap(find.text('2 · Ch. 2 - Orbit').last);
    await pumpMenu();
    await tester.tap(find.text('Save'));
    await pumpMenu();
    expect(find.text('Lunar Saga'), findsOneWidget);
    expect(find.text('Ch. 1 - Arrival → Ch. 2 - Orbit · 2 chapters'), findsOneWidget);
    expect(store.arcs(seriesPath).single.name, 'Lunar Saga');

    // A second arc can't overlap the first.
    await tester.tap(find.text('New arc'));
    await pumpMenu();
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.textContaining('Overlaps “Lunar Saga”'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await pumpMenu();

    // Back on the series screen the arc is switched on and shown as a section.
    await tester.pageBack();
    await pumpMenu();
    expect(store.showArcs, isTrue);
    expect(find.text('Lunar Saga'), findsOneWidget);
    expect(find.text('2 chapters'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Lunar Saga')).dy, lessThan(tester.getTopLeft(find.text('Ch. 1 - Arrival')).dy));

    // Also in the grid.
    await tester.tap(find.byTooltip('Show as grid'));
    await tester.pump();
    expect(find.text('Lunar Saga'), findsOneWidget);

    // Toggle off.
    await tester.tap(find.byTooltip('Arcs'));
    await pumpMenu();
    // The checked menu item takes the tap itself rather than its label.
    await tester.tap(find.text('Highlight arcs'), warnIfMissed: false);
    await pumpMenu();
    expect(store.showArcs, isFalse);
    expect(find.text('Lunar Saga'), findsNothing);
  });

  testWidgets('vertical mode: switch from the menu, scroll through, roll into the next chapter', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'libraryPath': root.path});
    final store = await AppStore.load();
    final seriesPath = p.join(root.path, 'Moon Story');

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);

    // Switch to vertical from the reader's controls; the choice is saved for this series.
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
    await tester.tap(find.text('Right to left'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500)); // let the menu finish opening
    await tester.tap(find.text('Vertical scroll').last);
    await settle(tester);
    expect(store.readingMode(seriesPath), ReadingMode.vertical);
    expect(find.byType(PageView), findsNothing);
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);

    // Each key press scrolls most of a screen; the page counter follows the scroll.
    // (Test pages are small squares, so one screen can move more than one page.)
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(tester);
    expect(find.text('1 / 3'), findsNothing);
    expect(find.textContaining(RegExp(r'^[23] / 3$')), findsOneWidget);

    // Keep going: past the end-of-chapter card into chapter 2.
    for (var i = 0; i < 4 && find.text('Ch. 2 - Orbit').evaluate().isEmpty; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await settle(tester);
    }
    expect(find.text('Ch. 2 - Orbit'), findsWidgets);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(store.isFinished(p.join(seriesPath, 'Moon Story - c0001.cbz')), isTrue);

    // The slider jumps straight to a page in vertical mode too
    // (once the chapter-name message has left the bottom of the screen).
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));
    await tester.drag(find.byType(Slider), const Offset(400, 0));
    await settle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('vertical mode: pulling past the end of a chapter with a finger opens the next one', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'libraryPath': root.path, 'readingMode': 'vertical'});
    final store = await AppStore.load();

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);

    // Go to the very bottom of chapter 1.
    final controller = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await settle(tester);
    expect(find.text('or keep pulling up'), findsOneWidget);
    final screen = tester.getCenter(find.byType(CustomScrollView));

    // Mouse wheel at the bottom: no circle, no chapter change (touch only).
    final mouse = TestPointer(7, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(screen));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 600)));
    await settle(tester);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('This is the last chapter'), findsNothing);

    // A short pull shows the circle partly filled...
    final gesture = await tester.startGesture(screen);
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    // (The end card's button shows the same text, so look for two.)
    expect(find.text('Next: Ch. 2 - Orbit'), findsNWidgets(2));
    final value = tester.widget<CircularProgressIndicator>(find.byType(CircularProgressIndicator)).value!;
    expect(value, inExclusiveRange(0, 1));
    // ...and letting go early cancels it.
    await gesture.up();
    await settle(tester);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Next: Ch. 2 - Orbit'), findsOneWidget); // only the end card

    // A long pull fills the circle and opens chapter 2 without letting go.
    final pull = await tester.startGesture(screen);
    for (var i = 0; i < 12; i++) {
      await pull.moveBy(const Offset(0, -20));
      await tester.pump();
    }
    await pull.up();
    await settle(tester);
    expect(find.text('Ch. 2 - Orbit'), findsWidgets); // the chapter-change message
    expect(
      store.lastChapter(p.join(root.path, 'Moon Story')),
      p.join(root.path, 'Moon Story', 'Moon Story - c0002.cbz'),
    );
  });

  Future<AppStore> phone(WidgetTester tester, {Size size = const Size(1080, 1920)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'libraryPath': root.path});
    return AppStore.load();
  }

  Future<void> pumpAnimations(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  testWidgets('library: continue reading, progress, new chapters badge', (tester) async {
    final store = await phone(tester);
    final moon = p.join(root.path, 'Moon Story');
    final ch2 = p.join(moon, 'Moon Story - c0002.cbz');

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    expect(find.text('Continue reading'), findsNothing); // nothing read yet
    expect(find.text('2 chapters'), findsOneWidget);

    // After reading chapter 2 it shows where you are, in the row and on the card.
    await store.setLastChapter(moon, ch2);
    await tester.tap(find.byTooltip('Refresh'));
    await settle(tester);
    expect(find.text('Continue reading'), findsOneWidget);
    expect(find.text('Ch. 2 · latest'), findsNWidgets(2));

    // A chapter downloaded since: badge, and one chapter left.
    writeChapter(p.join(moon, 'Moon Story - c0003.cbz'), 1, 'Ch. 3 - Landing');
    await tester.tap(find.byTooltip('Refresh'));
    await settle(tester);
    expect(find.text('1 new'), findsOneWidget);
    expect(find.text('Ch. 2 · 1 left'), findsNWidgets(2));

    // Resume goes straight into the reader at chapter 2.
    await tester.tap(find.text('Resume'));
    await settle(tester);
    expect(find.byType(PageView), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
    expect(find.text('1 / 2'), findsOneWidget);

    // Back out to the library: the series was opened, so nothing is new now.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpAnimations(tester);
    await tester.pageBack();
    await pumpAnimations(tester);
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('1 new'), findsNothing);
  });

  testWidgets('series screen opens scrolled to the current chapter', (tester) async {
    final store = await phone(tester);
    final saga = p.join(root.path, 'Long Saga');
    for (var i = 1; i <= 60; i++) {
      writeChapter(p.join(saga, 'Long Saga - c${'$i'.padLeft(4, '0')}.cbz'), 1, 'Saga $i');
    }
    await store.setLastChapter(saga, p.join(saga, 'Long Saga - c0050.cbz'));

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Long Saga').last);
    await settle(tester);
    expect(find.text('Saga 50'), findsOneWidget);
    expect(find.text('Saga 1'), findsNothing); // far above, not built
    final top = tester.getTopLeft(find.text('Saga 50')).dy;
    expect(top, inInclusiveRange(100, 600)); // on screen, a way down from the top
  });

  testWidgets('back to top button: shown once scrolled down, scrolls to the top', (tester) async {
    final store = await phone(tester);
    final saga = p.join(root.path, 'Long Saga');
    for (var i = 1; i <= 60; i++) {
      writeChapter(p.join(saga, 'Long Saga - c${'$i'.padLeft(4, '0')}.cbz'), 1, 'Saga $i');
    }
    await store.setLastChapter(saga, p.join(saga, 'Long Saga - c0050.cbz'));
    final backToTop = find.byTooltip('Back to top');
    bool shown() =>
        tester
            .widget<IgnorePointer>(find.ancestor(of: backToTop, matching: find.byType(IgnorePointer)).first)
            .ignoring ==
        false;

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    expect(shown(), isFalse); // library is at the top

    await tester.tap(find.text('Long Saga').last);
    await settle(tester);
    expect(shown(), isTrue); // opened far down, at chapter 50

    await tester.tap(backToTop);
    await tester.pumpAndSettle();
    expect(find.text('Saga 1'), findsOneWidget);
    expect(shown(), isFalse);
  });

  testWidgets('reader: the next page and chapter are drawn on the first frame, no flash', (tester) async {
    final store = await phone(tester);
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);

    // Pages 2 and 3, then chapter 2's first page.
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(); // a single frame
      final page = find.descendant(of: find.byType(PageView), matching: find.byType(RawImage));
      expect(tester.widget<RawImage>(page).image, isNotNull, reason: 'turn ${i + 1}');
      await settle(tester);
    }
    expect(store.lastChapter(p.join(root.path, 'Moon Story')), endsWith('c0002.cbz'));
  });

  for (final mode in ['rightToLeft', 'leftToRight']) {
    testWidgets('reader: swiping past the ends changes chapter ($mode)', (tester) async {
      final moon = p.join(root.path, 'Moon Story');
      writeChapter(p.join(moon, 'Moon Story - c0003.cbz'), 1, 'Ch. 3 - Landing'); // one page: nothing to scroll
      final store = await phone(tester);
      await store.setReadingMode(moon, ReadingMode.values.byName(mode));
      await tester.pumpWidget(MangaReaderApp(store: store));
      await settle(tester);
      await tester.tap(find.text('Moon Story'));
      await settle(tester);
      await tester.tap(find.text('Ch. 2 - Orbit'));
      await settle(tester);
      await tester.tapAt(tester.getCenter(find.byType(PageView)));
      await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
      expect(find.text('1 / 2'), findsOneWidget);

      final forward = mode == 'rightToLeft' ? 1.0 : -1.0;
      Future<void> swipe(double distance) async {
        await tester.fling(find.byType(PageView), Offset(distance * forward, 0), 1000);
        await settle(tester);
      }

      await swipe(200);
      expect(find.text('2 / 2'), findsOneWidget); // an ordinary page turn

      // Swiping past the end and back again before letting go stays here.
      final gesture = await tester.startGesture(tester.getCenter(find.byType(PageView)));
      for (final dx in [30.0, 60.0, 60.0, -60.0, -60.0]) {
        await gesture.moveBy(Offset(dx * forward, 0));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
      await settle(tester);
      expect(find.text('2 / 2'), findsOneWidget);

      await swipe(200);
      expect(find.text('1 / 1'), findsOneWidget); // on into chapter 3
      await swipe(200);
      expect(find.text('This is the last chapter'), findsOneWidget);
      await swipe(-200);
      expect(find.text('2 / 2'), findsOneWidget); // back to the end of chapter 2
    });
  }

  testWidgets('reader: two-page spreads in landscape, fit width scrolls before turning', (tester) async {
    final store = await phone(tester, size: const Size(1920, 1080)); // landscape
    final moon = p.join(root.path, 'Moon Story');
    await store.setSpreads(moon, true);

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
    expect(find.text('1 / 3'), findsOneWidget); // the cover alone
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(find.text('2–3 / 3'), findsOneWidget); // then a pair
    expect(store.isFinished(p.join(moon, 'Moon Story - c0001.cbz')), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(find.text('1 / 2'), findsOneWidget); // on into chapter 2

    // Fit width (spreads off): a page taller than the screen scrolls first.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpAnimations(tester);
    await store.setSpreads(moon, false);
    await store.setPageFit(moon, PageFit.width);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); // scrolls down the square page
    await settle(tester);
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft); // at the bottom: next page
    await settle(tester);
    expect(find.text('2 / 3'), findsOneWidget);
  });

  testWidgets('reader: unfolding a foldable shows spreads, folding it goes back to one page', (tester) async {
    const folded = Size(1080, 2520), unfolded = Size(1968, 2184); // Galaxy Z Fold 7
    final store = await phone(tester, size: folded);
    await store.setSpreads(p.join(root.path, 'Moon Story'), true);
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(find.text('2 / 3'), findsOneWidget);

    tester.view.physicalSize = unfolded;
    await settle(tester);
    await tester.pump();
    expect(find.descendant(of: find.byType(PageView), matching: find.byType(RawImage)), findsNWidgets(2));

    tester.view.physicalSize = folded;
    await settle(tester);
    expect(find.descendant(of: find.byType(PageView), matching: find.byType(RawImage)), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget); // still on the same page
  });

  testWidgets('appearance: follows the device until picked, and is remembered', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final store = await phone(tester);
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    Brightness shown() => Theme.of(tester.element(find.text('Library'))).brightness;
    expect(shown(), Brightness.dark);

    await tester.tap(find.byTooltip('More'));
    await pumpAnimations(tester);
    await tester.tap(find.text('Appearance…'));
    await pumpAnimations(tester);
    await tester.tap(find.text('Day'));
    await pumpAnimations(tester);
    expect(shown(), Brightness.light);
    expect((await AppStore.load()).appearance.value, Appearance.day);

    // A restored backup shows its appearance right away.
    await store.restore({'appearance': 'dusk'});
    await pumpAnimations(tester);
    expect(shown(), Brightness.dark);
  });

  testWidgets('seaside picture: behind the library and the chapters, uncovered at the end of the library', (tester) async {
    for (var i = 0; i < 12; i++) {
      writeChapter(p.join(root.path, 'Title $i', 'Title $i - c0001.cbz'), 1, 'Ch. 1');
    }
    final store = await phone(tester);
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    // Decoded at the width it is shown (432 points x 2.5), not its full 1400.
    final picture = find.descendant(
      of: find.byType(Seaside),
      matching: find.byWidgetPredicate(
        (w) => w is Image && w.image is ResizeImage && (w.image as ResizeImage).imageProvider == const AssetImage(Seaside.asset),
      ),
    );
    expect(picture, findsOneWidget);
    expect((tester.widget<Image>(picture).image as ResizeImage).width, 1080);

    final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await settle(tester);
    final lastCard = tester.getBottomLeft(find.byType(Card).last).dy;
    final area = tester.getRect(picture);
    expect(lastCard, lessThan(area.top + area.height * 0.4)); // her head is a third of the way down

    await tester.tap(find.text('Title 9')); // the last row
    await settle(tester);
    expect(picture, findsOneWidget);
  });

  testWidgets('arcs: import from pasted text', (tester) async {
    final store = await phone(tester);
    final moon = p.join(root.path, 'Moon Story');

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.byTooltip('Arcs'));
    await pumpAnimations(tester);
    await tester.tap(find.text('Edit arcs…'));
    await pumpAnimations(tester);
    await tester.tap(find.byTooltip('Import from text'));
    await pumpAnimations(tester);
    await tester.enterText(find.byType(TextField), 'Arrival 1\nOrbit 2-\nnot an arc');
    await tester.pump();
    expect(find.text('chapter 1'), findsOneWidget);
    expect(find.text('chapter 2'), findsOneWidget);
    expect(find.text('not an arc line: skipped'), findsOneWidget);
    await tester.tap(find.text('Import 2'));
    await pumpAnimations(tester);
    expect(store.arcs(moon).map((a) => a.name), ['Arrival', 'Orbit']);
    expect(find.text('2 arcs saved'), findsOneWidget);
  });

  testWidgets('series screen: go to a chapter by number', (tester) async {
    final store = await phone(tester);
    final saga = p.join(root.path, 'Long Saga');
    for (var i = 1; i <= 60; i++) {
      writeChapter(p.join(saga, 'Long Saga - c${'$i'.padLeft(4, '0')}.cbz'), 1, 'Saga $i');
    }
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Long Saga').last);
    await settle(tester);
    expect(find.text('Saga 45'), findsNothing);

    await tester.tap(find.byTooltip('Go to chapter'));
    await pumpAnimations(tester);
    await tester.enterText(find.byType(TextField), '99');
    await tester.tap(find.text('Go'));
    await tester.pump();
    expect(find.text('No chapter 99'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '45');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpAnimations(tester);
    expect(find.text('Saga 45'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Saga 45')).dy, inInclusiveRange(80, 700));
  });

  testWidgets('library: filter by reading state and sort', (tester) async {
    final store = await phone(tester);
    final moon = p.join(root.path, 'Moon Story');
    final sun = p.join(root.path, 'Sun Tale');
    writeChapter(p.join(root.path, 'Ash Road', 'Ash Road - c0001.cbz'), 1, 'Ch. 1');
    // Moon Story: partway through. Sun Tale: its only chapter marked read.
    await store.setLastChapter(moon, p.join(moon, 'Moon Story - c0001.cbz'));
    await store.markReadMany(sun, [p.join(sun, 'Sun Tale - c0001.cbz')]);

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    List<String> titles() => [
      for (final t in ['Ash Road', 'Moon Story', 'Sun Tale'])
        if (find.descendant(of: find.byType(SliverGrid), matching: find.text(t)).evaluate().isNotEmpty) t,
    ];
    expect(titles(), ['Ash Road', 'Moon Story', 'Sun Tale']);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Reading'));
    await tester.pump();
    expect(titles(), ['Moon Story']);
    expect(find.text('Continue reading'), findsNothing); // only on the full list
    await tester.tap(find.widgetWithText(ChoiceChip, 'Unread'));
    await tester.pump();
    expect(titles(), ['Ash Road']);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Finished'));
    await tester.pump();
    expect(titles(), ['Sun Tale']);
    expect(store.libraryFilter, LibraryFilter.finished);

    // Most new chapters first.
    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await tester.pump();
    writeChapter(p.join(sun, 'Sun Tale - c0002.cbz'), 1, 'Ch. 2');
    await tester.tap(find.byTooltip('Refresh'));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.sort));
    await pumpAnimations(tester);
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<LibrarySort>, 'Most new chapters'));
    await pumpAnimations(tester);
    expect(store.librarySort, LibrarySort.newChapters);
    final grid = find.byType(SliverGrid);
    double x(String t) => tester.getTopLeft(find.descendant(of: grid, matching: find.text(t))).dx;
    double y(String t) => tester.getTopLeft(find.descendant(of: grid, matching: find.text(t))).dy;
    // Sun Tale (1 new) comes first, ahead of Ash Road in the same row.
    expect(y('Sun Tale'), y('Ash Road'));
    expect(x('Sun Tale'), lessThan(x('Ash Road')));
  });

  Finder spine(String title) =>
      find.descendant(of: find.byType(Bookshelf), matching: find.widgetWithText(BookSpine, title));
  // The spine is drawn under its tap area, so taps go by position.
  Future<void> tapSpine(WidgetTester tester, String title) => tester.tapAt(tester.getCenter(spine(title)));
  bool onShelf(WidgetTester tester, String title) =>
      tester.widget<Visibility>(find.ancestor(of: spine(title), matching: find.byType(Visibility)).first).visible;

  testWidgets('bookshelf: pull a book out, put it back, open it and come back', (tester) async {
    final store = await phone(tester);
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.byTooltip('Show bookshelf'));
    await settle(tester);
    expect(store.libraryShelf, isTrue);
    expect(find.byType(SliverGrid), findsNothing);

    final place = tester.getRect(spine('Moon Story'));

    // Pulled out: its place is empty, the others stay. It starts exactly there.
    await tapSpine(tester, 'Moon Story');
    await tester.pump();
    await tester.pump();
    final pulled = find.descendant(of: find.byType(Book), matching: find.byType(BookSpine));
    expect(tester.getRect(pulled), rectMoreOrLessEquals(place, epsilon: 0.5));
    await settle(tester);
    expect(onShelf(tester, 'Moon Story'), isFalse);
    expect(tester.getRect(spine('Sun Tale')).bottom, place.bottom);
    expect(find.text('2 chapters'), findsOneWidget);
    expect(find.text('Continue'), findsNothing); // nothing read yet

    // Tapping beside it puts it back.
    await tester.tapAt(const Offset(10, 700));
    await settle(tester);
    expect(find.byType(Book), findsNothing);
    expect(onShelf(tester, 'Moon Story'), isTrue);

    // Tapping the cover opens the series; back from there it goes home by itself.
    await tapSpine(tester, 'Moon Story');
    await settle(tester);
    await tester.tapAt(tester.getCenter(find.byType(Book)));
    await settle(tester);
    expect(find.text('Ch. 1 - Arrival'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    expect(find.byType(Book), findsNothing);
    expect(onShelf(tester, 'Moon Story'), isTrue);

    // The choice is remembered, and covers are one tap away.
    expect((await AppStore.load()).libraryShelf, isTrue);
    await tester.tap(find.byTooltip('Show covers'));
    await settle(tester);
    expect(find.byType(SliverGrid), findsOneWidget);
  });

  testWidgets('bookshelf: continue reading from a pulled-out book, shelf in a new order after', (tester) async {
    final store = await phone(tester);
    await store.setLibraryShelf(true);
    await store.setLibrarySort(LibrarySort.recent);
    final moon = p.join(root.path, 'Moon Story'), sun = p.join(root.path, 'Sun Tale');
    await store.setLastChapter(moon, p.join(moon, 'Moon Story - c0002.cbz'));
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 5)));
    await store.setLastChapter(sun, p.join(sun, 'Sun Tale - c0001.cbz'));
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);

    expect(tester.getRect(spine('Moon Story')).left, greaterThan(tester.getRect(spine('Sun Tale')).left));
    await tapSpine(tester, 'Moon Story');
    await settle(tester);
    await tester.tap(find.text('Continue'));
    await settle(tester);
    expect(find.byType(PageView), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    await tester.pageBack();
    await settle(tester);
    expect(find.byType(Book), findsNothing);
    expect(onShelf(tester, 'Moon Story'), isTrue);
    expect(tester.getRect(spine('Moon Story')).left, lessThan(tester.getRect(spine('Sun Tale')).left));
  });

  testWidgets('cover: picked from the pulled-out book, the series menu and the reader', (tester) async {
    final store = await phone(tester);
    await store.setLibraryShelf(true);
    final moon = p.join(root.path, 'Moon Story');
    String file(int n) => p.join(moon, 'Moon Story - c000$n.cbz');
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);

    // From the pulled-out book: second chapter, second page. The book shows
    // it at once, on its front and its spine.
    await tapSpine(tester, 'Moon Story');
    await settle(tester);
    await tester.tap(find.text('Change cover'));
    await settle(tester);
    expect(find.text('Choose a cover'), findsOneWidget);
    expect(find.text('Use default'), findsNothing);
    expect(find.byKey(const ValueKey('cover page 3')), findsOneWidget);
    await tester.tap(find.byTooltip('Next chapter'));
    await settle(tester);
    expect(find.byKey(const ValueKey('cover page 3')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('cover page 2')));
    await settle(tester);
    expect(store.cover(moon), (path: file(2), page: '002.png'));
    final onBook = tester.widgetList<Cover>(find.descendant(of: find.byType(Book), matching: find.byType(Cover)));
    expect([for (final c in onBook) c.cover], List.filled(2, (path: file(2), page: '002.png')));

    // From the series menu: opens where the cover is from; back to the default.
    await tester.tap(find.text('Chapters'));
    await settle(tester);
    await tester.tap(find.byTooltip('More'));
    await pumpAnimations(tester);
    await tester.tap(find.text('Choose cover…'));
    await settle(tester);
    expect(find.text('Ch. 2 - Orbit'), findsOneWidget);
    await tester.tap(find.text('Use default'));
    await settle(tester);
    expect(store.cover(moon), isNull);
    expect(find.text('Cover changed'), findsOneWidget);

    // From the reader: the page being read.
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 300)); // past the double-tap window
    await tester.tap(find.byTooltip('Reading mode'));
    await pumpAnimations(tester);
    await tester.tap(find.text('Use this page as cover'));
    await pumpAnimations(tester);
    expect(store.cover(moon), (path: file(1), page: '002.png'));
    expect(find.text('Page 2 is now the cover'), findsOneWidget);
  });

  testWidgets('reader: double-tap the middle to zoom, single taps still turn pages', (tester) async {
    final store = await phone(tester);
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    double scale() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value
        .getMaxScaleOnAxis();

    final center = tester.getCenter(find.byType(PageView));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await pumpAnimations(tester);
    expect(scale(), greaterThan(2));
    expect(find.text('1 / 3'), findsNothing); // a double tap doesn't show the controls

    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await pumpAnimations(tester);
    expect(scale(), closeTo(1, 0.01));

    // A side tap turns the page right away (manga: the left edge goes forward).
    await tester.tapAt(Offset(20, center.dy));
    await settle(tester);
    expect(store.savedPage(p.join(root.path, 'Moon Story', 'Moon Story - c0001.cbz')), 1);
  });

  testWidgets('reader: a wide page (double-page scan) stands alone in spreads', (tester) async {
    final store = await phone(tester, size: const Size(1920, 1080));
    final wideSeries = p.join(root.path, 'Wide');
    final archive = Archive();
    final square = png, wide = pngOfSize(2, 1);
    for (final (i, image) in [square, square, wide, square, square].indexed) {
      archive.addFile(ArchiveFile.noCompress('00${i + 1}.png', image.length, image));
    }
    File(p.join(wideSeries, 'Wide - c0001.cbz'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(ZipEncoder().encode(archive));
    await store.setSpreads(wideSeries, true);

    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Wide').last);
    await settle(tester);
    await tester.tap(find.byType(ListTile).first);
    await settle(tester);
    await tester.tapAt(tester.getCenter(find.byType(PageView)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('1 / 5'), findsOneWidget);
    final labels = <String>[];
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle(tester);
      labels.add(tester.widget<Text>(find.textContaining(' / 5')).data!);
    }
    // Without size checks it would pair 2–3 and 4–5.
    expect(labels, ['2 / 5', '3 / 5', '4–5 / 5']);
  });

  testWidgets('reader: swipe down shows the controls, swipe up hides them, sideways still turns pages', (tester) async {
    final store = await phone(tester);
    final ch1 = p.join(root.path, 'Moon Story', 'Moon Story - c0001.cbz');
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    final pages = find.byType(PageView);
    expect(find.text('1 / 3'), findsNothing);

    await tester.drag(pages, const Offset(0, 200));
    await settle(tester);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(store.savedPage(ch1), 0); // the page stays put

    // A short wobble does nothing.
    await tester.drag(pages, const Offset(0, -30));
    await settle(tester);
    expect(find.text('1 / 3'), findsOneWidget);

    await tester.drag(pages, const Offset(0, -200));
    await settle(tester);
    expect(find.text('1 / 3'), findsNothing);

    // Manga: swiping to the right goes forward, and doesn't show the controls.
    await tester.drag(pages, const Offset(300, 20));
    await settle(tester);
    expect(store.savedPage(ch1), 1);
    expect(find.text('2 / 3'), findsNothing);
  });

  testWidgets('vertical mode: scrolling back with a finger shows the controls, scrolling on hides them', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'libraryPath': root.path, 'readingMode': 'vertical'});
    final store = await AppStore.load();
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    final list = find.byType(CustomScrollView);
    String label() => find.textContaining(' / 3').evaluate().isEmpty ? 'hidden' : 'shown';

    await tester.drag(list, const Offset(0, -300));
    await settle(tester);
    expect(label(), 'hidden');
    await tester.drag(list, const Offset(0, 150));
    await settle(tester);
    expect(label(), 'shown');
    await tester.drag(list, const Offset(0, -150));
    await settle(tester);
    expect(label(), 'hidden');

    // The keyboard scrolls without bringing them up.
    await tester.drag(list, const Offset(0, -300));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect(label(), 'hidden');
  });

  testWidgets('left-handed: reader buttons, Continue and back to top move to the left', (tester) async {
    final store = await phone(tester);
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story'));
    await settle(tester);
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(tester.getCenter(find.ancestor(of: find.byIcon(Icons.play_arrow), matching: find.byType(FloatingActionButton))).dx, greaterThan(width / 2));

    await tester.tap(find.text('Ch. 1 - Arrival'));
    await settle(tester);
    await tester.drag(find.byType(PageView), const Offset(0, 200));
    await settle(tester);
    final menu = find.byTooltip('Reading mode');
    expect(tester.getCenter(menu).dx, greaterThan(width / 2));
    // Everything sits at the bottom, in reach of a thumb.
    expect(tester.getCenter(menu).dy, greaterThan(tester.view.physicalSize.height / tester.view.devicePixelRatio / 2));
    expect(tester.getCenter(find.byType(BackButton)).dx, lessThan(width / 2));

    await tester.tap(menu);
    await pumpAnimations(tester);
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<Object>, 'Left-handed controls'));
    await pumpAnimations(tester);
    expect(store.leftHanded, isTrue);
    expect(tester.getCenter(menu).dx, lessThan(width / 2));
    expect(tester.getCenter(find.byType(BackButton)).dx, greaterThan(width / 2));

    await tester.pageBack();
    await settle(tester);
    expect(tester.getCenter(find.ancestor(of: find.byIcon(Icons.play_arrow), matching: find.byType(FloatingActionButton))).dx, lessThan(width / 2));
  });

  testWidgets('series: Continue after finishing a chapter opens the next one at its start', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final moon = p.join(root.path, 'Moon Story');
    final ch1 = p.join(moon, 'Moon Story - c0001.cbz'), ch2 = p.join(moon, 'Moon Story - c0002.cbz');
    SharedPreferences.setMockInitialValues({
      'libraryPath': root.path,
      'last:$moon': ch1,
      'page:$ch1': 2,
      'pages:$ch1': 3, // read to the end
    });
    final store = await AppStore.load();
    await tester.pumpWidget(MangaReaderApp(store: store));
    await settle(tester);
    await tester.tap(find.text('Moon Story').last);
    await settle(tester);
    await tester.tap(find.text('Continue'));
    await settle(tester);
    expect(store.lastChapter(moon), ch2);
    expect(store.savedPage(ch2), 0);
  });
}
