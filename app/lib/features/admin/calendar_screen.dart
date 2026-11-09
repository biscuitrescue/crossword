import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import 'admin_common.dart';

final _ymd = DateFormat('yyyy-MM-dd');

final _monthProvider = FutureProvider.autoDispose.family<List<AdminPuzzle>, DateTime>((ref, month) {
  final first = DateTime(month.year, month.month);
  final last = DateTime(month.year, month.month + 1, 0);
  return ref.watch(apiClientProvider).adminPuzzles(from: _ymd.format(first), to: _ymd.format(last));
});

final _unscheduledProvider = FutureProvider.autoDispose<List<AdminPuzzle>>((ref) async {
  final all = await ref.watch(apiClientProvider).adminPuzzles();
  return all.where((p) => p.publishDate == null || p.status == PuzzleStatus.draft).toList();
});

/// Month view of the schedule. Tap a day to see, add or unschedule puzzles.
class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);

  void _refresh() {
    ref.invalidate(_monthProvider);
    ref.invalidate(_unscheduledProvider);
  }

  Future<void> _save(AdminPuzzle p) async {
    try {
      await ref.read(apiClientProvider).savePuzzle(p);
      _refresh();
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(describeApiError(e))));
      }
    }
  }

  Future<void> _openDay(DateTime day, List<AdminPuzzle> puzzles) async {
    final date = _ymd.format(day);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(DateFormat('EEEE, MMMM d, y').format(day), style: Fonts.serif(size: 20)),
            const SizedBox(height: 8),
            if (puzzles.isEmpty) const ListTile(title: Text('Nothing scheduled.')),
            for (final p in puzzles)
              ListTile(
                title: Text(p.title),
                subtitle: Text('${p.category} · ${p.difficulty.label}'),
                leading: StatusChip(p.status),
                onTap: () {
                  Navigator.pop(ctx);
                  context.push('/admin/puzzles/${p.id}').then((_) => _refresh());
                },
                trailing: IconButton(
                  tooltip: 'Unschedule',
                  icon: const Icon(Icons.event_busy_outlined),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _save(p.copyWith(status: PuzzleStatus.draft, clearDate: true));
                  },
                ),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.playlist_add),
              title: const Text('Schedule an existing puzzle'),
              onTap: () async {
                Navigator.pop(ctx);
                final picked = await _pickUnscheduled();
                if (picked != null) {
                  await _save(picked.copyWith(publishDate: date, status: PuzzleStatus.scheduled));
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Create a new puzzle for this day'),
              onTap: () {
                Navigator.pop(ctx);
                context.push('/admin/puzzles/new?date=$date').then((_) => _refresh());
              },
            ),
          ]),
        ),
      ),
    );
  }

  Future<AdminPuzzle?> _pickUnscheduled() async {
    final list = await ref.read(_unscheduledProvider.future);
    if (!mounted) return null;
    return showDialog<AdminPuzzle>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Choose a puzzle'),
        children: [
          if (list.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No drafts or undated puzzles.')),
          for (final p in list)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, p),
              child: ListTile(
                title: Text(p.title),
                subtitle: Text('${p.category} · ${p.difficulty.label} · ${p.width}×${p.height}'),
                trailing: StatusChip(p.status),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(_monthProvider(_month));
    final byDay = <String, List<AdminPuzzle>>{};
    for (final p in data.value ?? const <AdminPuzzle>[]) {
      if (p.publishDate != null) byDay.putIfAbsent(p.publishDate!, () => []).add(p);
    }
    final first = DateTime(_month.year, _month.month);
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final leading = first.weekday % 7; // Sunday-first grid
    final today = _ymd.format(DateTime.now());

    return Scaffold(
      appBar: AppBar(
        title: Text(DateFormat('MMMM y').format(_month)),
        actions: [
          IconButton(
            onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1)),
            icon: const Icon(Icons.chevron_left),
          ),
          TextButton(
            onPressed: () => setState(() => _month = DateTime(DateTime.now().year, DateTime.now().month)),
            child: const Text('Today'),
          ),
          IconButton(
            onPressed: () => setState(() => _month = DateTime(_month.year, _month.month + 1)),
            icon: const Icon(Icons.chevron_right),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          if (data.isLoading) const LinearProgressIndicator(),
          Row(children: [
            for (final d in const ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(d, textAlign: TextAlign.center, style: Fonts.sans(size: 12, weight: FontWeight.w700)),
                ),
              ),
          ]),
          Expanded(
            child: LayoutBuilder(builder: (context, c) {
              final weeks = ((leading + daysInMonth) / 7).ceil();
              return GridView.builder(
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 7,
                  childAspectRatio: (c.maxWidth / 7) / (c.maxHeight / weeks),
                ),
                itemCount: weeks * 7,
                itemBuilder: (context, i) {
                  final dayNum = i - leading + 1;
                  if (dayNum < 1 || dayNum > daysInMonth) return const SizedBox();
                  final day = DateTime(_month.year, _month.month, dayNum);
                  final key = _ymd.format(day);
                  final puzzles = byDay[key] ?? const <AdminPuzzle>[];
                  final isPast = key.compareTo(today) < 0;
                  return InkWell(
                    onTap: () => _openDay(day, puzzles),
                    child: Container(
                      margin: const EdgeInsets.all(2),
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: key == today ? const Color(0xFFFFF7D6) : Palette.paper,
                        border: Border.all(color: key == today ? Palette.selected : Palette.border),
                      ),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('$dayNum',
                            style: Fonts.sans(size: 12, weight: FontWeight.w700, color: isPast ? Palette.muted : Palette.ink)),
                        const SizedBox(height: 2),
                        Expanded(
                          child: ClipRect(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              for (final p in puzzles)
                                Container(
                                  margin: const EdgeInsets.only(bottom: 2),
                                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                  color: (p.status == PuzzleStatus.draft ? Palette.muted : Palette.difficulty(p.difficulty))
                                      .withValues(alpha: 0.15),
                                  child: Text(p.title,
                                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Fonts.sans(size: 11)),
                                ),
                            ]),
                          ),
                        ),
                      ]),
                    ),
                  );
                },
              );
            }),
          ),
        ]),
      ),
    );
  }
}
