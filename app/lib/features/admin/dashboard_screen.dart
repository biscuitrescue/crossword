import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import 'admin_common.dart';

final analyticsProvider = FutureProvider.autoDispose<Map<String, dynamic>>(
  (ref) => ref.watch(apiClientProvider).analytics(),
);

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(analyticsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Dashboard'),
        actions: [
          IconButton(onPressed: () => ref.invalidate(analyticsProvider), icon: const Icon(Icons.refresh)),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: () => context.push('/admin/puzzles/new'),
            icon: const Icon(Icons.add),
            label: const Text('New puzzle'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: data.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('$e')),
        data: (a) {
          final totals = a['totals'] as Map<String, dynamic>;
          final upcoming = (a['upcoming'] as List).cast<Map<String, dynamic>>();
          final mostPlayed = (a['mostPlayed'] as List).cast<Map<String, dynamic>>();
          final gaps = (a['unscheduledDays'] as List).cast<String>();
          return ListView(padding: const EdgeInsets.all(20), children: [
            Text('Today is ${a['today']} (${a['timezone']})', style: Fonts.sans(size: 13, color: Palette.muted)),
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final (label, key) in const [
                ('Puzzles', 'puzzles'),
                ('Live', 'live'),
                ('Scheduled', 'scheduled'),
                ('Drafts', 'draft'),
                ('Players', 'users'),
                ('Plays', 'plays'),
                ('Completions', 'completions'),
              ])
                _Metric(label: label, value: '${totals[key]}'),
            ]),
            const SizedBox(height: 24),
            if (gaps.isNotEmpty)
              Card(
                color: const Color(0xFFFFF7D6),
                child: ListTile(
                  leading: const Icon(Icons.event_busy_outlined),
                  title: Text('${gaps.length} day(s) in the next two weeks have no puzzle'),
                  subtitle: Text(gaps.take(7).join(', ') + (gaps.length > 7 ? '…' : '')),
                  trailing: TextButton(onPressed: () => context.go('/admin/calendar'), child: const Text('Open calendar')),
                ),
              ),
            const SizedBox(height: 24),
            LayoutBuilder(builder: (context, c) {
              final upcomingCard = _Section(
                title: 'Upcoming',
                children: [
                  if (upcoming.isEmpty) const ListTile(title: Text('Nothing scheduled.')),
                  for (final p in upcoming.take(12))
                    ListTile(
                      dense: true,
                      leading: SizedBox(width: 92, child: Text('${p['publishDate']}')),
                      title: Text('${p['title']}'),
                      subtitle: Text('${p['category']} · ${Difficulty.parse(p['difficulty'] as String?).label}'),
                      trailing: StatusChip(PuzzleStatus.parse(p['status'] as String?)),
                      onTap: () => context.push('/admin/puzzles/${p['id']}'),
                    ),
                ],
              );
              final playedCard = _Section(
                title: 'Most played',
                children: [
                  if (mostPlayed.isEmpty) const ListTile(title: Text('No plays yet.')),
                  for (final p in mostPlayed)
                    ListTile(
                      dense: true,
                      title: Text('${p['title']}'),
                      subtitle: Text(
                        '${p['plays']} plays · ${p['completions']} solves'
                        '${p['averageTimeSeconds'] == null ? '' : ' · avg ${formatDuration((p['averageTimeSeconds'] as num).round())}'}',
                      ),
                      onTap: () => context.push('/admin/puzzles/${p['id']}'),
                    ),
                ],
              );
              final breakdown = _Section(title: 'Library', children: [
                _Bars(title: 'By category', rows: (a['byCategory'] as List).cast<Map<String, dynamic>>()),
                _Bars(title: 'By difficulty', rows: (a['byDifficulty'] as List).cast<Map<String, dynamic>>()),
              ]);
              if (c.maxWidth < 900) {
                return Column(children: [upcomingCard, const SizedBox(height: 16), playedCard, const SizedBox(height: 16), breakdown]);
              }
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: upcomingCard),
                const SizedBox(width: 16),
                Expanded(child: Column(children: [playedCard, const SizedBox(height: 16), breakdown])),
              ]);
            }),
          ]);
        },
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 140,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(value, style: Fonts.serif(size: 26)),
              Text(label, style: Fonts.sans(size: 12, color: Palette.muted)),
            ]),
          ),
        ),
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(title, style: Fonts.serif(size: 18))),
            ...children,
          ]),
        ),
      );
}

class _Bars extends StatelessWidget {
  const _Bars({required this.title, required this.rows});

  final String title;
  final List<Map<String, dynamic>> rows;

  @override
  Widget build(BuildContext context) {
    final max = rows.fold<int>(1, (m, r) => (r['count'] as int) > m ? r['count'] as int : m);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Fonts.sans(size: 12, weight: FontWeight.w700, color: Palette.muted)),
        const SizedBox(height: 6),
        for (final r in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              SizedBox(width: 80, child: Text('${r['key']}', style: Fonts.sans(size: 13))),
              Expanded(
                child: LinearProgressIndicator(
                  value: (r['count'] as int) / max,
                  minHeight: 8,
                  backgroundColor: const Color(0xFFEDEDED),
                  color: Palette.accent,
                ),
              ),
              SizedBox(width: 36, child: Text('${r['count']}', textAlign: TextAlign.right)),
            ]),
          ),
      ]),
    );
  }
}
