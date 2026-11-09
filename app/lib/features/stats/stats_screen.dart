import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/database.dart';
import '../../data/progress_repository.dart';
import '../../data/providers.dart';
import '../home/catalog.dart';

/// Streak from the server when logged in (refreshed by sync), else local.
final streakProvider = FutureProvider<Streak>((ref) async {
  final progress = ref.watch(progressMapProvider).value ?? const {};
  if (ref.watch(authProvider).loggedIn) {
    final server = await ref.read(progressRepositoryProvider).serverStreak();
    if (server != null) return server;
  }
  return localStreak(progress.values);
});

class StatsScreen extends ConsumerWidget {
  const StatsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(progressMapProvider).value ?? const <String, ProgressEntry>{};
    final catalog = ref.watch(catalogProvider).value;
    final streak = ref.watch(streakProvider).value ?? const Streak();
    final loggedIn = ref.watch(authProvider).loggedIn;

    final entries = progress.values.toList();
    final solved = entries.where((e) => e.completed).toList()
      ..sort((a, b) => (a.completedAt ?? '').compareTo(b.completedAt ?? ''));
    final times = solved.map((e) => e.timeSeconds).toList();
    final avg = times.isEmpty ? null : times.reduce((a, b) => a + b) ~/ times.length;
    final best = times.isEmpty ? null : times.reduce(math.min);

    Difficulty difficultyOf(ProgressEntry e) =>
        catalog?.byId(e.puzzleId)?.difficulty ?? Difficulty.parse(e.difficulty);

    return Scaffold(
      appBar: AppBar(title: const Text('Statistics')),
      body: RefreshIndicator(
        onRefresh: () async {
          await ref.read(progressRepositoryProvider).sync();
          ref.invalidate(streakProvider);
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (!loggedIn)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.cloud_off_outlined),
                        title: const Text('Playing as a guest'),
                        subtitle: const Text('Stats are kept on this device. Log in to sync them everywhere.'),
                        trailing: TextButton(onPressed: () => context.push('/login'), child: const Text('Log in')),
                      ),
                    ),
                  const SizedBox(height: 12),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    _Tile(label: 'Solved', value: '${solved.length}'),
                    _Tile(label: 'Started', value: '${entries.length}'),
                    _Tile(label: 'Current streak', value: '${streak.current}'),
                    _Tile(label: 'Longest streak', value: '${streak.longest}'),
                    _Tile(label: 'Average time', value: avg == null ? '—' : formatDuration(avg)),
                    _Tile(label: 'Best time', value: best == null ? '—' : formatDuration(best)),
                  ]),
                  const SizedBox(height: 28),
                  Text('Completion by difficulty', style: Fonts.serif(size: 20)),
                  const SizedBox(height: 12),
                  for (final d in Difficulty.values)
                    _DifficultyRow(
                      difficulty: d,
                      solved: solved.where((e) => difficultyOf(e) == d).toList(),
                      available: catalog?.puzzles.where((p) => p.difficulty == d).length ?? 0,
                    ),
                  const SizedBox(height: 28),
                  Text('Recent solve times', style: Fonts.serif(size: 20)),
                  const SizedBox(height: 12),
                  if (solved.isEmpty)
                    Text('Solve a puzzle to see your times here.', style: Fonts.sans(color: Palette.muted))
                  else
                    SizedBox(
                      height: 180,
                      child: _SolveChart(entries: solved.length > 14 ? solved.sublist(solved.length - 14) : solved),
                    ),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 150,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(value, style: Fonts.serif(size: 28)),
              const SizedBox(height: 4),
              Text(label, style: Fonts.sans(size: 12, color: Palette.muted)),
            ]),
          ),
        ),
      );
}

class _DifficultyRow extends StatelessWidget {
  const _DifficultyRow({required this.difficulty, required this.solved, required this.available});

  final Difficulty difficulty;
  final List<ProgressEntry> solved;
  final int available;

  @override
  Widget build(BuildContext context) {
    final avg = solved.isEmpty ? null : solved.map((e) => e.timeSeconds).reduce((a, b) => a + b) ~/ solved.length;
    final ratio = available == 0 ? 0.0 : (solved.length / available).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        SizedBox(width: 90, child: DifficultyBadge(difficulty)),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 10,
              backgroundColor: const Color(0xFFEDEDED),
              color: Palette.difficulty(difficulty),
            ),
          ),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 130,
          child: Text(
            '${solved.length}/$available${avg == null ? '' : ' · avg ${formatDuration(avg)}'}',
            style: Fonts.sans(size: 13, color: Palette.muted),
          ),
        ),
      ]),
    );
  }
}

class _SolveChart extends StatelessWidget {
  const _SolveChart({required this.entries});

  final List<ProgressEntry> entries;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _SolveChartPainter(entries), size: Size.infinite);
}

class _SolveChartPainter extends CustomPainter {
  _SolveChartPainter(this.entries);

  final List<ProgressEntry> entries;

  @override
  void paint(Canvas canvas, Size size) {
    if (entries.isEmpty) return;
    final maxTime = entries.map((e) => e.timeSeconds).reduce(math.max).clamp(1, 1 << 30);
    const labelH = 18.0;
    final slot = size.width / entries.length;
    final barW = math.min(36.0, slot * 0.6);
    final bar = Paint()..color = Palette.accent;
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final h = (size.height - labelH * 2) * e.timeSeconds / maxTime;
      final x = slot * i + (slot - barW) / 2;
      final top = size.height - labelH - h;
      canvas.drawRRect(
        RRect.fromRectAndCorners(Rect.fromLTWH(x, top, barW, h), topLeft: const Radius.circular(3), topRight: const Radius.circular(3)),
        bar,
      );
      final tp = TextPainter(
        text: TextSpan(text: formatDuration(e.timeSeconds), style: Fonts.sans(size: 10, color: Palette.muted)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x + barW / 2 - tp.width / 2, top - tp.height - 2));
    }
    canvas.drawLine(
      Offset(0, size.height - labelH),
      Offset(size.width, size.height - labelH),
      Paint()..color = Palette.border,
    );
  }

  @override
  bool shouldRepaint(_SolveChartPainter old) => old.entries != entries;
}
