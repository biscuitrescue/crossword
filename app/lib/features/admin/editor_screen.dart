import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../puzzle/grid_painter.dart';
import 'admin_common.dart';
import 'editor_model.dart';

enum _Tool { fill, blocks }

class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({super.key, this.puzzleId, this.initialDate});

  /// Null for a new puzzle.
  final String? puzzleId;

  /// Pre-filled publish date when created from the calendar.
  final String? initialDate;

  @override
  ConsumerState<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends ConsumerState<EditorScreen> {
  final _gridFocus = FocusNode(debugLabel: 'editor-grid');
  final _title = TextEditingController();
  final _author = TextEditingController();
  final _clueControllers = <String, TextEditingController>{};

  EditorModel? _model;
  String? _id;
  String _category = 'daily';
  Difficulty _difficulty = Difficulty.easy;
  PuzzleStatus _status = PuzzleStatus.draft;
  String? _publishDate;
  int _cursor = 0;
  Direction _direction = Direction.across;
  _Tool _tool = _Tool.fill;
  bool _saving = false;
  bool _dirty = false;
  String? _loadError;
  List<String> _unknownWords = const [];
  List<String> _suggestions = const [];
  Timer? _suggestTimer;
  String? _suggestPattern;

  @override
  void initState() {
    super.initState();
    _publishDate = widget.initialDate;
    if (widget.puzzleId != null) {
      _load(widget.puzzleId!);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _chooseSize(initial: true));
    }
  }

  @override
  void dispose() {
    _gridFocus.dispose();
    _title.dispose();
    _author.dispose();
    for (final c in _clueControllers.values) {
      c.dispose();
    }
    _suggestTimer?.cancel();
    super.dispose();
  }

  Future<void> _load(String id) async {
    try {
      final p = await ref.read(apiClientProvider).adminPuzzle(id);
      setState(() {
        _id = p.id;
        _model = EditorModel.fromPuzzle(p);
        _title.text = p.title;
        _author.text = p.author;
        _category = p.category;
        _difficulty = p.difficulty;
        _status = p.status;
        _publishDate = p.publishDate;
        _cursor = _model!.cells.indexWhere((c) => c != '#').clamp(0, _model!.cells.length - 1);
      });
      _refreshSuggestions();
    } catch (e) {
      setState(() => _loadError = '$e');
    }
  }

  Future<void> _chooseSize({bool initial = false}) async {
    if (!initial && _dirty && !await confirmDialog(context, 'Start a new grid?', 'The current grid will be cleared.')) {
      return;
    }
    if (!mounted) return;
    final size = await showDialog<(int, int)>(
      context: context,
      barrierDismissible: !initial,
      builder: (ctx) => const _SizeDialog(),
    );
    if (size == null) {
      if (initial && mounted) context.go('/admin/puzzles');
      return;
    }
    setState(() {
      _model = EditorModel.blank(size.$1, size.$2);
      _cursor = 0;
      _direction = Direction.across;
      _dirty = !initial;
      if (_category == 'daily') {
        _category = switch (size.$1) { 5 => 'mini', 9 => 'midi', _ => _category };
      }
    });
    _gridFocus.requestFocus();
  }

  void _update(EditorModel next) {
    setState(() {
      _model = next;
      _dirty = true;
      _unknownWords = const [];
    });
    _refreshSuggestions();
  }

  Slot? get _slot {
    final m = _model;
    if (m == null || m.isBlock(_cursor)) return null;
    return m.slotAt(_cursor, _direction) ?? m.slotAt(_cursor, _direction.other);
  }

  void _select(int i) {
    final m = _model!;
    if (_tool == _Tool.blocks) {
      _update(m.toggleBlock(i));
      setState(() => _cursor = i);
      return;
    }
    setState(() {
      if (i == _cursor) {
        _direction = _direction.other;
      } else {
        _cursor = i;
        if (m.slotAt(i, _direction) == null && m.slotAt(i, _direction.other) != null) _direction = _direction.other;
      }
    });
    _refreshSuggestions();
    _gridFocus.requestFocus();
  }

  void _move(int dr, int dc) {
    final m = _model!;
    final r = (_cursor ~/ m.width + dr).clamp(0, m.height - 1);
    final c = (_cursor % m.width + dc).clamp(0, m.width - 1);
    setState(() => _cursor = r * m.width + c);
    _refreshSuggestions();
  }

  void _advance(int step) {
    final m = _model!;
    final r = _cursor ~/ m.width, c = _cursor % m.width;
    final nr = _direction == Direction.down ? r + step : r;
    final nc = _direction == Direction.across ? c + step : c;
    if (nr >= 0 && nc >= 0 && nr < m.height && nc < m.width) setState(() => _cursor = nr * m.width + nc);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final m = _model;
    if (m == null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    switch (key) {
      case LogicalKeyboardKey.arrowLeft:
        _move(0, -1);
      case LogicalKeyboardKey.arrowRight:
        _move(0, 1);
      case LogicalKeyboardKey.arrowUp:
        _move(-1, 0);
      case LogicalKeyboardKey.arrowDown:
        _move(1, 0);
      case LogicalKeyboardKey.space:
        setState(() => _direction = _direction.other);
        _refreshSuggestions();
      case LogicalKeyboardKey.backspace:
        if (m.cells[_cursor].isNotEmpty && !m.isBlock(_cursor)) {
          _update(m.setLetter(_cursor, ''));
        } else {
          _advance(-1);
          if (!_model!.isBlock(_cursor)) _update(_model!.setLetter(_cursor, ''));
        }
      case LogicalKeyboardKey.delete:
        if (!m.isBlock(_cursor)) _update(m.setLetter(_cursor, ''));
      default:
        final ch = event.character;
        if (ch == '.' || ch == '#') {
          _update(m.toggleBlock(_cursor));
          _advance(1);
        } else if (ch != null && RegExp(r'^[a-zA-Z0-9]$').hasMatch(ch)) {
          _update(m.setLetter(_cursor, ch));
          _advance(1);
        } else {
          return KeyEventResult.ignored;
        }
    }
    return KeyEventResult.handled;
  }

  void _refreshSuggestions() {
    final slot = _slot;
    final pattern = slot == null ? null : _model!.pattern(slot);
    if (pattern == _suggestPattern) return;
    _suggestPattern = pattern;
    _suggestTimer?.cancel();
    if (pattern == null || !pattern.contains('.')) {
      setState(() => _suggestions = const []);
      return;
    }
    _suggestTimer = Timer(const Duration(milliseconds: 300), () async {
      try {
        final words = await ref.read(apiClientProvider).words(pattern);
        if (mounted && _suggestPattern == pattern) setState(() => _suggestions = words);
      } catch (_) {
        if (mounted) setState(() => _suggestions = const []);
      }
    });
  }

  TextEditingController _clueController(Slot s) {
    final c = _clueControllers.putIfAbsent(s.key, () => TextEditingController(text: _model!.clues[s.key] ?? ''));
    if (c.text != (_model!.clues[s.key] ?? '')) c.text = _model!.clues[s.key] ?? '';
    return c;
  }

  AdminPuzzle _toPuzzle() {
    final m = _model!;
    final lists = m.clueLists;
    return AdminPuzzle(
      id: _id,
      title: _title.text.trim(),
      author: _author.text.trim(),
      category: _category,
      difficulty: _difficulty,
      grid: m.rows,
      across: lists.across,
      down: lists.down,
      status: _status,
      publishDate: _publishDate,
    );
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty) {
      _snack('Add a title first.');
      return;
    }
    setState(() => _saving = true);
    try {
      final saved = await ref.read(apiClientProvider).savePuzzle(_toPuzzle());
      setState(() {
        _id = saved.id;
        _dirty = false;
      });
      _snack('Saved.');
      if (widget.puzzleId == null && mounted) context.replace('/admin/puzzles/${saved.id}');
    } on ApiError catch (e) {
      _snack(describeApiError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _checkWords() async {
    final m = _model!;
    final lists = m.clueLists;
    try {
      final res = await ref.read(apiClientProvider).validatePuzzle(m.rows, {
        'across': [for (final c in lists.across) c.toJson()],
        'down': [for (final c in lists.down) c.toJson()],
      });
      final unknown = (res['unknownWords'] as List).cast<String>();
      setState(() => _unknownWords = unknown);
      _snack(unknown.isEmpty ? 'Every entry is in the word list.' : '${unknown.length} entr(ies) not in the word list.');
    } on ApiError catch (e) {
      _snack(describeApiError(e));
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final m = _model;
    if (_loadError != null) {
      return Scaffold(appBar: AppBar(), body: Center(child: Text(_loadError!)));
    }
    if (m == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));

    final issues = m.validate();
    final errors = issues.where((i) => i.level == IssueLevel.error).length;
    final wide = MediaQuery.sizeOf(context).width >= 1000;

    final gridPanel = _GridPanel(
      model: m,
      cursor: _cursor,
      highlighted: {...?_slot?.cells},
      focusNode: _gridFocus,
      onKey: _onKey,
      onTap: _select,
      tool: _tool,
      onTool: (t) => setState(() => _tool = t),
      onToggleSymmetry: (v) => _update(m.copyWith(symmetric: v)),
      onResize: () => _chooseSize(),
      slot: _slot,
      suggestions: _suggestions,
      onSuggestion: (w) => _update(m.fillSlot(_slot!, w)),
    );
    final sidePanel = DefaultTabController(
      length: 3,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          TabBar(tabs: [
            const Tab(text: 'Details'),
            const Tab(text: 'Clues'),
            Tab(text: errors == 0 ? 'Checks' : 'Checks ($errors)'),
          ]),
          Expanded(
            child: TabBarView(children: [
              _details(),
              _clues(m),
              _checks(issues),
            ]),
          ),
        ]),
      ),
    );

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await confirmDialog(context, 'Discard changes?', 'You have unsaved edits.') && context.mounted) {
          setState(() => _dirty = false);
          context.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_id == null ? 'New puzzle' : 'Edit puzzle'),
          actions: [
            if (_id != null)
              TextButton.icon(
                onPressed: () => context.push('/puzzle/$_id'),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Play-test'),
              ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.save_outlined),
              label: Text(_dirty ? 'Save*' : 'Save'),
            ),
            const SizedBox(width: 12),
          ],
        ),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: wide
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(flex: 5, child: gridPanel),
                  const SizedBox(width: 16),
                  Expanded(flex: 4, child: sidePanel),
                ])
              : Column(children: [
                  Expanded(flex: 5, child: gridPanel),
                  const SizedBox(height: 12),
                  Expanded(flex: 4, child: sidePanel),
                ]),
        ),
      ),
    );
  }

  Widget _details() {
    final categories = ref.watch(adminCategoriesProvider).value ?? defaultCategories;
    return ListView(padding: const EdgeInsets.all(16), children: [
      TextField(
        controller: _title,
        decoration: const InputDecoration(labelText: 'Title'),
        onChanged: (_) => setState(() => _dirty = true),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _author,
        decoration: const InputDecoration(labelText: 'Author'),
        onChanged: (_) => setState(() => _dirty = true),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        initialValue: categories.any((c) => c.$1 == _category) ? _category : null,
        decoration: const InputDecoration(labelText: 'Category'),
        items: [for (final c in categories) DropdownMenuItem(value: c.$1, child: Text(c.$2))],
        onChanged: (v) => setState(() {
          _category = v ?? _category;
          _dirty = true;
        }),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<Difficulty>(
        initialValue: _difficulty,
        decoration: const InputDecoration(labelText: 'Difficulty'),
        items: [for (final d in Difficulty.values) DropdownMenuItem(value: d, child: Text(d.label))],
        onChanged: (v) => setState(() {
          _difficulty = v ?? _difficulty;
          _dirty = true;
        }),
      ),
      const SizedBox(height: 12),
      InputDecorator(
        decoration: const InputDecoration(labelText: 'Publish date'),
        child: Row(children: [
          Expanded(child: Text(_publishDate ?? 'Not scheduled')),
          TextButton(
            onPressed: () async {
              final now = DateTime.now();
              final picked = await showDatePicker(
                context: context,
                initialDate: DateTime.tryParse(_publishDate ?? '') ?? now,
                firstDate: DateTime(now.year - 5),
                lastDate: DateTime(now.year + 5),
              );
              if (picked != null) {
                setState(() {
                  _publishDate = DateFormat('yyyy-MM-dd').format(picked);
                  _dirty = true;
                });
              }
            },
            child: const Text('Pick'),
          ),
          if (_publishDate != null)
            IconButton(
              tooltip: 'Clear date',
              onPressed: () => setState(() {
                _publishDate = null;
                _dirty = true;
              }),
              icon: const Icon(Icons.close, size: 18),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<PuzzleStatus>(
        initialValue: _status,
        decoration: const InputDecoration(
          labelText: 'Status',
          helperText: 'Scheduled puzzles go live on their publish date.',
        ),
        items: [for (final s in PuzzleStatus.values) DropdownMenuItem(value: s, child: Text(s.label))],
        onChanged: (v) => setState(() {
          _status = v ?? _status;
          _dirty = true;
        }),
      ),
    ]);
  }

  Widget _clues(EditorModel m) {
    if (m.slots.isEmpty) return const Center(child: Text('Add some open squares to get entries.'));
    final selected = _slot;
    return ListView(padding: const EdgeInsets.all(12), children: [
      for (final dir in Direction.values) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
          child: Text(dir.label.toUpperCase(), style: Fonts.sans(size: 13, weight: FontWeight.w700)),
        ),
        for (final s in m.slots.where((s) => s.direction == dir))
          Container(
            color: s.key == selected?.key ? Palette.clueHighlight : null,
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 92,
                child: InkWell(
                  onTap: () => setState(() {
                    _cursor = s.start;
                    _direction = s.direction;
                    _refreshSuggestions();
                  }),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${s.label} (${s.cells.length})', style: Fonts.sans(size: 13, weight: FontWeight.w700)),
                      Text(m.pattern(s),
                          style: Fonts.sans(
                            size: 12,
                            color: _unknownWords.contains(m.pattern(s)) ? Palette.incorrect : Palette.muted,
                          ).copyWith(letterSpacing: 1.5)),
                    ]),
                  ),
                ),
              ),
              Expanded(
                child: TextField(
                  controller: _clueController(s),
                  decoration: const InputDecoration(hintText: 'Clue'),
                  minLines: 1,
                  maxLines: 3,
                  onChanged: (text) => setState(() {
                    _model = _model!.setClue(s, text);
                    _dirty = true;
                  }),
                ),
              ),
            ]),
          ),
      ],
    ]);
  }

  Widget _checks(List<EditorIssue> issues) {
    return ListView(padding: const EdgeInsets.all(12), children: [
      if (issues.isEmpty)
        const ListTile(
          leading: Icon(Icons.check_circle, color: Palette.success),
          title: Text('Ready to publish'),
        ),
      for (final issue in issues)
        ListTile(
          dense: true,
          leading: Icon(
            issue.level == IssueLevel.error ? Icons.error_outline : Icons.warning_amber,
            color: issue.level == IssueLevel.error ? Palette.incorrect : const Color(0xFFE08A1E),
          ),
          title: Text(issue.message),
          onTap: issue.cells.isEmpty ? null : () => setState(() => _cursor = issue.cells.first),
        ),
      const Divider(),
      ListTile(
        leading: const Icon(Icons.menu_book_outlined),
        title: const Text('Check entries against the word list'),
        subtitle: _unknownWords.isEmpty ? null : Text('Not found: ${_unknownWords.join(', ')}'),
        onTap: _checkWords,
      ),
    ]);
  }
}

class _GridPanel extends StatelessWidget {
  const _GridPanel({
    required this.model,
    required this.cursor,
    required this.highlighted,
    required this.focusNode,
    required this.onKey,
    required this.onTap,
    required this.tool,
    required this.onTool,
    required this.onToggleSymmetry,
    required this.onResize,
    required this.slot,
    required this.suggestions,
    required this.onSuggestion,
  });

  final EditorModel model;
  final int cursor;
  final Set<int> highlighted;
  final FocusNode focusNode;
  final FocusOnKeyEventCallback onKey;
  final ValueChanged<int> onTap;
  final _Tool tool;
  final ValueChanged<_Tool> onTool;
  final ValueChanged<bool> onToggleSymmetry;
  final VoidCallback onResize;
  final Slot? slot;
  final List<String> suggestions;
  final ValueChanged<String> onSuggestion;

  @override
  Widget build(BuildContext context) {
    final numbers = model.numbers;
    final cells = [
      for (var i = 0; i < model.cells.length; i++)
        CellView(block: model.isBlock(i), letter: model.isBlock(i) ? '' : model.cells[i], number: numbers[i]),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SegmentedButton<_Tool>(
          segments: const [
            ButtonSegment(value: _Tool.fill, icon: Icon(Icons.keyboard_outlined), label: Text('Type letters')),
            ButtonSegment(value: _Tool.blocks, icon: Icon(Icons.square), label: Text('Toggle blocks')),
          ],
          selected: {tool},
          onSelectionChanged: (s) => onTool(s.first),
        ),
        FilterChip(
          label: const Text('Symmetry'),
          selected: model.symmetric,
          onSelected: onToggleSymmetry,
        ),
        OutlinedButton.icon(
          onPressed: onResize,
          icon: const Icon(Icons.grid_on, size: 18),
          label: Text('${model.width}×${model.height}'),
        ),
      ]),
      const SizedBox(height: 6),
      Text(
        tool == _Tool.fill
            ? 'Click a square and type. "." or "#" toggles a block, Space switches direction.'
            : 'Click squares to toggle blocks.',
        style: Fonts.sans(size: 12, color: Palette.muted),
      ),
      const SizedBox(height: 10),
      Expanded(
        child: Focus(
          focusNode: focusNode,
          autofocus: true,
          onKeyEvent: onKey,
          child: Center(
            child: CrosswordGrid(
              columns: model.width,
              rows: model.height,
              cells: cells,
              cursor: cursor,
              highlighted: highlighted,
              onTapCell: (i) {
                focusNode.requestFocus();
                onTap(i);
              },
            ),
          ),
        ),
      ),
      const SizedBox(height: 10),
      SizedBox(
        height: 64,
        child: slot == null
            ? const SizedBox()
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Fill suggestions for ${slot!.label} (${model.pattern(slot!)})',
                    style: Fonts.sans(size: 12, color: Palette.muted)),
                const SizedBox(height: 6),
                Expanded(
                  child: suggestions.isEmpty
                      ? Text(
                          model.pattern(slot!).contains('.') ? 'No matches in the word list.' : 'Entry is complete.',
                          style: Fonts.sans(size: 12, color: Palette.muted),
                        )
                      : ListView(scrollDirection: Axis.horizontal, children: [
                          for (final w in suggestions)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ActionChip(label: Text(w), onPressed: () => onSuggestion(w)),
                            ),
                        ]),
                ),
              ]),
      ),
    ]);
  }
}

class _SizeDialog extends StatefulWidget {
  const _SizeDialog();

  @override
  State<_SizeDialog> createState() => _SizeDialogState();
}

class _SizeDialogState extends State<_SizeDialog> {
  int _w = 15, _h = 15;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Grid size'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (label, n) in const [('Mini 5×5', 5), ('7×7', 7), ('Midi 9×9', 9), ('11×11', 11), ('13×13', 13), ('Daily 15×15', 15), ('Sunday 21×21', 21)])
            ChoiceChip(
              label: Text(label),
              selected: _w == n && _h == n,
              onSelected: (_) => setState(() => _w = _h = n),
            ),
        ]),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(child: _stepper('Width', _w, (v) => setState(() => _w = v))),
          const SizedBox(width: 12),
          Expanded(child: _stepper('Height', _h, (v) => setState(() => _h = v))),
        ]),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, (_w, _h)), child: const Text('Create')),
      ],
    );
  }

  Widget _stepper(String label, int value, ValueChanged<int> onChanged) => InputDecorator(
        decoration: InputDecoration(labelText: label),
        child: Row(children: [
          IconButton(onPressed: value > 3 ? () => onChanged(value - 1) : null, icon: const Icon(Icons.remove)),
          Expanded(child: Text('$value', textAlign: TextAlign.center)),
          IconButton(onPressed: value < 25 ? () => onChanged(value + 1) : null, icon: const Icon(Icons.add)),
        ]),
      );
}
