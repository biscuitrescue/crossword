import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/database.dart';
import '../../data/progress_repository.dart';
import '../../data/providers.dart';
import 'catalog.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.watch(catalogProvider);
    final auth = ref.watch(authProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text('Crossword Daily', style: Fonts.display(size: 24)),
        actions: [
          IconButton(tooltip: 'Stats', onPressed: () => context.push('/stats'), icon: const Icon(Icons.bar_chart)),
          if (auth.isAdmin)
            IconButton(
              tooltip: 'Admin',
              onPressed: () => context.push('/admin'),
              icon: const Icon(Icons.admin_panel_settings_outlined),
            ),
          if (auth.loggedIn)
            PopupMenuButton<String>(
              tooltip: auth.user!.displayName,
              icon: const Icon(Icons.account_circle_outlined),
              onSelected: (v) {
                if (v == 'account') context.push('/account');
                if (v == 'logout') ref.read(authProvider.notifier).logout();
              },
              itemBuilder: (_) => [
                PopupMenuItem(enabled: false, child: Text(auth.user!.email)),
                const PopupMenuItem(value: 'account', child: Text('Account')),
                const PopupMenuItem(value: 'logout', child: Text('Log out')),
              ],
            )
          else
            TextButton(onPressed: () => context.push('/login'), child: const Text('Log in')),
          const SizedBox(width: 8),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await ref.read(progressRepositoryProvider).sync();
          ref.invalidate(catalogProvider);
          await ref.read(catalogProvider.future);
        },
        child: catalog.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ListView(children: [
            const SizedBox(height: 120),
            Center(child: Text('Couldn\'t load puzzles', style: Fonts.serif(size: 22))),
            Padding(padding: const EdgeInsets.all(16), child: Text('$e', textAlign: TextAlign.center)),
            Center(
              child: OutlinedButton(onPressed: () => ref.invalidate(catalogProvider), child: const Text('Try again')),
            ),
          ]),
          data: (catalog) => _HomeBody(catalog: catalog),
        ),
      ),
    );
  }
}

class _HomeBody extends ConsumerWidget {
  const _HomeBody({required this.catalog});

  final Catalog catalog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(progressMapProvider).value ?? const {};
    final levels = ref.watch(levelsProvider);
    final categories = catalog.categories.where((c) => catalog.inCategory(c.slug).isNotEmpty).toList();
    final width = MediaQuery.sizeOf(context).width;
    final columns = width >= 1100 ? 3 : (width >= 700 ? 2 : 1);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (catalog.offline)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text('Offline — showing saved puzzles.',
                      style: Fonts.sans(size: 13, color: Palette.muted), textAlign: TextAlign.center),
                ),
              if (catalog.today != null)
                _TodayHero(puzzle: catalog.today!, progress: progress[catalog.today!.id])
              else
                const _EmptyHero(),
              const SizedBox(height: 28),
              if (levels != null) _LevelStrip(levels: levels),
              const SizedBox(height: 20),
              Text('Categories', style: Fonts.serif(size: 24)),
              const SizedBox(height: 12),
              GridView.count(
                crossAxisCount: columns,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: columns == 1 ? 2.6 : 1.9,
                children: [
                  for (final c in categories)
                    _CategoryCard(
                      category: c,
                      puzzles: catalog.inCategory(c.slug),
                      progress: progress,
                      levels: levels,
                    ),
                ],
              ),
            ]),
          ),
        ),
      ],
    );
  }
}

class _TodayHero extends StatelessWidget {
  const _TodayHero({required this.puzzle, required this.progress});

  final PuzzleSummary puzzle;
  final ProgressEntry? progress;

  @override
  Widget build(BuildContext context) {
    final date = DateTime.tryParse(puzzle.publishDate ?? '');
    final solved = progress?.completed ?? false;
    final started = !solved && (progress?.percentFilled ?? 0) > 0;
    return Container(
      decoration: BoxDecoration(
        color: Palette.paper,
        border: Border.all(color: Palette.ink, width: 2),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(24),
      child: Row(
        children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('TODAY\'S PUZZLE',
                  style: Fonts.sans(size: 12, weight: FontWeight.w700, color: Palette.muted).copyWith(letterSpacing: 1.5)),
              const SizedBox(height: 6),
              Text(puzzle.title, style: Fonts.display(size: 34)),
              const SizedBox(height: 6),
              Text(
                [
                  if (date != null) DateFormat('EEEE, MMMM d, y').format(date),
                  if (puzzle.author.isNotEmpty) 'By ${puzzle.author}',
                ].join(' · '),
                style: Fonts.sans(size: 14, color: Palette.muted),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                DifficultyBadge(puzzle.difficulty),
                Text(puzzle.sizeLabel, style: Fonts.sans(size: 12, color: Palette.muted)),
              ]),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () => context.push('/puzzle/${puzzle.id}'),
                icon: Icon(solved ? Icons.check : Icons.play_arrow),
                label: Text(solved
                    ? 'Solved in ${formatDuration(progress!.timeSeconds)}'
                    : (started ? 'Continue (${progress!.percentFilled}%)' : 'Play')),
              ),
            ]),
          ),
          if (MediaQuery.sizeOf(context).width > 560) ...[
            const SizedBox(width: 24),
            const _MiniGridArt(),
          ],
        ],
      ),
    );
  }
}

/// Decorative grid motif for the hero card.
class _MiniGridArt extends StatelessWidget {
  const _MiniGridArt();

  static const _pattern = ['#...', '....', '....', '...#'];

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 120,
      height: 120,
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border.all(color: Palette.ink, width: 3)),
        child: Column(children: [
          for (var r = 0; r < 4; r++)
            Expanded(
              child: Row(children: [
                for (var c = 0; c < 4; c++)
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: _pattern[r][c] == '#'
                            ? Palette.ink
                            : (r == 1 ? (c == 1 ? Palette.selected : Palette.activeWord) : Palette.paper),
                        border: Border.all(color: Palette.gridLine, width: 0.5),
                      ),
                    ),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}

class _EmptyHero extends StatelessWidget {
  const _EmptyHero();

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('No puzzle is published for today yet. Try a category below.',
              style: Fonts.serif(size: 18, weight: FontWeight.w400)),
        ),
      );
}

class _LevelStrip extends StatelessWidget {
  const _LevelStrip({required this.levels});

  final Levels levels;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Levels', style: Fonts.serif(size: 18)),
        for (final d in Difficulty.values)
          Tooltip(
            message: levels.isUnlocked(d)
                ? '${levels.solvedByDifficulty[d] ?? 0} of ${levels.availableByDifficulty[d] ?? 0} solved'
                : 'Solve ${levels.remainingFor(d)} more ${d.previous!.label} puzzle(s) to unlock',
            child: DifficultyBadge(d, locked: !levels.isUnlocked(d)),
          ),
      ],
    );
  }
}

class _CategoryCard extends StatelessWidget {
  const _CategoryCard({required this.category, required this.puzzles, required this.progress, required this.levels});

  final Category category;
  final List<PuzzleSummary> puzzles;
  final Map<String, ProgressEntry> progress;
  final Levels? levels;

  @override
  Widget build(BuildContext context) {
    final solved = puzzles.where((p) => progress[p.id]?.completed ?? false).length;
    final difficulties = {for (final p in puzzles) p.difficulty}.toList()..sort((a, b) => a.index.compareTo(b.index));
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/category/${category.slug}'),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(category.name, style: Fonts.serif(size: 20))),
              Text('${puzzles.length}', style: Fonts.sans(size: 13, color: Palette.muted)),
            ]),
            const SizedBox(height: 4),
            Text(category.description, style: Fonts.sans(size: 13, color: Palette.muted), maxLines: 2),
            const Spacer(),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final d in difficulties) DifficultyBadge(d, locked: !(levels?.isUnlocked(d) ?? true)),
            ]),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: puzzles.isEmpty ? 0 : solved / puzzles.length,
                minHeight: 6,
                backgroundColor: const Color(0xFFEDEDED),
                color: Palette.success,
              ),
            ),
            const SizedBox(height: 4),
            Text('$solved of ${puzzles.length} solved', style: Fonts.sans(size: 12, color: Palette.muted)),
          ]),
        ),
      ),
    );
  }
}

class CategoryScreen extends ConsumerWidget {
  const CategoryScreen({super.key, required this.slug});

  final String slug;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.watch(catalogProvider).value;
    final progress = ref.watch(progressMapProvider).value ?? const {};
    final levels = ref.watch(levelsProvider);
    final category = catalog?.categories.where((c) => c.slug == slug).firstOrNull;
    final puzzles = catalog?.inCategory(slug) ?? const <PuzzleSummary>[];
    final sorted = [...puzzles]..sort((a, b) {
        final byLevel = a.difficulty.index.compareTo(b.difficulty.index);
        return byLevel != 0 ? byLevel : (b.publishDate ?? '').compareTo(a.publishDate ?? '');
      });
    return Scaffold(
      appBar: AppBar(title: Text(category?.name ?? 'Puzzles')),
      body: catalog == null
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: sorted.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final p = sorted[i];
                final entry = progress[p.id];
                final playable = levels?.canPlay(p, todayId: catalog.todayId) ?? true;
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Card(
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                        title: Text(p.title, style: Fonts.serif(size: 18)),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                            DifficultyBadge(p.difficulty, locked: !playable),
                            Text(p.sizeLabel, style: Fonts.sans(size: 12, color: Palette.muted)),
                            if (p.publishDate != null)
                              Text(p.publishDate!, style: Fonts.sans(size: 12, color: Palette.muted)),
                          ]),
                        ),
                        trailing: _statusIcon(entry, playable),
                        onTap: playable
                            ? () => context.push('/puzzle/${p.id}')
                            : () => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                                  content: Text(
                                    'Solve ${levels!.remainingFor(p.difficulty)} more '
                                    '${p.difficulty.previous!.label} puzzle(s) to unlock ${p.difficulty.label}.',
                                  ),
                                )),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _statusIcon(ProgressEntry? entry, bool playable) {
    if (!playable) return const Icon(Icons.lock_outline, color: Palette.muted);
    if (entry?.completed ?? false) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        Text(formatDuration(entry!.timeSeconds), style: Fonts.sans(size: 13, color: Palette.muted)),
        const SizedBox(width: 6),
        const Icon(Icons.check_circle, color: Palette.success),
      ]);
    }
    if ((entry?.percentFilled ?? 0) > 0) {
      return SizedBox(
        width: 28,
        height: 28,
        child: CircularProgressIndicator(
          value: entry!.percentFilled / 100,
          strokeWidth: 3,
          backgroundColor: const Color(0xFFEDEDED),
          color: Palette.accent,
        ),
      );
    }
    return const Icon(Icons.chevron_right);
  }
}
