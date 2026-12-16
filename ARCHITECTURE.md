# Architecture map

A local CBZ manga reader (Flutter) for Android, aimed at the Hiby M500 DAP, with a Windows desktop build for debugging. A companion Node tool (`tools/cbz-ripper`) downloads chapters as CBZ files into the library layout the app reads.

```
manga reader app/
├── app/                      Flutter app (package: manga_reader)
│   ├── lib/
│   │   ├── main.dart         startup: window manager, AppStore, chapter cache dir
│   │   ├── theme.dart        day/dusk colours, title font, reader control colours
│   │   ├── library/          data + I/O, no widgets (except Arc colours)
│   │   ├── screens/          UI, one file per screen/dialog
│   │   ├── widgets/          shared UI pieces (covers, bookshelf, ScrollToTop, Coast header, Seaside backdrop)
│   │   └── util/             isolate helper, natural sort
│   ├── test/                 unit + widget tests (flutter test)
│   ├── android/              Gradle/Kotlin shell (MainActivity is empty)
│   └── windows/              generated desktop runner
├── tools/cbz-ripper/         Node 22 local web server: links → CBZ files
│   └── downloads/            default output = the desktop debug library
├── manga-dap-app-proposal.txt  original concept / goals
└── .vscode/launch.json       Windows (LIBRARY_DIR=ripper downloads) and Android configs
```

## Layers

```
               ┌──────────────────────────── screens/ ────────────────────────────┐
               │ LibraryScreen ─▶ SeriesScreen ─▶ ReaderScreen                    │
               │       │               ├─▶ ArcsScreen (+ import dialog)           │
               │       │               └─▶ new_chapters_dialog (checkForNewChapters)
               └───────┼───────────────┼──────────────────────────────────────────┘
                       ▼               ▼
  library/  library.dart   cbz.dart        store.dart      arcs.dart   ripper.dart
            (scan disk)    (zip/pages/     (AppStore:      (Arc model, (HTTP client
                           chapter cache)  prefs)          text import) to cbz-ripper)
                                             ▲
                           backup.dart ──────┤  auto_backup.dart   storage_access.dart
                           (encode/decode,   │  (folder backups)   (Android permissions)
                           path relativize)  │
  util/     background.dart (runInBackground)   natural_sort.dart (compareNatural)
```

Screens receive the single `AppStore` instance through constructors (no state-management package, no DI). State lives in `StatefulWidget`s; persistence goes straight to `AppStore`.

## Data model

| Type | File | What it is |
|---|---|---|
| `Series` | [library.dart](app/lib/library/library.dart) | A folder of CBZs, or one loose CBZ. `path` is the stable key for per-series prefs. |
| `CbzInfo` | [cbz.dart](app/lib/library/cbz.dart) | One readable chapter. Usually a whole CBZ; a combined CBZ yields several. `key` = file path, or `path#group` for a chapter inside a combined file. **Progress is keyed by `key`, not `path`.** |
| `PageEntry` | cbz.dart | A page's offset/size/method in the zip's central directory, so a page is read with one seek. |
| `Arc` | [arcs.dart](app/lib/library/arcs.dart) | Named chapter range (`startKey`..`endKey`), colour index. |
| `SeriesSource` | [ripper.dart](app/lib/library/ripper.dart) | `<series>/.source.json` — the link a series was downloaded from; shared with cbz-ripper. |
| `ReadingMode`, `PageFit`, `LibraryFilter`, `LibrarySort` | [store.dart](app/lib/library/store.dart) | Enums persisted by `.name`. |

### Library layout on disk

```
<library>/<Series>/<Series> - c0001.cbz     one series, one CBZ per chapter
<library>/<Series>/.source.json             optional, from cbz-ripper
<library>/<Oneshot>.cbz                     one-file series
```

Combined CBZs are split by `_splitChapters`: several folders → one chapter per folder; `NNNN_page` names → one per prefix; otherwise one chapter.

Chapter numbers: ComicInfo.xml `<Number>`, else the `c0012` / `ch 12` suffix of the file name (`chapterNumber`).

## Persistence (`AppStore`, SharedPreferences)

All state is flat keys in SharedPreferences (Windows: `%APPDATA%\dev.mangareader\manga_reader\shared_preferences.json`).

| Key pattern | Meaning |
|---|---|
| `page:<chapterKey>`, `pages:<chapterKey>` | saved page / page count (finished = page ≥ count-1) |
| `read:<seriesPath>` | bulk "marked read" list (one write for many chapters) |
| `last:<seriesPath>`, `readAt:<seriesPath>` | last chapter opened, when |
| `seen:<seriesPath>` | chapter count when last opened → "new chapters" badge |
| `mode:`, `fit:`, `spread:` + seriesPath | per-series reader options |
| `cover:<seriesPath>` | page picked as the cover: [CBZ path, entry name]. Absent = default |
| `bookmarks:`, `arcs:` + seriesPath | bookmarks (string list), arcs (JSON) |
| global: `readingMode`, `chaptersNewestFirst`, `chapterGrid`, `showArcs`, `keepScreenOn`, `doubleTapZoom`, `leftHanded` (thumb controls on the left), `libraryFilter`, `librarySort`, `libraryShelf` (bookshelf instead of cover grid), `appearance` (system/day/dusk) | settings |
| device-only (`_deviceKeys`, excluded from backups): `libraryPath`, `autoBackupDir`, `lastAutoBackup`, `ripperUrl` | |

**Adding a new path-keyed pref:** add its prefix to `_pathKeyPrefixes` in [backup.dart](app/lib/library/backup.dart) (and to `_mapValue` if the *value* holds paths), or backups won't move between devices.

### Backups

- [backup.dart](app/lib/library/backup.dart): `encodeBackup`/`decodeBackup`. Paths under the library root become `{library}/A/B.cbz#group`, and are rebuilt with the restoring device's separator. Format `manga_reader-backup`, version 1.
- [auto_backup.dart](app/lib/library/auto_backup.dart): writes `manga-reader-backup.json` (atomic temp + rename) plus a dated daily copy, keeps 7. Triggered from LibraryScreen; skips if nothing changed and less than a day old.

## I/O and performance paths

- **Library scan**: `scanLibrary` → `scanLibrarySync` in a background isolate. Natural sort everywhere (`compareNatural`).
- **Chapter lists**: `loadChapters(paths, cacheKey: series.path)` reads central directories in up to 4 isolates (`_readParallel`). Results are cached as JSON in `<appSupport>/chapters/<fnv1a(seriesPath)>.json`, validated per file by `mtime:size`. Bump `_cacheVersion` when `CbzInfo`/`PageEntry` JSON or `readCbzChapters` output changes. `chapterCacheDir` is null in tests (no cache).
- **Pages**: `loadPage` reads the local header at `PageEntry.offset` directly for stored/deflate entries, inflates in an isolate; falls back to `readCbzEntry` (full archive parse) otherwise. `loadPageSizes` reads image headers (JPEG/PNG/GIF/WebP) for spread layout. ReaderScreen memoizes page bytes in `_pages`; in the paged modes `_decodeAhead` also decodes the neighbouring pages (and the next chapter's first) into Flutter's image cache, so a page turn never shows black. It must request the same `ImageProvider` as the page widgets (`_fittedImage`/`_widthImage`).
- **Covers**: `AppStore.coverOf` says which page (`CoverRef`: the picked one, else the default), `loadCover` reads it (the default is the first page that isn't blank, judged by bytes per pixel), cached per session in `CoverCache` ([cover.dart](app/lib/widgets/cover.dart)), which also works out each cover's two main colours (`coverColors`) and where the drawing starts on a page with a blank top (`coverFocus`) for the bookshelf.
- **`runInBackground`** ([background.dart](app/lib/util/background.dart)): `Isolate.run`, but in debug mode falls back to the main isolate if the isolate doesn't start within 1 s (VS Code debugger leaves isolates spawned during attach paused). Always use it instead of `Isolate.run`.

## Screens

| Screen | File | Role |
|---|---|---|
| LibraryScreen | [library_screen.dart](app/lib/screens/library_screen.dart) | Grid of series + covers or a bookshelf (button in the search bar), search, filter/sort, "continue reading" row, new-chapter badges, folder picker, backup/restore/auto-backup menu, storage permission prompt. |
| SeriesScreen | [series_screen.dart](app/lib/screens/series_screen.dart) | Chapter list or grid, read state, bookmarks, arcs highlighting, mark read/unread (single, up-to, from), go-to-chapter, Continue (the next chapter once the last one opened was read to the end). Fixed row heights so it opens scrolled to the current chapter. |
| ReaderScreen | [reader_screen.dart](app/lib/screens/reader_screen.dart) | RTL / LTR paged (`_ZoomablePage`, `_FitWidthPage`, two-page spreads via `spreadLayout`, shown when `fitsSpread`: landscape or an unfolded foldable) and vertical webtoon (`_VerticalPage`, pull-to-next-chapter). Flows across chapter boundaries by tap, key or swipe. All controls sit in one bottom panel (mirrored when left-handed). Saves progress, wakelock, immersive mode, F11 fullscreen on desktop. |
| ArcsScreen | [arcs_screen.dart](app/lib/screens/arcs_screen.dart) | Create/edit/delete arcs; paste-import via `parseArcText` / `resolveArcLine`. |
| CoverPickerScreen | [cover_picker_screen.dart](app/lib/screens/cover_picker_screen.dart) | Pick a cover from the pages of any chapter, or go back to the default. Opened from a pulled-out book and the Series menu; the reader's menu sets the current page directly. |
| New chapters dialog | [new_chapters_dialog.dart](app/lib/screens/new_chapters_dialog.dart) | Reads/asks for `SeriesSource`, calls cbz-ripper `inspect`, diffs by chapter number (`newRemoteChapters`), downloads with SSE progress, then the series is re-scanned (`rescanSeries`). |

The Library view and the Series chapter list are wrapped in `ScrollToTop` ([scroll_to_top.dart](app/lib/widgets/scroll_to_top.dart)). It shows a small "Back to top" button once the view is scrolled down more than one screen. On the Series screen the button sits above the Continue button.

### Bookshelf

The library's other view. [bookshelf.dart](app/lib/widgets/bookshelf.dart) stands the titles on shelves spine out: `packShelves` fills the rows, thickness follows the chapter count (`spineWidth`), and each spine (`BookSpine`) carries a piece of the cover, cloth and trim in the cover's colours (`clothColor`, `clothAccent` in theme.dart) and one of three `BindingStyle`s picked by title. Tapping a spine pushes `PulledBookRoute` ([pulled_book.dart](app/lib/widgets/pulled_book.dart)), a see-through route whose own transition is the pull-out: the `Book` box starts exactly over the spine, flies to the middle and turns to its cover. The spine's place stays empty until the route is gone. The route asks for the place again on every frame, because the order may change while the book is out. Coming back from the series puts the book away by itself.

### Look

Inspired by the manga *Yokohama Kaidashi Kikou*: paper and sea green by day, dark sea and lamplight at dusk. All colours come from the two schemes in [theme.dart](app/lib/theme.dart); screens use `colorScheme` roles, never their own colours. `tertiary` (amber) is kept for what should catch the eye: new badges and bookmarks. The reader always uses the dusk theme, with plain black around the pages so nothing tints the artwork. `Coast` ([coast.dart](app/lib/widgets/coast.dart)) paints the library header. `Seaside` ([seaside.dart](app/lib/widgets/seaside.dart)) puts a picture (`assets/seaside.jpg`, its paper lifted to pure white so it tints to the page colour) behind the library and chapter lists. The Android launch colour (`res/values*/colors.xml`) repeats the `surface` colours, so change them together. The app icon is a picture: `mipmap-*/ic_launcher_foreground.png` fills the adaptive icon (Android 8+), `ic_launcher.png` is the ready-cut one for Android 7, and `windows/runner/resources/app_icon.ico` is the desktop one.

### Input

Touch: sideways swipes and side taps turn pages; the middle tap or a swipe down shows the controls, a swipe up hides them. On fitted pages the swipe is read from raw pointers (`Listener`, outside the gesture arena, one finger only, not while zoomed); in scrolling views (vertical mode, fit-width pages) a touch drag scrolling back shows them and scrolling on hides them (`_trackUiDrag`). The `leftHanded` setting (reader menu or library More menu) mirrors the reader buttons and puts Continue / New arc and Back to top on the left.

Key handling is in ReaderScreen (Flutter `KeyEvent`s, no platform channel): arrows, PageUp/Down, Space, Enter, Esc, F11, `mediaTrackNext/Previous`, `mediaPlayPause`, and on Android volume up/down. The proposal's MediaSession-based Kotlin channel (to claim media keys only while reading) is **not implemented**: [MainActivity.kt](app/android/app/src/main/kotlin/dev/mangareader/manga_reader/MainActivity.kt) is empty.

## cbz-ripper integration

`tools/cbz-ripper` is a dependency-free Node ≥22.2 server bound to `127.0.0.1:4317` (`node server.js`). The app talks to it via `RipperClient`:

| Endpoint | Use |
|---|---|
| `POST /api/inspect {urls, lang}` | list a series' chapters |
| `POST /api/download {seriesTitle, chapters, mode:'per-chapter', rtl, source}` | start a job → `jobId` |
| `GET /api/jobs/<id>/events` | SSE progress: `chapter`, `pages`, `log`, `done`, `error` (see `lib/jobs.js`) |

Ripper output naming (`Series - c0012.5.cbz`, ComicInfo.xml with `Manga=YesAndRightToLeft`) is what the app's scanner and number parser expect. Site adapters live in `tools/cbz-ripper/lib/sources/` (`generic`, `mangadex`, `mangadot`, `pagedata`). For the app's download feature to land files in the library, run the server with `CBZ_OUT=<library folder>`.

## Platform notes

- Android: `MANAGE_EXTERNAL_STORAGE` on API 30+, `READ_EXTERNAL_STORAGE` below (`ensureStorageAccess`). Default library `/storage/emulated/0/Manga`. compileSdk ≥ 37 (permission_handler); `kotlin.incremental=false` in gradle.properties.
- Windows: default library `%USERPROFILE%\Manga`, overridable with `--dart-define=LIBRARY_DIR=...`. `window_manager` for fullscreen.

## Tests

| File | Covers |
|---|---|
| [library_test.dart](app/test/library_test.dart) | natural sort, scanning, CBZ parsing, direct page reads, chapter cache, combined-CBZ splitting, bookmarks, arcs |
| [features_test.dart](app/test/features_test.dart) | chapter numbers, arc text import, backup round-trips, store bulk read, spreads, image sizes, `newRemoteChapters` |
| [integrations_test.dart](app/test/integrations_test.dart) | page sizes, auto backups, `RipperClient` against a fake server, `.source.json` |
| [background_test.dart](app/test/background_test.dart) | `runInBackground` fallback behaviour |
| [app_flow_test.dart](app/test/app_flow_test.dart) | widget flows library → series → reader, modes, arcs, filters, spreads, zoom. Builds real CBZs in a temp dir; `settle()` pumps through real async work. |
