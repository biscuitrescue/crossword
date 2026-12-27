import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import 'admin_common.dart';

class AdminFilter {
  const AdminFilter({this.status, this.category, this.query = ''});

  final PuzzleStatus? status;
  final String? category;
  final String query;

  @override
  bool operator ==(Object other) =>
      other is AdminFilter && other.status == status && other.category == category && other.query == query;

  @override
  int get hashCode => Object.hash(status, category, query);
}

final adminPuzzlesProvider = FutureProvider.autoDispose.family<List<AdminPuzzle>, AdminFilter>((ref, f) {
  return ref.watch(apiClientProvider).adminPuzzles(status: f.status?.name, category: f.category, q: f.query);
});

class PuzzleListScreen extends ConsumerStatefulWidget {
  const PuzzleListScreen({super.key});

  @override
  ConsumerState<PuzzleListScreen> createState() => _PuzzleListScreenState();
}

class _PuzzleListScreenState extends ConsumerState<PuzzleListScreen> {
  AdminFilter _filter = const AdminFilter();
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _snack(String msg) => ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } on ApiError catch (e) {
      if (mounted) _snack(describeApiError(e));
    } catch (e) {
      if (mounted) _snack('$e');
    }
  }

  Future<void> _import() => _guard(() async {
        final choice = await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                leading: const Icon(Icons.link),
                title: const Text('From a Crossword Labs link'),
                onTap: () => Navigator.pop(ctx, 'crosswordlabs'),
              ),
              ListTile(
                leading: const Icon(Icons.upload_file),
                title: const Text('Choose a JSON file'),
                onTap: () => Navigator.pop(ctx, 'file'),
              ),
              ListTile(
                leading: const Icon(Icons.content_paste),
                title: const Text('Paste JSON'),
                onTap: () => Navigator.pop(ctx, 'paste'),
              ),
            ]),
          ),
        );
        if (choice == null || !mounted) return;
        if (choice == 'crosswordlabs') return _importCrosswordLabs();
        Object? body;
        if (choice == 'file') {
          body = await pickJsonFile();
        } else {
          final text = await _pasteDialog();
          if (text != null && text.trim().isNotEmpty) body = jsonDecode(text);
        }
        if (body == null) return;
        final result = await ref.read(apiClientProvider).importPuzzles(body);
        ref.invalidate(adminPuzzlesProvider);
        _snack('Imported: ${result['created']} new, ${result['updated']} updated.');
      });

  Future<void> _importCrosswordLabs() async {
    final request = await showDialog<(String, String, Difficulty)>(
      context: context,
      builder: (_) => _CrosswordLabsDialog(
        categories: ref.read(adminCategoriesProvider).value ?? defaultCategories,
      ),
    );
    if (request == null || !mounted) return;
    final (url, category, difficulty) = request;
    _snack('Importing from Crossword Labs…');
    final puzzle = await ref
        .read(apiClientProvider)
        .importCrosswordLabs(url, category: category, difficulty: difficulty);
    ref.invalidate(adminPuzzlesProvider);
    if (!mounted) return;
    _snack('Imported "${puzzle.title}" as a draft. Set its date and status, then save.');
    await context.push('/admin/puzzles/${puzzle.id}');
    ref.invalidate(adminPuzzlesProvider);
  }

  Future<String?> _pasteDialog() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Paste puzzles JSON'),
        content: SizedBox(
          width: 560,
          child: TextField(
            controller: controller,
            maxLines: 16,
            decoration: const InputDecoration(hintText: '[ { "title": …, "grid": [...], "clues": {...} } ]'),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: const Text('Import')),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  Future<void> _export() => _guard(() async {
        final data = await ref
            .read(apiClientProvider)
            .exportPuzzles(status: _filter.status?.name, category: _filter.category);
        final msg = await exportJson('crossword-puzzles.json', data);
        if (mounted) _snack(msg);
      });

  @override
  Widget build(BuildContext context) {
    final puzzles = ref.watch(adminPuzzlesProvider(_filter));
    final categories = ref.watch(adminCategoriesProvider).value ?? defaultCategories;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Puzzles'),
        actions: [
          TextButton.icon(onPressed: _import, icon: const Icon(Icons.upload), label: const Text('Import')),
          TextButton.icon(onPressed: _export, icon: const Icon(Icons.download), label: const Text('Export')),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: () => context.push('/admin/puzzles/new').then((_) => ref.invalidate(adminPuzzlesProvider)),
            icon: const Icon(Icons.add),
            label: const Text('New'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Column(children: [
        Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 260,
              child: TextField(
                controller: _search,
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search titles'),
                onSubmitted: (q) => setState(
                  () => _filter = AdminFilter(status: _filter.status, category: _filter.category, query: q.trim()),
                ),
              ),
            ),
            DropdownButton<PuzzleStatus?>(
              value: _filter.status,
              hint: const Text('Any status'),
              items: [
                const DropdownMenuItem(value: null, child: Text('Any status')),
                for (final s in PuzzleStatus.values) DropdownMenuItem(value: s, child: Text(s.label)),
              ],
              onChanged: (s) =>
                  setState(() => _filter = AdminFilter(status: s, category: _filter.category, query: _filter.query)),
            ),
            DropdownButton<String?>(
              value: _filter.category,
              hint: const Text('Any category'),
              items: [
                const DropdownMenuItem(value: null, child: Text('Any category')),
                for (final c in categories) DropdownMenuItem(value: c.$1, child: Text(c.$2)),
              ],
              onChanged: (c) =>
                  setState(() => _filter = AdminFilter(status: _filter.status, category: c, query: _filter.query)),
            ),
          ]),
        ),
        const Divider(),
        Expanded(
          child: puzzles.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('$e')),
            data: (list) => list.isEmpty
                ? const Center(child: Text('No puzzles match.'))
                : ListView.separated(
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const Divider(),
                    itemBuilder: (context, i) => _row(list[i]),
                  ),
          ),
        ),
      ]),
    );
  }

  Widget _row(AdminPuzzle p) {
    return ListTile(
      title: Text(p.title, style: Fonts.serif(size: 16)),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          StatusChip(p.status),
          DifficultyBadge(p.difficulty),
          Text('${p.category} · ${p.width}×${p.height} · ${p.publishDate ?? 'no date'} · ${p.playCount} plays',
              style: Fonts.sans(size: 12, color: Palette.muted)),
        ]),
      ),
      onTap: () => context.push('/admin/puzzles/${p.id}').then((_) => ref.invalidate(adminPuzzlesProvider)),
      trailing: PopupMenuButton<String>(
        onSelected: (v) => _guard(() async {
          final api = ref.read(apiClientProvider);
          switch (v) {
            case 'edit':
              await context.push('/admin/puzzles/${p.id}');
            case 'play':
              await context.push('/puzzle/${p.id}');
            case 'duplicate':
              final copy = await api.duplicatePuzzle(p.id!);
              _snack('Created "${copy.title}".');
            case 'export':
              final msg = await exportJson('${p.title.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-')}.json', [p.toInput()]);
              _snack(msg);
            case 'delete':
              if (!await confirmDialog(context, 'Delete "${p.title}"?', 'Player progress for it is deleted too.',
                  action: 'Delete')) {
                return;
              }
              await api.deletePuzzle(p.id!);
              _snack('Deleted.');
          }
          ref.invalidate(adminPuzzlesProvider);
        }),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'edit', child: Text('Edit')),
          PopupMenuItem(value: 'play', child: Text('Play-test')),
          PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
          PopupMenuItem(value: 'export', child: Text('Export JSON')),
          PopupMenuDivider(),
          PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
    );
  }
}

class _CrosswordLabsDialog extends StatefulWidget {
  const _CrosswordLabsDialog({required this.categories});

  final List<(String, String)> categories;

  @override
  State<_CrosswordLabsDialog> createState() => _CrosswordLabsDialogState();
}

class _CrosswordLabsDialogState extends State<_CrosswordLabsDialog> {
  final _url = TextEditingController();
  late String _category = widget.categories.first.$1;
  Difficulty _difficulty = Difficulty.easy;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _url.text.trim();
    if (url.isNotEmpty) Navigator.pop(context, (url, _category, _difficulty));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Import from Crossword Labs'),
      content: SizedBox(
        width: 480,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: _url,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Puzzle link',
              hintText: 'https://crosswordlabs.com/view/my-puzzle',
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 16),
          Wrap(spacing: 16, runSpacing: 8, children: [
            DropdownButton<String>(
              value: _category,
              items: [for (final c in widget.categories) DropdownMenuItem(value: c.$1, child: Text(c.$2))],
              onChanged: (c) => setState(() => _category = c ?? _category),
            ),
            DropdownButton<Difficulty>(
              value: _difficulty,
              items: [for (final d in Difficulty.values) DropdownMenuItem(value: d, child: Text(d.label))],
              onChanged: (d) => setState(() => _difficulty = d ?? _difficulty),
            ),
          ]),
          const SizedBox(height: 12),
          Text(
            'Use the link from your browser\'s address bar while viewing the puzzle. '
            'It is saved as a draft for you to review.',
            style: Fonts.sans(size: 12, color: Palette.muted),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('Import')),
      ],
    );
  }
}
