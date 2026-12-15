import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../library/cbz.dart';
import '../library/library.dart';
import '../library/store.dart';
import '../theme.dart';

bool get _isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// Whether a screen has room for two pages side by side: wider than tall, or
/// close to square like an unfolded foldable (about 5:6). An upright phone or
/// tablet (3:4 at most) is too narrow.
bool fitsSpread(Size screen) => screen.width > screen.height * 0.75;

/// Two-page spreads: the first page (the cover) alone, [wide] pages (a
/// double-page scan in one image) alone, the rest in pairs.
List<List<int>> spreadLayout(int pages, {Set<int> wide = const {}}) {
  if (pages == 0) return const [];
  final spreads = <List<int>>[
    [0],
  ];
  var i = 1;
  while (i < pages) {
    if (!wide.contains(i) && i + 1 < pages && !wide.contains(i + 1)) {
      spreads.add([i, i + 1]);
      i += 2;
    } else {
      spreads.add([i++]);
    }
  }
  return spreads;
}

/// Reads one chapter at a time and flows into the next/previous chapter at
/// the ends. Three reading modes (saved per series):
///
///   Right to left / Left to right (paged):
///     tap left/right third -> page turn (follows reading direction)
///     swipe, also past either end into the next/previous chapter;
///     pinch to zoom (swiping is locked while zoomed)
///     options: fit width (scroll down a tall page), two-page spreads
///   Vertical scroll (webtoon style, continuous):
///     tap top/bottom third -> scroll up/down by most of a screen
///     scroll freely; chapter links at the start and end of each chapter
///
///   Both: tap the middle to show/hide controls, or swipe down to show them
///   and up to hide them (in a scrolling view: scroll back / on by a finger).
///   The controls sit together at the bottom, in reach of one thumb, mirrored
///   for left-handed use.
///   Keyboard: arrows, PageUp/PageDown, Space, media next/previous, Enter,
///   Esc, F11 (full screen, desktop). Android: volume down/up turn pages.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.series,
    required this.chapters,
    required this.chapterIndex,
    required this.initialPage,
    required this.store,
  });

  final Series series;
  final List<CbzInfo> chapters;
  final int chapterIndex;
  final int initialPage;
  final AppStore store;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

const _centerKey = ValueKey('reader-center');

/// A page's file contents. [data] is there as soon as they are read, so a
/// page loaded ahead of time can be drawn on its very first frame, where
/// waiting on [future] would flash an empty page.
class _PageBytes {
  _PageBytes(this.future) {
    future.then<void>((d) => data = d, onError: (Object _) {}); // the page widget shows the error
  }

  final Future<Uint8List> future;
  Uint8List? data;
}

// The page images. Decoding ahead only helps if the page widget then asks for
// exactly the same image, so both get it from here.

/// Decoded to fit in [max].
ImageProvider _fittedImage(Uint8List bytes, Size max) => ResizeImage(
      MemoryImage(bytes),
      width: max.width.round(),
      height: max.height.round(),
      policy: ResizeImagePolicy.fit,
      allowUpscaling: false,
    );

/// Decoded to [width], whatever the height.
ImageProvider _widthImage(Uint8List bytes, int width) =>
    ResizeImage(MemoryImage(bytes), width: width, allowUpscaling: false);

enum _ReaderToggle { spreads, doubleTapZoom, leftHanded, cover }

IconData _modeIcon(ReadingMode m) => switch (m) {
      ReadingMode.rightToLeft => Icons.keyboard_double_arrow_left,
      ReadingMode.leftToRight => Icons.keyboard_double_arrow_right,
      ReadingMode.vertical => Icons.keyboard_double_arrow_down,
    };

class _ReaderScreenState extends State<ReaderScreen> {
  late int _chapter;
  late int _page;
  late ReadingMode _mode;
  var _pageController = PageController();
  var _scrollController = ScrollController();

  /// Vertical mode: the page the list was built to start at (offset 0). Pages
  /// before it grow upward, so jumping anywhere needs no knowledge of heights.
  int _anchor = 0;

  /// Bumped to rebuild the page list at [_page] (chapter switch, slider, mode).
  int _layoutGen = 0;

  bool _showUi = false;
  bool _zoomed = false;
  bool _fullScreen = false;

  /// Paged modes: how pages fill the screen, and whether two-page spreads are
  /// wanted (shown only when the screen has room, see [fitsSpread]: [_spreadShown]).
  late PageFit _fit;
  late bool _spreads;
  bool _spreadShown = false;

  /// Pages of this chapter wider than tall (double-page scans), shown alone
  /// in spreads; known once [loadPageSizes] has read the headers.
  Set<int> _wide = const {};

  /// The chapter's spreads, and the spread each page is in.
  List<List<int>> _spreadList = const [];
  List<int> _spreadOf = const [];

  /// Loaded page bytes by (chapter, page); holds the next chapter's first
  /// pages too once the end is near.
  final _pages = <(int, int), _PageBytes>{};

  /// Fit-width pages' scroll controllers, so taps and keys scroll a tall page
  /// before turning it.
  final _fitScrolls = <int, ScrollController>{};

  /// Vertical mode: measured height/width of pages, so a page that is
  /// rebuilt after scrolling away comes back at its real size.
  final _aspect = <int, double>{};

  /// Vertical mode: the page widgets currently built, to work out which page
  /// is on screen.
  final _built = <int, BuildContext>{};
  final _focus = FocusNode();

  /// Vertical mode, touch only: how far the finger has pulled past the end of
  /// the chapter. Filling [_pullThreshold] opens the next chapter.
  double _pull = 0;
  static const _pullThreshold = 140.0;

  /// Paged modes, touch only: how far the finger has swiped past the last page
  /// (positive) or the first (negative). Letting go beyond [_swipeThreshold]
  /// changes chapter.
  double _swipe = 0;
  static const _swipeThreshold = 40.0;

  /// How far a finger has to move up or down to show or hide the controls.
  static const _uiSwipeDistance = 60.0;

  /// Paged fit-to-screen pages: where the one finger on the screen went down,
  /// or null once a second finger (a pinch) joins.
  Offset? _uiSwipeStart;
  int _pointers = 0;

  /// Scrolling views (vertical mode, fit-width pages): how far the current
  /// touch drag has scrolled, back (negative) or on.
  double _uiDrag = 0;

  CbzInfo get _info => widget.chapters[_chapter];
  int get _count => _info.pages.length;
  bool get _vertical => _mode == ReadingMode.vertical;
  bool get _rtl => _mode == ReadingMode.rightToLeft;

  @override
  void initState() {
    super.initState();
    final seriesPath = widget.series.path;
    _mode = widget.store.readingMode(seriesPath);
    _fit = widget.store.pageFit(seriesPath);
    _spreads = widget.store.spreads(seriesPath);
    _openChapter(widget.chapterIndex, widget.initialPage);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (widget.store.keepScreenOn) _quietly(WakelockPlus.enable);
  }

  @override
  void dispose() {
    _middleTap?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _quietly(WakelockPlus.disable);
    if (_fullScreen) _quietly(() => windowManager.setFullScreen(false));
    _pageController.dispose();
    _scrollController.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Platform extras (wake lock, window) are nice to have: a platform
  /// without them (or a test) just goes without.
  static void _quietly(Future<void> Function() action) {
    try {
      action().catchError((Object _) {});
    } catch (_) {}
  }

  // ---------------------------------------------------------------- state

  void _openChapter(int index, int page) {
    _chapter = index;
    // Pages of other chapters go, except this one's if they were preloaded.
    _pages.removeWhere((key, _) => key.$1 != index);
    _fitScrolls.clear();
    _aspect.clear();
    _built.clear();
    _page = _count == 0 ? 0 : page.clamp(0, _count - 1);
    _zoomed = false;
    _pull = 0;
    _swipe = 0;
    _wide = const {};
    _layoutSpreads();
    if (_spreads) _findWidePages();
    _rebuildAt(_page);
    widget.store.setLastChapter(widget.series.path, _info.key);
    _saveProgress();
    _prefetch();
  }

  void _layoutSpreads() {
    _spreadList = spreadLayout(_count, wide: _wide);
    _spreadOf = List.filled(_count, 0);
    for (var v = 0; v < _spreadList.length; v++) {
      for (final page in _spreadList[v]) {
        _spreadOf[page] = v;
      }
    }
  }

  /// Reads the page sizes, then re-pairs the spreads around wide pages,
  /// staying on the current page.
  void _findWidePages() {
    final chapter = _chapter, info = _info;
    loadPageSizes(info.path, info.entries).then((sizes) {
      if (!mounted || chapter != _chapter) return;
      final wide = <int>{
        for (var i = 0; i < sizes.length; i++)
          if (sizes[i] case (final w, final h) when w > h) i,
      };
      if (wide.length == _wide.length && wide.containsAll(_wide)) return;
      setState(() {
        _wide = wide;
        _layoutSpreads();
        if (_spreadShown) _rebuildAt(_page);
      });
    });
  }

  /// Fresh scroll controllers positioned at [page]. The old ones are disposed
  /// after the frame, once the old views have let go of them.
  void _rebuildAt(int page) {
    _anchor = page;
    _layoutGen++;
    _zoomKeys.clear();
    final oldPage = _pageController, oldScroll = _scrollController;
    _pageController = PageController(initialPage: _viewIndexOf(page));
    _scrollController = ScrollController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldPage.dispose();
      oldScroll.dispose();
    });
  }

  void _saveProgress() {
    if (_count > 0) widget.store.savePage(_info.key, _page, _count);
  }

  _PageBytes _pageBytes(int i) => _bytesOf(_chapter, i);

  _PageBytes _bytesOf(int chapter, int page) {
    final info = widget.chapters[chapter];
    return _pages.putIfAbsent((chapter, page), () => _PageBytes(loadPage(info.path, info.entries[page])));
  }

  /// Load the next pages ahead of time (and the next chapter's first pages
  /// near the end, so moving on shows no spinner), and drop ones far behind,
  /// so memory stays flat on a small device.
  void _prefetch() {
    final ahead = _spreadShown ? 4 : 2;
    for (var i = _page - 1; i <= _page + ahead; i++) {
      if (i >= 0 && i < _count) _pageBytes(i);
    }
    final next = _chapter + 1;
    final nearEnd = _page >= _count - 3;
    if (nearEnd && next < widget.chapters.length) {
      final nextCount = widget.chapters[next].pages.length;
      for (var i = 0; i < math.min(2, nextCount); i++) {
        _bytesOf(next, i);
      }
    }
    final keep = _vertical ? 5 : (_spreadShown ? 6 : 3);
    _pages.removeWhere((key, _) {
      final (chapter, page) = key;
      if (chapter == _chapter) return (page - _page).abs() > keep;
      return !(nearEnd && chapter == next && page < 2);
    });
  }

  /// Paged modes: decodes the pages around the current one (and the next
  /// chapter's first page at the end) into the image cache. Decoding a scan
  /// takes a phone several frames, so starting when the page slides in would
  /// show black first. [screen] is in physical pixels.
  void _decodeAhead(Size screen) {
    if (!mounted || _vertical || _count == 0) return;
    final view = _viewIndexOf(_page);
    for (final v in [view + 1, view - 1, view + 2]) {
      if (v < 0 || v >= _viewCount) continue;
      final pages = _pagesOfView(v);
      for (final page in pages) {
        _decode(_chapter, page, screen, pages.length);
      }
    }
    final next = _chapter + 1;
    if (view == _viewCount - 1 && next < widget.chapters.length && widget.chapters[next].pages.isNotEmpty) {
      _decode(next, 0, screen, 1);
    }
  }

  Future<void> _decode(int chapter, int page, Size screen, int pagesInView) async {
    final entry = _bytesOf(chapter, page);
    final Uint8List bytes;
    try {
      bytes = await entry.future;
    } catch (_) {
      return; // the page itself shows the error when it is reached
    }
    // The reader may have moved far away while the file was read.
    if (!mounted || !identical(_pages[(chapter, page)], entry)) return;
    await precacheImage(_pagedImage(bytes, screen, pagesInView), context, onError: (_, _) {});
  }

  ImageProvider _pagedImage(Uint8List bytes, Size screen, int pagesInView) => !_spreadShown && _fit == PageFit.width
      ? _widthImage(bytes, screen.width.round())
      : _fittedImage(bytes, _maxDecodeSize(screen, pagesInView));

  /// No larger than 2x the screen: keeps zoom sharp without holding full-size
  /// scans in memory.
  static Size _maxDecodeSize(Size screen, int pagesInView) => Size(screen.width / pagesInView, screen.height) * 2;

  void _setPage(int i) {
    if (i == _page) return;
    setState(() {
      _page = i;
      _zoomed = false;
    });
    _saveProgress();
    _prefetch();
  }

  void _jumpTo(int page) {
    if (_vertical) {
      setState(() => _rebuildAt(page));
      _setPage(page);
    } else {
      _pageController.jumpToPage(_viewIndexOf(page));
    }
  }

  // Paged view positions: one per page, or one per spread.
  int _viewIndexOf(int page) => _spreadShown && page < _spreadOf.length ? _spreadOf[page] : page;
  int get _viewCount => _spreadShown ? _spreadList.length : _count;

  List<int> _pagesOfView(int view) => _spreadShown ? _spreadList[view] : [view];

  /// The page a view position stands for: a spread's last page, so reaching
  /// the final spread counts the chapter as read.
  int _pageOfView(int view) => _spreadShown ? _spreadList[view].last : view;

  void _setFit(PageFit fit) {
    if (fit == _fit) return;
    setState(() {
      _fit = fit;
      _zoomed = false;
      _fitScrolls.clear();
      _rebuildAt(_page);
    });
    widget.store.setPageFit(widget.series.path, fit);
    _focus.requestFocus();
  }

  void _setSpreads(bool on) {
    setState(() => _spreads = on); // the paged view switches layout on its next build
    if (on) _findWidePages();
    widget.store.setSpreads(widget.series.path, on);
    _focus.requestFocus();
  }

  Future<void> _setDoubleTapZoom(bool on) async {
    await widget.store.setDoubleTapZoom(on);
    if (mounted) setState(() {});
    _focus.requestFocus();
  }

  Future<void> _setLeftHanded(bool on) async {
    await widget.store.setLeftHanded(on);
    if (mounted) setState(() {});
    _focus.requestFocus();
  }

  Future<void> _toggleFullScreen() async {
    if (!_isDesktop) return;
    final on = !_fullScreen;
    setState(() => _fullScreen = on);
    _quietly(() => windowManager.setFullScreen(on));
  }

  void _setMode(ReadingMode mode) {
    if (mode == _mode) return;
    setState(() {
      _mode = mode;
      _zoomed = false;
      _built.clear();
      _rebuildAt(_page);
    });
    widget.store.setReadingMode(widget.series.path, mode);
    _focus.requestFocus(); // the menu took focus; give the keys back to the reader
  }

  // ----------------------------------------------------------- navigation

  void _next() {
    if (_vertical && _scrollController.hasClients) {
      final pos = _scrollController.position;
      if (pos.pixels < pos.maxScrollExtent - 1) {
        _scrollController.animateTo(
          math.min(pos.pixels + pos.viewportDimension * 0.85, pos.maxScrollExtent),
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        return;
      }
    } else if (!_vertical) {
      if (_scrollFitPage(down: true)) return;
      final view = _viewIndexOf(_page);
      if (view < _viewCount - 1) {
        _pageController.jumpToPage(view + 1);
        return;
      }
    }
    _nextChapter();
  }

  void _nextChapter() {
    if (_chapter < widget.chapters.length - 1) {
      _switchChapter(_chapter + 1, atEnd: false);
    } else {
      _toast('This is the last chapter');
    }
  }

  void _prev() {
    if (_vertical && _scrollController.hasClients) {
      final pos = _scrollController.position;
      if (pos.pixels > pos.minScrollExtent + 1) {
        _scrollController.animateTo(
          math.max(pos.pixels - pos.viewportDimension * 0.85, pos.minScrollExtent),
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        return;
      }
    } else if (!_vertical) {
      if (_scrollFitPage(down: false)) return;
      final view = _viewIndexOf(_page);
      if (view > 0) {
        _pageController.jumpToPage(view - 1);
        return;
      }
    }
    _prevChapter();
  }

  /// Back into the previous chapter, at its last page.
  void _prevChapter() {
    if (_chapter > 0) {
      _switchChapter(_chapter - 1, atEnd: true);
    } else {
      _toast('This is the first page');
    }
  }

  /// "5", or "4–5" for a spread.
  String _pageLabel() {
    if (!_spreadShown || _vertical) return '${_page + 1}';
    final pages = _spreadList[_spreadOf[_page]];
    return pages.length == 1 ? '${pages.single + 1}' : '${pages.first + 1}–${pages.last + 1}';
  }

  /// Fit width: scrolls the current page by most of a screen if it has more
  /// in that direction. Returns whether it scrolled.
  bool _scrollFitPage({required bool down}) {
    if (_fit != PageFit.width || _spreadShown) return false;
    final c = _fitScrolls[_page];
    if (c == null || !c.hasClients) return false;
    final pos = c.position;
    final canMove = down ? pos.pixels < pos.maxScrollExtent - 1 : pos.pixels > pos.minScrollExtent + 1;
    if (!canMove) return false;
    final step = pos.viewportDimension * 0.85;
    c.animateTo(
      (pos.pixels + (down ? step : -step)).clamp(pos.minScrollExtent, pos.maxScrollExtent),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    return true;
  }

  void _switchChapter(int index, {required bool atEnd}) {
    final target = widget.chapters[index];
    if (target.pages.isEmpty) {
      _toast('${target.displayTitle} can’t be opened');
      return;
    }
    setState(() => _openChapter(index, atEnd ? target.pages.length - 1 : 0));
    _toast(target.displayTitle);
  }

  Future<void> _useAsCover() async {
    final page = _page;
    await widget.store.setCover(widget.series.path, (path: _info.path, page: _info.pages[page]));
    if (mounted) _toast('Page ${page + 1} is now the cover');
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(milliseconds: 1500)));
  }

  /// A tap in the middle shows or hides the controls; two quick taps there
  /// zoom the page instead. Only the middle waits for a second tap: page
  /// turns at the sides stay instant.
  void _onMiddleTap(Offset at) {
    final page = _vertical || !widget.store.doubleTapZoom ? null : _zoomKeys[_viewIndexOf(_page)]?.currentState;
    if (page == null) {
      setState(() => _showUi = !_showUi);
      return;
    }
    if (_middleTap?.isActive ?? false) {
      _middleTap!.cancel();
      _middleTap = null;
      page.toggleZoom(at);
      return;
    }
    _middleTap = Timer(_doubleTapWindow, () {
      _middleTap = null;
      if (mounted) setState(() => _showUi = !_showUi);
    });
  }

  static const _doubleTapWindow = Duration(milliseconds: 250);
  Timer? _middleTap;

  /// The paged view's zoomable pages by view index, to zoom on a double tap.
  final _zoomKeys = <int, GlobalKey<_ZoomablePageState>>{};

  void _onTapUp(TapUpDetails d, Size size) {
    _focus.requestFocus();
    // Paged modes split the screen into left/middle/right, vertical into top/middle/bottom.
    final pos = _vertical ? d.localPosition.dy : d.localPosition.dx;
    final extent = _vertical ? size.height : size.width;
    if (pos > extent / 3 && pos < extent * 2 / 3) {
      _onMiddleTap(d.localPosition);
      return;
    }
    final first = pos <= extent / 3; // top or left
    if (_vertical) {
      first ? _prev() : _next();
    } else {
      // Manga (RTL): tapping the left edge moves forward.
      (first == _rtl) ? _next() : _prev();
    }
  }

  void _setUi(bool show) {
    if (show != _showUi) setState(() => _showUi = show);
  }

  /// Paged pages that don't scroll up and down themselves: fit to screen, or
  /// spreads. Fit-width pages scroll, so they go through [_trackUiDrag].
  bool get _swipesShowUi => _spreadShown || _fit != PageFit.width;

  void _onPointerDown(PointerDownEvent e) {
    _pointers++;
    _uiSwipeStart = _pointers == 1 ? e.position : null;
  }

  /// One finger lifting after moving mostly up or down on a fitted page:
  /// down shows the controls, up hides them. A sideways swipe turns the page.
  void _onPointerUp(PointerUpEvent e) {
    _pointers = math.max(0, _pointers - 1);
    final start = _uiSwipeStart;
    _uiSwipeStart = null;
    if (start == null || _pointers > 0 || _zoomed || !_swipesShowUi) return;
    final d = e.position - start;
    if (d.dy.abs() < _uiSwipeDistance || d.dy.abs() < d.dx.abs() * 2) return;
    _setUi(d.dy > 0);
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointers = math.max(0, _pointers - 1);
    _uiSwipeStart = null;
  }

  /// Scrolling views: a finger scrolling back (pulling down) shows the
  /// controls, scrolling on hides them, like a browser's toolbar. Only touch
  /// drags count: taps, keys and the slider scroll without changing them.
  void _trackUiDrag(ScrollNotification n) {
    if (n is ScrollStartNotification) {
      _uiDrag = 0;
      return;
    }
    final (drag, delta) = switch (n) {
      ScrollUpdateNotification() => (n.dragDetails, n.scrollDelta ?? 0),
      // Pulling down past the top of a page or chapter.
      OverscrollNotification() => (n.dragDetails, n.overscroll),
      _ => (null, 0.0),
    };
    if (!_isTouch(drag)) return;
    _uiDrag += delta;
    if (_uiDrag.abs() >= _uiSwipeDistance) {
      _setUi(_uiDrag < 0);
      _uiDrag = 0;
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final action = _keyAction(event.logicalKey);
    if (action == null) return KeyEventResult.ignored;
    // Key up of a key we use is ours too: passed on, Android would act on
    // it (volume panel, focus highlight).
    if (event is KeyDownEvent || event is KeyRepeatEvent) action();
    return KeyEventResult.handled;
  }

  /// What a key does in the reader, or null for keys it doesn't use.
  VoidCallback? _keyAction(LogicalKeyboardKey k) {
    if (k == LogicalKeyboardKey.arrowLeft) {
      return () => _rtl ? _next() : _prev();
    } else if (k == LogicalKeyboardKey.arrowRight) {
      return () => _rtl ? _prev() : _next();
    } else if (k == LogicalKeyboardKey.pageDown ||
        k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.arrowDown ||
        k == LogicalKeyboardKey.mediaTrackNext) {
      return _next;
    } else if (k == LogicalKeyboardKey.pageUp ||
        k == LogicalKeyboardKey.arrowUp ||
        k == LogicalKeyboardKey.mediaTrackPrevious) {
      return _prev;
    } else if (Platform.isAndroid && k == LogicalKeyboardKey.audioVolumeDown) {
      return _next; // handled here, so the volume doesn't change
    } else if (Platform.isAndroid && k == LogicalKeyboardKey.audioVolumeUp) {
      return _prev;
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.mediaPlayPause) {
      return () => setState(() => _showUi = !_showUi);
    } else if (k == LogicalKeyboardKey.f11 && _isDesktop) {
      return _toggleFullScreen;
    } else if (k == LogicalKeyboardKey.escape) {
      return () => _fullScreen ? _toggleFullScreen() : Navigator.maybePop(context);
    }
    return null;
  }

  // ---------------------------------------------------------------- views

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (_count == 0) {
      body = Center(child: Text(_info.error ?? 'No pages', style: const TextStyle(color: readerInkSoft)));
    } else {
      body = _vertical
          ? _verticalView()
          // Swipes on a fitted page are read from the raw pointers, outside
          // the gesture arena, so the page view's drag and zooming work as before.
          : Listener(
              onPointerDown: _onPointerDown,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerCancel,
              child: _pagedView(),
            );
    }
    return Theme(
      data: duskTheme,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Stack(
            children: [
              Positioned.fill(child: body),
              if (_showUi) ..._overlay(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pagedView() {
    return LayoutBuilder(
      builder: (context, box) {
        // Spreads only where they fit: on a phone held upright two pages
        // would each be tiny. Turning or unfolding the device, or resizing the
        // window, switches layout, keeping the current page.
        final spread = _spreads && fitsSpread(box.biggest);
        if (spread != _spreadShown) {
          _spreadShown = spread;
          _zoomed = false;
          _rebuildAt(_page);
        }
        final screen = box.biggest * MediaQuery.devicePixelRatioOf(context);
        // Every page turn and chapter change rebuilds this, so it keeps up.
        WidgetsBinding.instance.addPostFrameCallback((_) => _decodeAhead(screen));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _onTapUp(d, box.biggest),
          child: NotificationListener<ScrollNotification>(
            onNotification: _onPagedScroll,
            child: PageView.builder(
              key: ValueKey('${_info.key}/$_layoutGen'),
              controller: _pageController,
              reverse: _rtl,
              physics: _zoomed ? const NeverScrollableScrollPhysics() : _pagedPhysics,
              itemCount: _viewCount,
              onPageChanged: (view) => _setPage(_pageOfView(view)),
              itemBuilder: (context, view) {
                if (!_spreadShown && _fit == PageFit.width) {
                  return _FitWidthPage(
                    key: ValueKey('${_info.key}@$view/width'),
                    bytes: _pageBytes(view),
                    width: box.maxWidth,
                    decodeWidth: screen.width.round(),
                    onScroll: (c) => c == null ? _fitScrolls.remove(view) : _fitScrolls[view] = c,
                  );
                }
                final pages = _pagesOfView(view);
                return _ZoomablePage(
                  key: _zoomKeys[view] ??= GlobalKey(debugLabel: '${_info.key}@${pages.join('-')}'),
                  // Right to left: the first page of a spread sits on the right.
                  bytes: [for (final p in (_rtl ? pages.reversed : pages)) _pageBytes(p)],
                  maxDecodeSize: _maxDecodeSize(screen, pages.length),
                  onZoomChanged: (z) {
                    if (z != _zoomed) setState(() => _zoomed = z);
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// Clamping reports a swipe past the ends as overscroll on every platform;
  /// always scrollable so that works in a one-page chapter too.
  static const _pagedPhysics = PageScrollPhysics(
    parent: AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
  );

  /// Swiping on past the last or first page changes chapter, like tapping
  /// there does. It happens on letting go, so swiping back cancels it.
  bool _onPagedScroll(ScrollNotification n) {
    if (n.depth != 0) {
      // A fit-width page scrolling up or down.
      if (n.metrics.axis == Axis.vertical) _trackUiDrag(n);
      return false;
    }
    if (n is OverscrollNotification && _isTouch(n.dragDetails)) {
      _swipe += n.overscroll;
    } else if (n is ScrollStartNotification || n is ScrollUpdateNotification) {
      _swipe = 0;
    } else if (n is ScrollEndNotification) {
      final swipe = _swipe;
      _swipe = 0;
      if (swipe >= _swipeThreshold) {
        _nextChapter();
      } else if (swipe <= -_swipeThreshold) {
        _prevChapter();
      }
    }
    return false;
  }

  Widget _verticalView() {
    return LayoutBuilder(
      builder: (context, box) {
        // Full width on a phone; capped on a wide desktop window so pages stay readable.
        final width = math.min(box.maxWidth, math.max(box.maxHeight * 0.9, 480.0));
        final decodeWidth = (width * MediaQuery.devicePixelRatioOf(context)).round();
        Widget page(int i) => _VerticalPage(
              key: ValueKey('${_info.key}@$i'),
              index: i,
              bytes: _pageBytes(i),
              width: width,
              decodeWidth: decodeWidth,
              aspect: _aspect[i],
              onAspect: (a) => _aspect[i] = a,
              onBuilt: (ctx) => _built[i] = ctx,
              onDisposed: (ctx) {
                if (_built[i] == ctx) _built.remove(i);
              },
            );
        final list = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _onTapUp(d, box.biggest),
          child: NotificationListener<ScrollNotification>(
            onNotification: _onVerticalScroll,
            child: CustomScrollView(
              key: ValueKey('${_info.key}/$_layoutGen'),
              controller: _scrollController,
              // Clamping (no bounce) on every platform: dragging past the end
              // reports overscroll, which drives the pull-to-next-chapter circle.
              physics: const ClampingScrollPhysics(),
              center: _centerKey,
              slivers: [
                // Pages before the anchor, growing upward; the chapter start card on top.
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => i == _anchor ? _chapterEdge(previous: true) : page(_anchor - 1 - i),
                    childCount: _anchor + 1,
                  ),
                ),
                // The anchor page and everything after it; the chapter end card last.
                SliverList(
                  key: _centerKey,
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => i == _count - _anchor ? _chapterEdge(previous: false) : page(_anchor + i),
                    childCount: _count - _anchor + 1,
                  ),
                ),
              ],
            ),
          ),
        );
        return Stack(
          children: [
            Positioned.fill(child: list),
            if (_pull > 0) _pullIndicator(),
          ],
        );
      },
    );
  }

  bool _onVerticalScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    _trackUiDrag(n);
    if (n is ScrollUpdateNotification || n is ScrollEndNotification) _updateVisiblePage();
    if (n is OverscrollNotification && n.overscroll > 0 && _isTouch(n.dragDetails)) {
      _addPull(n.overscroll);
    } else if (_pull > 0 &&
        ((n is ScrollUpdateNotification && (n.scrollDelta ?? 0) < 0) || n is ScrollEndNotification)) {
      setState(() => _pull = 0); // scrolled back up, or let go before the circle filled
    }
    return false;
  }

  static bool _isTouch(DragUpdateDetails? d) =>
      d != null &&
      (d.kind == PointerDeviceKind.touch ||
          d.kind == PointerDeviceKind.stylus ||
          d.kind == PointerDeviceKind.invertedStylus);

  void _addPull(double amount) {
    final pull = math.min(_pull + amount, _pullThreshold);
    if (pull >= _pullThreshold && _chapter < widget.chapters.length - 1) {
      HapticFeedback.mediumImpact();
      _switchChapter(_chapter + 1, atEnd: false); // resets _pull
      return;
    }
    if (pull != _pull) setState(() => _pull = pull);
  }

  Widget _pullIndicator() {
    final hasNext = _chapter < widget.chapters.length - 1;
    final progress = (_pull / _pullThreshold).clamp(0.0, 1.0);
    return Positioned(
      left: 0,
      right: 0,
      bottom: 32,
      child: IgnorePointer(
        child: Opacity(
          // Fade in over the first part of the pull so tiny overscrolls stay quiet.
          opacity: (progress * 4).clamp(0.0, 1.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: const BoxDecoration(color: readerBar, shape: BoxShape.circle),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: CircularProgressIndicator(
                        value: hasNext ? progress : 0,
                        strokeWidth: 4,
                        backgroundColor: Color(0x3DF0E9DA),
                      ),
                    ),
                    Icon(hasNext ? Icons.keyboard_double_arrow_down : Icons.block, color: readerInk),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(color: readerBar, borderRadius: BorderRadius.circular(16)),
                child: Text(
                  hasNext ? 'Next: ${widget.chapters[_chapter + 1].displayTitle}' : 'This is the last chapter',
                  style: const TextStyle(color: readerInk),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The current page is the one crossing a line 30% down the screen.
  void _updateVisiblePage() {
    final viewport = context.findRenderObject() as RenderBox?;
    if (viewport == null) return;
    final line = viewport.size.height * 0.3;
    for (final entry in _built.entries) {
      final box = entry.value.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (top <= line && top + box.size.height > line) {
        _setPage(entry.key);
        return;
      }
    }
  }

  Widget _chapterEdge({required bool previous}) {
    final target = previous ? _chapter - 1 : _chapter + 1;
    final exists = target >= 0 && target < widget.chapters.length;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 16),
      child: Column(
        children: [
          Text(
            '${previous ? 'Start' : 'End'} of ${_info.displayTitle}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: readerInkSoft),
          ),
          const SizedBox(height: 12),
          if (exists)
            FilledButton.tonal(
              onPressed: () => _switchChapter(target, atEnd: previous),
              child: Text('${previous ? 'Previous' : 'Next'}: ${widget.chapters[target].displayTitle}'),
            ),
          if (exists && !previous) ...[
            const SizedBox(height: 8),
            const Text('or keep pulling up', style: TextStyle(color: readerInkFaint, fontSize: 12)),
          ],
          if (!exists)
            Text(
              previous ? 'This is the first chapter' : 'This is the last chapter',
              style: const TextStyle(color: readerInkFaint),
            ),
        ],
      ),
    );
  }

  /// The controls, all in one panel at the bottom where a thumb reaches them.
  /// Left-handed, the buttons swap sides so the menu is under the left thumb.
  List<Widget> _overlay(BuildContext context) {
    final hasPrev = _chapter > 0, hasNext = _chapter < widget.chapters.length - 1;
    final marked = widget.store.isBookmarked(widget.series.path, _info.key);
    final left = widget.store.leftHanded;
    final actions = <Widget>[
      const BackButton(color: readerInk),
      Expanded(
        child: Column(
          crossAxisAlignment: left ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Text(widget.series.name,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: readerInkSoft, fontSize: 12)),
            Text(_info.displayTitle,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: readerInk, fontSize: 16)),
          ],
        ),
      ),
      if (_isDesktop)
        IconButton(
          tooltip: _fullScreen ? 'Exit full screen (F11)' : 'Full screen (F11)',
          color: readerInk,
          icon: Icon(_fullScreen ? Icons.fullscreen_exit : Icons.fullscreen),
          onPressed: () {
            _toggleFullScreen();
            _focus.requestFocus();
          },
        ),
      IconButton(
        tooltip: marked ? 'Remove bookmark' : 'Bookmark this chapter',
        color: readerInk,
        icon: Icon(marked ? Icons.bookmark : Icons.bookmark_border),
        onPressed: () async {
          final added = await widget.store.toggleBookmark(widget.series.path, _info.key);
          if (!mounted) return;
          setState(() {});
          _toast(added ? 'Bookmarked ${_info.displayTitle}' : 'Bookmark removed');
          _focus.requestFocus();
        },
      ),
      _optionsMenu(),
    ];
    return [
      Positioned(
        bottom: 0,
        left: 0,
        right: 0,
        child: Material(
          color: readerBar,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: left ? actions.reversed.toList() : actions),
                  Directionality(
                    // The slider runs the same way the pages do.
                    textDirection: _rtl ? TextDirection.rtl : TextDirection.ltr,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Previous chapter',
                          color: readerInk,
                          onPressed: hasPrev ? () => _switchChapter(_chapter - 1, atEnd: false) : null,
                          icon: const Icon(Icons.skip_previous),
                        ),
                        Expanded(
                          child: _count > 1
                              ? Slider(
                                  value: _page.toDouble(),
                                  max: (_count - 1).toDouble(),
                                  divisions: _count - 1,
                                  label: '${_page + 1}',
                                  onChanged: (v) => _jumpTo(v.round()),
                                  onChangeEnd: (_) => _focus.requestFocus(),
                                )
                              : const SizedBox(height: 48),
                        ),
                        // Left to right even inside the right-to-left bar, or "1 / 39" reads "39 / 1".
                        Text('${_pageLabel()} / $_count',
                            textDirection: TextDirection.ltr, style: const TextStyle(color: readerInk)),
                        IconButton(
                          tooltip: 'Next chapter',
                          color: readerInk,
                          onPressed: hasNext ? () => _switchChapter(_chapter + 1, atEnd: false) : null,
                          icon: const Icon(Icons.skip_next),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _optionsMenu() => PopupMenuButton<Object>(
        tooltip: 'Reading mode',
        initialValue: _mode,
        onSelected: (choice) => switch (choice) {
          ReadingMode m => _setMode(m),
          PageFit f => _setFit(f),
          _ReaderToggle.spreads => _setSpreads(!_spreads),
          _ReaderToggle.doubleTapZoom => _setDoubleTapZoom(!widget.store.doubleTapZoom),
          _ReaderToggle.leftHanded => _setLeftHanded(!widget.store.leftHanded),
          _ReaderToggle.cover => _useAsCover(),
          _ => null,
        },
        itemBuilder: (_) => [
          for (final m in ReadingMode.values)
            PopupMenuItem(
              value: m,
              child: Row(children: [Icon(_modeIcon(m)), const SizedBox(width: 12), Text(m.label)]),
            ),
          // Page options only apply to the paged modes.
          if (!_vertical) ...[
            const PopupMenuDivider(),
            for (final f in PageFit.values)
              CheckedPopupMenuItem(
                value: f,
                checked: f == _fit,
                enabled: !_spreadShown, // spreads always fit the screen
                child: Text(f.label),
              ),
            CheckedPopupMenuItem(
              value: _ReaderToggle.spreads,
              checked: _spreads,
              child: const Text('Two-page spreads (wide or unfolded)'),
            ),
            CheckedPopupMenuItem(
              value: _ReaderToggle.doubleTapZoom,
              checked: widget.store.doubleTapZoom,
              child: const Text('Double-tap to zoom'),
            ),
          ],
          const PopupMenuDivider(),
          CheckedPopupMenuItem(
            value: _ReaderToggle.leftHanded,
            checked: widget.store.leftHanded,
            child: const Text('Left-handed controls'),
          ),
          const PopupMenuItem(
            value: _ReaderToggle.cover,
            child: Row(
              children: [
                Icon(Icons.image_outlined),
                SizedBox(width: 12),
                Flexible(child: Text('Use this page as cover')),
              ],
            ),
          ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_modeIcon(_mode), color: readerInk),
              const SizedBox(width: 6),
              Text(_mode.label, style: const TextStyle(color: readerInk)),
            ],
          ),
        ),
      );
}

/// One page in vertical mode: full width, natural height.
class _VerticalPage extends StatefulWidget {
  const _VerticalPage({
    super.key,
    required this.index,
    required this.bytes,
    required this.width,
    required this.decodeWidth,
    required this.aspect,
    required this.onAspect,
    required this.onBuilt,
    required this.onDisposed,
  });

  final int index;
  final _PageBytes bytes;
  final double width;
  final int decodeWidth;

  /// Known height/width from an earlier layout, if any.
  final double? aspect;
  final ValueChanged<double> onAspect;
  final ValueChanged<BuildContext> onBuilt;
  final ValueChanged<BuildContext> onDisposed;

  @override
  State<_VerticalPage> createState() => _VerticalPageState();
}

class _VerticalPageState extends State<_VerticalPage> {
  @override
  void dispose() {
    widget.onDisposed(context);
    super.dispose();
  }

  Widget _placeholder({Widget? child}) => SizedBox(
        width: widget.width,
        // Typical manga page shape until the real size is known.
        height: widget.width * (widget.aspect ?? 1.42),
        child: Center(child: child ?? const CircularProgressIndicator()),
      );

  @override
  Widget build(BuildContext context) {
    widget.onBuilt(context);
    return Center(
      child: FutureBuilder<Uint8List>(
        future: widget.bytes.future,
        initialData: widget.bytes.data,
        builder: (context, snap) {
          if (snap.hasError) {
            return _placeholder(
              child: Text('Could not load page ${widget.index + 1}', style: const TextStyle(color: readerInkSoft)),
            );
          }
          if (!snap.hasData) return _placeholder();
          return Image(
            image: _widthImage(snap.data!, widget.decodeWidth),
            width: widget.width,
            fit: BoxFit.fitWidth,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            frameBuilder: (context, child, frame, wasSync) {
              if (frame == null && !wasSync) return _placeholder();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final size = mounted ? context.size : null;
                if (size != null && size.width > 0) widget.onAspect(size.height / size.width);
              });
              return child;
            },
          );
        },
      ),
    );
  }
}

/// One page, or a two-page spread, fitted to the screen; pinch to zoom.
class _ZoomablePage extends StatefulWidget {
  const _ZoomablePage({super.key, required this.bytes, required this.maxDecodeSize, required this.onZoomChanged});

  /// The page, or a spread's two pages in left-to-right screen order.
  final List<_PageBytes> bytes;

  /// Largest decode size for each page.
  final Size maxDecodeSize;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomablePage> createState() => _ZoomablePageState();
}

class _ZoomablePageState extends State<_ZoomablePage> with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final AnimationController _zoomAnimation = AnimationController(vsync: this, duration: const Duration(milliseconds: 220))
    ..addListener(() => _transform.value = _zoomTween!.evaluate(CurvedAnimation(parent: _zoomAnimation, curve: Curves.easeOut)));
  Matrix4Tween? _zoomTween;

  static const _doubleTapScale = 2.5;

  /// Zooms in on [at] (in the page's coordinates), or back out if zoomed.
  void toggleZoom(Offset at) {
    final zoomedIn = _transform.value.getMaxScaleOnAxis() > 1.01;
    final Matrix4 target = zoomedIn
        ? Matrix4.identity()
        // Scale around the tapped point: it stays under the finger.
        : (Matrix4.identity()
          ..translateByDouble(-at.dx * (_doubleTapScale - 1), -at.dy * (_doubleTapScale - 1), 0, 1)
          ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1, 1));
    _zoomTween = Matrix4Tween(begin: _transform.value.clone(), end: target);
    _zoomAnimation.forward(from: 0);
    widget.onZoomChanged(!zoomedIn);
  }
  late Future<List<Uint8List>> _all = _loadAll();

  Future<List<Uint8List>> _loadAll() => Future.wait([for (final b in widget.bytes) b.future]);

  /// The pages if they are all read already, to draw them right away.
  List<Uint8List>? get _ready {
    final data = [for (final b in widget.bytes) ?b.data];
    return data.length == widget.bytes.length ? data : null;
  }

  @override
  void didUpdateWidget(_ZoomablePage old) {
    super.didUpdateWidget(old);
    if (!_sameBytes(old.bytes, widget.bytes)) _all = _loadAll();
  }

  static bool _sameBytes(List<_PageBytes> a, List<_PageBytes> b) =>
      a.length == b.length && [for (var i = 0; i < a.length; i++) identical(a[i], b[i])].every((x) => x);

  @override
  void dispose() {
    _zoomAnimation.dispose();
    _transform.dispose();
    super.dispose();
  }

  Widget _image(Uint8List bytes, Alignment alignment) => Image(
        image: _fittedImage(bytes, widget.maxDecodeSize),
        fit: BoxFit.contain,
        alignment: alignment,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
      );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Uint8List>>(
      future: _all,
      initialData: _ready,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(child: Text('Could not load page\n${snap.error}', textAlign: TextAlign.center, style: const TextStyle(color: readerInkSoft)));
        }
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final images = snap.data!;
        return InteractiveViewer(
          transformationController: _transform,
          minScale: 1,
          maxScale: 5,
          onInteractionEnd: (_) => widget.onZoomChanged(_transform.value.getMaxScaleOnAxis() > 1.01),
          child: SizedBox.expand(
            child: images.length == 1
                ? _image(images.single, Alignment.center)
                // A spread: the two pages meet in the middle.
                : Row(
                    children: [
                      Expanded(child: _image(images[0], Alignment.centerRight)),
                      Expanded(child: _image(images[1], Alignment.centerLeft)),
                    ],
                  ),
          ),
        );

      },
    );
  }
}

/// Fit width: the page as wide as the screen, scrolled down when it is taller.
class _FitWidthPage extends StatefulWidget {
  const _FitWidthPage({
    super.key,
    required this.bytes,
    required this.width,
    required this.decodeWidth,
    required this.onScroll,
  });
  final _PageBytes bytes;
  final double width;
  final int decodeWidth;

  /// Gets this page's scroll controller when it is built and null when it
  /// goes, so the reader can scroll it from taps and keys.
  final void Function(ScrollController?) onScroll;

  @override
  State<_FitWidthPage> createState() => _FitWidthPageState();
}

class _FitWidthPageState extends State<_FitWidthPage> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.onScroll(_scroll);
  }

  @override
  void dispose() {
    widget.onScroll(null);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: widget.bytes.future,
      initialData: widget.bytes.data,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(child: Text('Could not load page\n${snap.error}', textAlign: TextAlign.center, style: const TextStyle(color: readerInkSoft)));
        }
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        return SingleChildScrollView(
          controller: _scroll,
          child: Image(
            image: _widthImage(snap.data!, widget.decodeWidth),
            width: widget.width,
            fit: BoxFit.fitWidth,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
          ),
        );
      },
    );
  }
}
