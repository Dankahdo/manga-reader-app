# Manga Reader (Flutter)

A barebones CBZ reader for Android (target: Hiby M500), runnable on the Windows desktop for debugging.

## Screens

- **Library**: a grid of titles with covers (the first page of each title's first chapter), plus a search box. The folder button changes the library folder.
- **Series**: the chapter list, with titles from `ComicInfo.xml` and read / in-progress / unread marks. The **Continue** button resumes the last chapter.
- **Reader**: three reading modes, picked from the menu in the top bar and saved per series. A new series starts with the mode you picked last.
  - **Right to left** and **Left to right** (paged): tap the left or right third of the screen to turn the page; in right-to-left mode, left means forward. Swipe to turn pages, or pinch to zoom. Swiping is locked while you're zoomed in.
  - **Vertical scroll** (webtoon style): pages flow in one continuous scroll. Tap the top or bottom third to move a screen up or down. Each chapter starts and ends with a link to the previous or next chapter. On a touch screen, keep pulling up at the end of a chapter: a circle fills, and when it's full the next chapter opens. Let go early to cancel. Pinch zoom isn't available in this mode yet.
  - Tap the middle to show the controls: page slider, previous/next chapter buttons, and the reading-mode menu.
  - Reaching the end of a chapter flows into the next one.
  - The keyboard works too: arrow keys, PageUp/PageDown, Space, Enter, Esc, and the media next/previous/play keys.

The library layout matches what `tools/cbz-ripper` writes:

```
<library>/<Series>/<Series> - c0001.cbz
<library>/<Oneshot>.cbz
```

The default library folder is `/storage/emulated/0/Manga` on Android and `%USERPROFILE%\Manga` on Windows. On Windows, `--dart-define=LIBRARY_DIR=...` overrides it.

## Run / debug

The Flutter SDK lives in `D:\dev\flutter`. Add `D:\dev\flutter\bin` to PATH, or set the VS Code Flutter extension's SDK path to it.

| Target | Needs | How |
|---|---|---|
| Windows desktop | Visual Studio 2022 with the "Desktop development with C++" workload, plus Windows Developer Mode (`start ms-settings:developers`) | VS Code: **Run and Debug → "Reader: Windows desktop (ripper downloads)"**. This reads straight from `tools/cbz-ripper/downloads`. |
| Android | Android SDK (Android Studio, or the command-line tools) | Plug in the device with USB debugging on, then **"Reader: Android device / emulator"**. Or build an APK with `flutter build apk`. |

Hot reload works on both targets.

## Tests

```
flutter test
```

`test/library_test.dart` covers sorting, folder scanning, and CBZ/ComicInfo parsing. `test/app_flow_test.dart` drives the UI from library to series to reader, including the jump into the next chapter.

## Notes

- Flutter 3.47+ moved Material into the `material_ui` package. Import `package:material_ui/material_ui.dart`, not `package:flutter/material.dart`.
- Android 11+ asks for "All files access", because that's the only way to read `.cbz` files anywhere on shared storage.
- The default Android minSdk is 24 (Android 7.0).
