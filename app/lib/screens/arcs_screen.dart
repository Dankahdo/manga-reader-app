import 'package:material_ui/material_ui.dart';

import '../library/arcs.dart';
import '../library/cbz.dart';
import '../library/library.dart';
import '../library/store.dart';

/// Make, change and delete a series' arcs. Every change is saved right away.
class ArcsScreen extends StatefulWidget {
  const ArcsScreen({super.key, required this.series, required this.chapters, required this.store});
  final Series series;
  final List<CbzInfo> chapters;
  final AppStore store;

  @override
  State<ArcsScreen> createState() => _ArcsScreenState();
}

class _ArcsScreenState extends State<ArcsScreen> {
  late List<Arc> _arcs = widget.store.arcs(widget.series.path);

  List<CbzInfo> get _chapters => widget.chapters;

  /// Also called from a snack bar's Undo, which can outlive this screen.
  Future<void> _save(List<Arc> arcs) async {
    if (mounted) setState(() => _arcs = arcs);
    await widget.store.setArcs(widget.series.path, arcs);
  }

  Future<void> _edit({int? index}) async {
    final Arc initial;
    if (index != null) {
      initial = _arcs[index];
    } else {
      // A new arc starts right after the last chapter already in one.
      var next = 0;
      for (final a in _arcs) {
        final r = a.range(_chapters);
        if (r != null && r.$2 + 1 > next) next = r.$2 + 1;
      }
      next = next.clamp(0, _chapters.length - 1);
      initial = Arc(
        name: 'Arc ${_arcs.length + 1}',
        startKey: _chapters[next].key,
        endKey: _chapters[next].key,
        color: _arcs.length % arcColors.length,
      );
    }
    final result = await showDialog<Arc>(
      context: context,
      builder: (_) => _ArcDialog(
        initial: initial,
        isNew: index == null,
        chapters: _chapters,
        others: [for (var i = 0; i < _arcs.length; i++) if (i != index) _arcs[i]],
      ),
    );
    if (result == null) return;
    final arcs = [..._arcs];
    index == null ? arcs.add(result) : arcs[index] = result;
    await _save(arcs);
  }

  Future<void> _import() async {
    final arcs = await showDialog<List<Arc>>(
      context: context,
      builder: (_) => _ImportArcsDialog(chapters: _chapters, existing: _arcs),
    );
    if (arcs == null) return;
    final before = _arcs;
    await _save(arcs);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('${arcs.length} arcs saved'),
        action: SnackBarAction(label: 'Undo', onPressed: () => _save(before)),
      ));
  }

  Future<void> _delete(int index) async {
    final arc = _arcs[index];
    await _save([..._arcs]..removeAt(index));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('Deleted ${arc.name}'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            // Read again: the screen may be closed and its list out of date.
            final now = widget.store.arcs(widget.series.path);
            _save([...now]..insert(index.clamp(0, now.length), arc));
          },
        ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    // Shown in reading order; arcs whose chapters are gone go last.
    final order = [for (var i = 0; i < _arcs.length; i++) i]
      ..sort((a, b) => (_arcs[a].range(_chapters)?.$1 ?? 1 << 30).compareTo(_arcs[b].range(_chapters)?.$1 ?? 1 << 30));
    return Scaffold(
      floatingActionButtonLocation: widget.store.leftHanded ? FloatingActionButtonLocation.startFloat : null,
      appBar: AppBar(
        title: Text('Arcs · ${widget.series.name}'),
        actions: [
          if (_chapters.isNotEmpty)
            IconButton(
              tooltip: 'Import from text',
              icon: const Icon(Icons.content_paste),
              onPressed: _import,
            ),
        ],
      ),
      floatingActionButton: _chapters.isEmpty
          ? null
          : FloatingActionButton.extended(
              icon: const Icon(Icons.add),
              label: const Text('New arc'),
              onPressed: () => _edit(),
            ),
      body: _arcs.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No arcs yet.\nAn arc names a run of chapters, from a first to a last one, '
                  'and colours them on the chapter list.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                for (final i in order)
                  ListTile(
                    leading: CircleAvatar(backgroundColor: _arcs[i].colorValue, radius: 12),
                    title: Text(_arcs[i].name),
                    subtitle: Text(_describe(_arcs[i])),
                    onTap: () => _edit(index: i),
                    trailing: IconButton(
                      tooltip: 'Delete arc',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _delete(i),
                    ),
                  ),
              ],
            ),
    );
  }

  String _describe(Arc arc) {
    final r = arc.range(_chapters);
    if (r == null) return 'A chapter of this arc is no longer in the series';
    final (a, b) = r;
    final count = b - a + 1;
    final first = _chapters[a].displayTitle;
    if (a == b) return '$first · 1 chapter';
    return '$first → ${_chapters[b].displayTitle} · $count chapters';
  }
}

/// Paste one arc per line ("Enies Lobby 375-430"); shows what each line
/// becomes before anything is saved. Returns the series' new list of arcs.
class _ImportArcsDialog extends StatefulWidget {
  const _ImportArcsDialog({required this.chapters, required this.existing});
  final List<CbzInfo> chapters;
  final List<Arc> existing;

  @override
  State<_ImportArcsDialog> createState() => _ImportArcsDialogState();
}

/// What one pasted line will do.
class _ImportRow {
  _ImportRow(this.line, this.range, this.problem);
  final ArcLine line;
  final (int, int)? range;

  /// Why it won't be imported, or null.
  final String? problem;
}

class _ImportArcsDialogState extends State<_ImportArcsDialog> {
  final _text = TextEditingController();
  late bool _replace = true;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  List<CbzInfo> get _chapters => widget.chapters;

  ({List<_ImportRow> rows, List<String> skipped}) _plan() {
    final parsed = parseArcText(_text.text);
    // Ranges already taken: by kept arcs, then by earlier lines.
    final taken = <(String, int, int)>[
      if (!_replace)
        for (final a in widget.existing)
          if (a.range(_chapters) case (final s, final e)) (a.name, s, e),
    ];
    final rows = <_ImportRow>[];
    for (final line in parsed.arcs) {
      final r = resolveArcLine(line, _chapters);
      String? problem;
      if (r == null) {
        problem = 'no chapters in that range';
      } else {
        for (final (name, s, e) in taken) {
          if (r.$1 <= e && s <= r.$2) {
            problem = 'overlaps “$name”';
            break;
          }
        }
      }
      if (r != null && problem == null) taken.add((line.name, r.$1, r.$2));
      rows.add(_ImportRow(line, r, problem));
    }
    return (rows: rows, skipped: parsed.skipped);
  }

  void _submit(List<_ImportRow> rows) {
    final kept = _replace ? <Arc>[] : widget.existing;
    final added = [for (final row in rows) if (row.problem == null) row];
    Navigator.pop(context, [
      ...kept,
      for (var i = 0; i < added.length; i++)
        Arc(
          name: added[i].line.name,
          startKey: _chapters[added[i].range!.$1].key,
          endKey: _chapters[added[i].range!.$2].key,
          color: (kept.length + i) % arcColors.length,
        ),
    ]);
  }

  String _describe((int, int) r) {
    final (a, b) = r;
    final first = chapterLabel(_chapters[a], a), last = chapterLabel(_chapters[b], b);
    final count = b - a + 1;
    return a == b ? 'chapter $first' : 'chapters $first–$last · $count';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (:rows, :skipped) = _plan();
    final good = rows.where((r) => r.problem == null).length;
    return AlertDialog(
      title: const Text('Import arcs'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('One arc per line: a name, then its first and last chapter number.'),
            const SizedBox(height: 4),
            Text(
              'Romance Dawn 1-7\nWater 7: 322-374\nElbaph 1126-      (to the newest chapter)',
              style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              autofocus: true,
              minLines: 5,
              maxLines: 8,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Paste arcs here'),
              onChanged: (_) => setState(() {}),
            ),
            if (widget.existing.isNotEmpty)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _replace,
                onChanged: (v) => setState(() => _replace = v!),
                title: Text('Replace the ${widget.existing.length} current arcs'),
              ),
            if (rows.isNotEmpty || skipped.isNotEmpty) ...[
              const SizedBox(height: 8),
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final row in rows)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            row.problem == null ? Icons.check_circle_outline : Icons.block,
                            color: row.problem == null ? theme.colorScheme.primary : theme.colorScheme.error,
                          ),
                          title: Text(row.line.name),
                          subtitle: Text(row.problem ?? _describe(row.range!)),
                        ),
                      for (final line in skipped)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.help_outline, color: theme.colorScheme.onSurfaceVariant),
                          title: Text(line, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: const Text('not an arc line: skipped'),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: good == 0 ? null : () => _submit(rows),
          child: Text(good == 0 ? 'Import' : 'Import $good'),
        ),
      ],
    );
  }
}

class _ArcDialog extends StatefulWidget {
  const _ArcDialog({required this.initial, required this.isNew, required this.chapters, required this.others});
  final Arc initial;
  final bool isNew;
  final List<CbzInfo> chapters;
  final List<Arc> others;

  @override
  State<_ArcDialog> createState() => _ArcDialogState();
}

class _ArcDialogState extends State<_ArcDialog> {
  late final _name = TextEditingController(text: widget.initial.name);
  late int _color = widget.initial.color;
  late int _start;
  late int _end;
  String? _error;

  @override
  void initState() {
    super.initState();
    // A chapter that has gone falls back to the first one.
    final r = widget.initial.range(widget.chapters) ?? (0, 0);
    _start = r.$1;
    _end = r.$2;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the arc a name');
      return;
    }
    for (final other in widget.others) {
      final r = other.range(widget.chapters);
      if (r != null && _start <= r.$2 && r.$1 <= _end) {
        setState(() => _error = 'Overlaps “${other.name}” '
            '(${widget.chapters[r.$1].displayTitle} → ${widget.chapters[r.$2].displayTitle})');
        return;
      }
    }
    Navigator.pop(
      context,
      Arc(name: name, startKey: widget.chapters[_start].key, endKey: widget.chapters[_end].key, color: _color),
    );
  }

  Widget _chapterPicker(String label, int value, ValueChanged<int> onChanged) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: value,
          isExpanded: true,
          isDense: true,
          menuMaxHeight: 400,
          items: [
            for (var i = 0; i < widget.chapters.length; i++)
              DropdownMenuItem(
                value: i,
                child: Text(
                  '${chapterLabel(widget.chapters[i], i)} · ${widget.chapters[i].displayTitle}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (v) => onChanged(v!),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.isNew ? 'New arc' : 'Edit arc'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: widget.isNew,
              decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder()),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 16),
            _chapterPicker('First chapter', _start, (v) => setState(() {
                  _start = v;
                  if (_end < v) _end = v;
                  _error = null;
                })),
            const SizedBox(height: 12),
            _chapterPicker('Last chapter', _end, (v) => setState(() {
                  _end = v;
                  if (_start > v) _start = v;
                  _error = null;
                })),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var c = 0; c < arcColors.length; c++)
                  Semantics(
                    label: 'Colour ${c + 1}',
                    selected: c == _color,
                    button: true,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => setState(() => _color = c),
                      child: CircleAvatar(
                        radius: 16,
                        backgroundColor: arcColors[c],
                        child: c == _color ? const Icon(Icons.check, size: 18, color: Colors.black87) : null,
                      ),
                    ),
                  ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }
}
