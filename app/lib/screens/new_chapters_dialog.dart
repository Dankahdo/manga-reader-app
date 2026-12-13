import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../library/cbz.dart';
import '../library/library.dart';
import '../library/ripper.dart';
import '../library/store.dart';

/// Asks cbz-ripper for a series' chapters and downloads the ones not on disk.
/// Returns true when new chapters were saved.
Future<bool> checkForNewChapters(
  BuildContext context, {
  required Series series,
  required List<CbzInfo> chapters,
  required AppStore store,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _NewChaptersDialog(series: series, chapters: chapters, store: store),
  );
  return saved ?? false;
}

enum _Stage { link, checking, found, downloading, done, failed }

class _NewChaptersDialog extends StatefulWidget {
  const _NewChaptersDialog({required this.series, required this.chapters, required this.store});
  final Series series;
  final List<CbzInfo> chapters;
  final AppStore store;

  @override
  State<_NewChaptersDialog> createState() => _NewChaptersDialogState();
}

class _NewChaptersDialogState extends State<_NewChaptersDialog> {
  late final _link = TextEditingController(text: _source?.url ?? '');
  late final _lang = TextEditingController(text: _source?.lang ?? 'en');
  late final _address = TextEditingController(text: widget.store.ripperUrl);

  SeriesSource? _source;
  _Stage _stage = _Stage.link;
  String? _message;
  List<Map<String, dynamic>> _new = const [];
  double? _latest;
  RipperClient? _client;
  StreamSubscription<RipperEvent>? _job;

  // Download progress.
  int _chapter = 0, _total = 0, _pagesDone = 0, _pagesOf = 0;
  int _saved = 0, _failed = 0;
  String? _otherFolder;

  @override
  void initState() {
    super.initState();
    _source = SeriesSource.read(widget.series.path);
    if (_source != null) _check();
  }

  @override
  void dispose() {
    _job?.cancel();
    _client?.close();
    _link.dispose();
    _lang.dispose();
    _address.dispose();
    super.dispose();
  }

  RipperClient _newClient() {
    _client?.close();
    return _client = RipperClient(widget.store.ripperUrl);
  }

  Future<void> _useLink() async {
    final url = _link.text.trim();
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
      setState(() => _message = 'Paste the series page link (http… or https…).');
      return;
    }
    final address = _address.text.trim();
    if (address.isNotEmpty && address != widget.store.ripperUrl) await widget.store.setRipperUrl(address);
    _source = SeriesSource(url: url, lang: _lang.text.trim().isEmpty ? 'en' : _lang.text.trim(), rtl: _source?.rtl ?? true);
    try {
      _source!.write(widget.series.path);
    } catch (_) {
      // Not saved for next time; checking still works.
    }
    await _check();
  }

  Future<void> _check() async {
    setState(() {
      _stage = _Stage.checking;
      _message = null;
    });
    try {
      final remote = await _newClient().inspect(_source!);
      final have = <double>{
        for (final c in widget.chapters) ?chapterNumber(c),
        for (final path in widget.series.chapterPaths) ?chapterNumberFromFile(path),
      };
      final numbers = remote.chapters.map(remoteChapterNumber).nonNulls;
      if (!mounted) return;
      setState(() {
        _new = newRemoteChapters(remote.chapters, have);
        _latest = numbers.isEmpty ? null : numbers.reduce((a, b) => a > b ? a : b);
        _stage = _Stage.found;
      });
    } catch (e) {
      if (mounted) _fail(e);
    }
  }

  void _download() {
    setState(() {
      _stage = _Stage.downloading;
      _total = _new.length;
    });
    final events = _newClient().download(seriesTitle: widget.series.name, chapters: _new, source: _source!);
    _job = events.listen(
      (e) {
        if (!mounted) return;
        setState(() {
          switch (e) {
            case RipperChapterStarted(:final index, :final total):
              _chapter = index;
              _total = total;
              _pagesDone = _pagesOf = 0;
            case RipperPages(:final done, :final of):
              _pagesDone = done;
              _pagesOf = of;
            case RipperDone(:final folder, :final ok, :final failed):
              _saved = ok;
              _failed = failed;
              if (!p.equals(p.normalize(folder), p.normalize(widget.series.path))) _otherFolder = folder;
              _stage = _Stage.done;
            case RipperError(:final message):
              _fail(message);
            case RipperLog():
              break;
          }
        });
      },
      onError: (Object e) {
        if (mounted) _fail(e);
      },
    );
  }

  void _fail(Object error) => setState(() {
        _stage = _Stage.failed;
        _message = error is SocketException ? 'Lost the connection to cbz-ripper.' : '$error';
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final saved = _stage == _Stage.done && _saved > 0;
    return AlertDialog(
      title: const Text('New chapters'),
      content: SizedBox(width: 420, child: _content(theme)),
      actions: [
        if (_stage == _Stage.found || _stage == _Stage.failed)
          TextButton(
            onPressed: () => setState(() {
              _stage = _Stage.link;
              _message = null;
            }),
            child: const Text('Change link'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context, saved),
          child: Text(_stage == _Stage.done ? 'Close' : 'Cancel'),
        ),
        switch (_stage) {
          _Stage.link => FilledButton(onPressed: _useLink, child: const Text('Check')),
          _Stage.found when _new.isNotEmpty =>
            FilledButton(onPressed: _download, child: Text('Download ${_new.length}')),
          _Stage.failed => FilledButton(onPressed: _source == null ? _useLink : _check, child: const Text('Retry')),
          _ => const SizedBox.shrink(),
        },
      ],
    );
  }

  Widget _content(ThemeData theme) {
    switch (_stage) {
      case _Stage.link:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Paste the link to this series on the site it came from. cbz-ripper must be running.'),
            const SizedBox(height: 12),
            TextField(
              controller: _link,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Series link', border: OutlineInputBorder()),
              onSubmitted: (_) => _useLink(),
            ),
            const SizedBox(height: 12),
            Row(children: [
              SizedBox(
                width: 90,
                child: TextField(
                  controller: _lang,
                  decoration: const InputDecoration(labelText: 'Language', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _address,
                  decoration: const InputDecoration(labelText: 'cbz-ripper address', border: OutlineInputBorder()),
                ),
              ),
            ]),
            if (_message != null) ...[
              const SizedBox(height: 8),
              Text(_message!, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        );
      case _Stage.checking:
        return Row(children: [
          const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(width: 16),
          Expanded(child: Text('Looking for chapters…\n${_source!.url}', maxLines: 3, overflow: TextOverflow.ellipsis)),
        ]);
      case _Stage.found:
        if (_new.isEmpty) {
          return Text(_latest == null
              ? "Up to date: the site lists no numbered chapters you don't have."
              : 'Up to date. The newest chapter on the site is ${formatChapterNumber(_latest!)}.');
        }
        final first = remoteChapterNumber(_new.first)!, last = remoteChapterNumber(_new.last)!;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _new.length == 1
                  ? '1 new chapter: ${formatChapterNumber(first)}'
                  : '${_new.length} new chapters: ${formatChapterNumber(first)}–${formatChapterNumber(last)}',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final c in _new)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text('${c['title'] ?? formatChapterNumber(remoteChapterNumber(c)!)}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                ],
              ),
            ),
          ],
        );
      case _Stage.downloading:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Chapter ${_chapter + 1} of $_total'),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: _total == 0 ? null : (_chapter + (_pagesOf == 0 ? 0 : _pagesDone / _pagesOf)) / _total),
            const SizedBox(height: 8),
            Text(_pagesOf == 0 ? 'Finding pages…' : 'Page $_pagesDone of $_pagesOf', style: theme.textTheme.bodySmall),
          ],
        );
      case _Stage.done:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_saved == 1 ? 'Saved 1 chapter.' : 'Saved $_saved chapters.'),
            if (_failed > 0) ...[
              const SizedBox(height: 8),
              Text('$_failed failed. Open cbz-ripper to see why and retry.', style: TextStyle(color: theme.colorScheme.error)),
            ],
            if (_otherFolder != null) ...[
              const SizedBox(height: 8),
              Text(
                "cbz-ripper saved them to $_otherFolder, which isn't this library's folder. "
                'Start it with CBZ_OUT set to your library folder.',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
          ],
        );
      case _Stage.failed:
        return Text(_message ?? 'Something went wrong.', style: TextStyle(color: theme.colorScheme.error));
    }
  }
}
