# CLAUDE.md

Local CBZ manga reader in Flutter for Android (target device: Hiby M500 DAP), debuggable on Windows desktop, plus `tools/cbz-ripper`, a Node tool that downloads chapters as CBZ files.

**Read [ARCHITECTURE.md](ARCHITECTURE.md) first.** It maps the modules, data model, pref keys, caches and the ripper API. Keep it up to date when you add a screen, a module, a pref key or an endpoint.

## Commands

The Flutter SDK is at `D:\dev\flutter` and is **not on PATH**. Run commands from `app/`:

```
/d/dev/flutter/bin/flutter test                       # all tests
/d/dev/flutter/bin/flutter test test/library_test.dart
/d/dev/flutter/bin/flutter analyze
/d/dev/flutter/bin/flutter run -d windows --dart-define=LIBRARY_DIR="<repo>/tools/cbz-ripper/downloads"
/d/dev/flutter/bin/flutter build apk --debug
```

Without `LIBRARY_DIR`, the Windows build looks in `%USERPROFILE%\Manga`, which doesn't exist here, so it shows "Folder not found".

cbz-ripper: `cd tools/cbz-ripper && node server.js` (Node ≥ 22.2, no npm install, port 4317).

## Code rules

- Import `package:material_ui/material_ui.dart`, **never** `package:flutter/material.dart` (Flutter 3.47+ moved Material).
- `library/` holds the data and I/O code with no widgets. `screens/` holds the UI. Screens get the one `AppStore` through constructors. There is no state-management package, so don't add one without asking.
- Run heavy or sync file work through `runInBackground` (util/background.dart), not `Isolate.run` directly. It works around the VS Code debugger leaving isolates paused.
- Sort names with `compareNatural`, never plain `compareTo`.
- Key progress by `CbzInfo.key` (path, or `path#group` for a chapter inside a combined CBZ), not by `CbzInfo.path`.
- A new pref key that embeds a series or chapter path must also go into `_pathKeyPrefixes` in `library/backup.dart` (and `_mapValue` if its value holds paths). Device-specific settings go in `_deviceKeys` in `store.dart`.
- If you change `CbzInfo`/`PageEntry` JSON or what `readCbzChapters` returns, bump `_cacheVersion` in `cbz.dart`.
- Bulk read/unread changes use `markReadMany`/`markUnreadMany`, which make one prefs write. On Windows every prefs write rewrites the whole file.
- Write files atomically (temp file + rename), as auto_backup and the chapter cache already do.
- Comment style: short `///` doc comments in plain sentences that explain *why*. Match the existing tone.

## Tests

- Add or update tests with each change. Unit logic goes in `features_test.dart`/`library_test.dart`, UI flows in `app_flow_test.dart`.
- Widget tests build real CBZs in a temp dir (`writeChapter`) and use `settle(tester)` to let isolates and file reads finish. A plain `pumpAndSettle` is not enough.
- Tests use `SharedPreferences.setMockInitialValues`. `chapterCacheDir` stays null in tests unless a test sets it.

## Running the app yourself

- App prefs on Windows: `%APPDATA%\dev.mangareader\manga_reader\shared_preferences.json`. Only edit this file while the app is not running, because the app overwrites it.
- When you stop an app you launched, kill only that PID, never every `manga_reader.exe`.

## Status vs. proposal

[manga-dap-app-proposal.txt](manga-dap-app-proposal.txt) is the original concept. Media and volume keys already turn pages through Flutter key events. The MediaSession platform channel, which would claim the media keys only while reading and hand them back to the music player afterwards, is **not built yet**: `MainActivity.kt` is empty. CBR files are not supported. Only `.cbz` and `.zip` are.
