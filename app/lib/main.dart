import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'library/cbz.dart';
import 'library/store.dart';
import 'screens/library_screen.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    await windowManager.ensureInitialized(); // for F11 full screen in the reader
  }
  final store = await AppStore.load();
  try {
    chapterCacheDir = p.join((await getApplicationSupportDirectory()).path, 'chapters');
  } catch (_) {
    // No app folder: chapter lists are read from the files each time.
  }
  runApp(MangaReaderApp(store: store));
}

class MangaReaderApp extends StatelessWidget {
  const MangaReaderApp({super.key, required this.store});
  final AppStore store;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: store.appearance,
      builder: (context, appearance, home) => MaterialApp(
        title: 'Manga Reader',
        debugShowCheckedModeBanner: false,
        theme: dayTheme,
        darkTheme: duskTheme,
        themeMode: switch (appearance) {
          Appearance.system => ThemeMode.system,
          Appearance.day => ThemeMode.light,
          Appearance.dusk => ThemeMode.dark,
        },
        home: home,
      ),
      child: LibraryScreen(store: store),
    );
  }
}
