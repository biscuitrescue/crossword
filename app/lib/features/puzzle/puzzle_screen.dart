import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/progress_repository.dart';
import '../../data/providers.dart';
import 'clue_widgets.dart';
import 'game_controller.dart';
import 'game_state.dart';
import 'grid_painter.dart';

class PuzzleScreen extends ConsumerStatefulWidget {
  const PuzzleScreen({super.key, required this.puzzleId});

  final String puzzleId;

  @override
  ConsumerState<PuzzleScreen> createState() => _PuzzleScreenState();
}

class _PuzzleScreenState extends ConsumerState<PuzzleScreen> {
  final _focus = FocusNode(debugLabel: 'puzzle');
  late final AppLifecycleListener _lifecycle;

  GameController get _controller => ref.read(gameProvider(widget.puzzleId).notifier);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () => _controller.setPaused(true),
      onPause: () => _controller.setPaused(true),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final game = ref.read(gameProvider(widget.puzzleId)).value;
    if (game == null) return KeyEventResult.ignored;
    final c = _controller;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final ctrlOrMeta = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    final key = event.logicalKey;
    if (ctrlOrMeta) return KeyEventResult.ignored;

    if (shift && key == LogicalKeyboardKey.keyP) {
      c.togglePencil();
      return KeyEventResult.handled;
    }
    if (game.paused) {
      if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.escape) {
        c.setPaused(false);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    switch (key) {
      case LogicalKeyboardKey.arrowLeft:
        c.arrow(Direction.across, -1);
      case LogicalKeyboardKey.arrowRight:
        c.arrow(Direction.across, 1);
      case LogicalKeyboardKey.arrowUp:
        c.arrow(Direction.down, -1);
      case LogicalKeyboardKey.arrowDown:
        c.arrow(Direction.down, 1);
      case LogicalKeyboardKey.tab:
        c.nextClue(backwards: shift);
      case LogicalKeyboardKey.space:
      case LogicalKeyboardKey.enter:
        c.nextClue(backwards: shift);
      case LogicalKeyboardKey.backspace:
        c.backspace();
      case LogicalKeyboardKey.delete:
        c.deleteForward();
      case LogicalKeyboardKey.escape:
        c.setPaused(true);
      default:
        final ch = event.character;
        if (ch != null && RegExp(r'^[a-zA-Z0-9]$').hasMatch(ch)) {
          c.type(ch);
        } else {
          return KeyEventResult.ignored;
        }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(gameProvider(widget.puzzleId));

    ref.listen(gameProvider(widget.puzzleId), (prev, next) {
      final before = prev?.value, after = next.value;
      if (before == null || after == null) return;
      if (!before.completed && after.completed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) showCompletionDialog(context, ref, after);
        });
      } else if (!after.completed && !before.isFilled && after.isFilled && !after.isSolved) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(const SnackBar(content: Text('Almost! At least one square is wrong. Keep trying.')));
      }
    });

    return async.when(
      loading: () => Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('Couldn\'t open this puzzle', style: Fonts.serif(size: 22)),
              const SizedBox(height: 8),
              Text('$e', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => ref.invalidate(gameProvider(widget.puzzleId)),
                child: const Text('Try again'),
              ),
            ]),
          ),
        ),
      ),
      data: (game) => Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Scaffold(
          appBar: _PuzzleAppBar(puzzleId: widget.puzzleId, title: game.puzzle.summary.title),
          body: LayoutBuilder(builder: (context, constraints) {
            final wide = constraints.maxWidth >= 720;
            return wide ? _WideLayout(puzzleId: widget.puzzleId) : _PhoneLayout(puzzleId: widget.puzzleId);
          }),
        ),
      ),
    );
  }
}

class _PuzzleAppBar extends ConsumerWidget implements PreferredSizeWidget {
  const _PuzzleAppBar({required this.puzzleId, required this.title});

  final String puzzleId;
  final String title;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = gameProvider(puzzleId);
    final (elapsed, paused, completed, pencil) = ref.watch(
      provider.select((s) {
        final g = s.value;
        return (g?.elapsed ?? 0, g?.paused ?? false, g?.completed ?? false, g?.pencilMode ?? false);
      }),
    );
    final c = ref.read(provider.notifier);
    final narrow = MediaQuery.sizeOf(context).width < 520;

    Future<void> run(Future<void> Function() action) async {
      try {
        await action();
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
        }
      }
    }

    return AppBar(
      title: narrow ? null : Text(title, overflow: TextOverflow.ellipsis),
      actions: [
        TextButton.icon(
          onPressed: completed ? null : () => c.setPaused(!paused),
          icon: Icon(paused ? Icons.play_arrow : Icons.pause, size: 20, color: Palette.ink),
          label: Text(formatDuration(elapsed),
              style: Fonts.sans(size: 16, weight: FontWeight.w600).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ),
        IconButton(
          tooltip: 'Pencil (Shift+P)',
          isSelected: pencil,
          onPressed: c.togglePencil,
          style: IconButton.styleFrom(backgroundColor: pencil ? Palette.selected : null),
          icon: const Icon(Icons.edit_outlined),
        ),
        PopupMenuButton<HintScope>(
          tooltip: 'Check',
          enabled: !completed,
          icon: const Icon(Icons.spellcheck),
          onSelected: c.check,
          itemBuilder: (_) => const [
            PopupMenuItem(value: HintScope.letter, child: Text('Check letter')),
            PopupMenuItem(value: HintScope.word, child: Text('Check word')),
            PopupMenuItem(value: HintScope.puzzle, child: Text('Check puzzle')),
          ],
        ),
        PopupMenuButton<HintScope>(
          tooltip: 'Reveal',
          enabled: !completed,
          icon: const Icon(Icons.visibility_outlined),
          onSelected: (scope) async {
            if (scope == HintScope.puzzle &&
                !await _confirm(context, 'Reveal the whole puzzle?', 'This fills in every answer.')) {
              return;
            }
            await run(() => c.reveal(scope));
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: HintScope.letter, child: Text('Reveal letter')),
            PopupMenuItem(value: HintScope.word, child: Text('Reveal word')),
            PopupMenuItem(value: HintScope.puzzle, child: Text('Reveal puzzle')),
          ],
        ),
        PopupMenuButton<String>(
          tooltip: 'More',
          onSelected: (v) async {
            switch (v) {
              case 'word':
                c.clear(HintScope.word);
              case 'puzzle':
                c.clear(HintScope.puzzle);
              case 'reset':
                if (await _confirm(context, 'Start over?', 'Clears every square, hint and the timer.')) c.reset();
              case 'help':
                if (context.mounted) _showShortcuts(context);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'word', child: Text('Clear word')),
            PopupMenuItem(value: 'puzzle', child: Text('Clear puzzle')),
            PopupMenuItem(value: 'reset', child: Text('Reset puzzle and timer')),
            PopupMenuDivider(),
            PopupMenuItem(value: 'help', child: Text('Keyboard shortcuts')),
          ],
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

Future<bool> _confirm(BuildContext context, String title, String body) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continue')),
        ],
      ),
    ) ??
    false;

void _showShortcuts(BuildContext context) {
  const rows = [
    ('A–Z', 'Fill the selected square'),
    ('Arrows', 'Move, or turn when crossing direction'),
    ('Tab / Space / Enter', 'Next clue (Shift: previous)'),
    ('Backspace / Delete', 'Erase'),
    ('Shift + P', 'Toggle pencil'),
    ('Esc', 'Pause'),
    ('Click selected square', 'Switch Across/Down'),
  ];
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Keyboard shortcuts'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final (k, v) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              SizedBox(width: 170, child: Text(k, style: Fonts.sans(size: 14, weight: FontWeight.w700))),
              Expanded(child: Text(v)),
            ]),
          ),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
    ),
  );
}

/// Grid with pause overlay; shared by both layouts.
class _GridArea extends ConsumerWidget {
  const _GridArea({required this.puzzleId});

  final String puzzleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = gameProvider(puzzleId);
    ref.watch(provider.select((s) => boardKey(s.value!)));
    final game = ref.read(provider).value!;
    final c = ref.read(provider.notifier);
    final puzzle = game.puzzle;
    final cells = [
      for (var i = 0; i < puzzle.cellCount; i++)
        CellView(
          block: puzzle.isBlock(i),
          letter: game.letters[i],
          number: game.index.numbers[i],
          pencil: game.pencil.contains(i),
          revealed: game.revealed.contains(i),
          incorrect: game.incorrect.contains(i),
          verified: game.verified.contains(i),
        ),
    ];
    return Stack(
      alignment: Alignment.center,
      children: [
        CrosswordGrid(
          columns: puzzle.width,
          rows: puzzle.height,
          cells: cells,
          cursor: game.completed ? null : game.cursor,
          highlighted: game.completed ? const {} : game.activeCells,
          hideLetters: game.paused,
          onTapCell: c.tapCell,
          onSwipe: (horizontal, delta) => c.arrow(horizontal ? Direction.across : Direction.down, delta),
          semanticLabel: '${puzzle.summary.title}, ${puzzle.width} by ${puzzle.height} crossword',
        ),
        if (game.paused)
          Positioned.fill(
            child: Container(
              color: Palette.paper.withValues(alpha: 0.96),
              alignment: Alignment.center,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('Paused', style: Fonts.serif(size: 28)),
                const SizedBox(height: 16),
                FilledButton(onPressed: () => c.setPaused(false), child: const Text('Resume')),
              ]),
            ),
          ),
      ],
    );
  }
}

class _PhoneLayout extends ConsumerWidget {
  const _PhoneLayout({required this.puzzleId});

  final String puzzleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = gameProvider(puzzleId);
    final (clue, pencil, completed) = ref.watch(provider.select((s) {
      final g = s.value!;
      return (g.currentClue, g.pencilMode, g.completed);
    }));
    final c = ref.read(provider.notifier);
    return Column(
      children: [
        Expanded(
          child: Center(
            child: Padding(padding: const EdgeInsets.all(8), child: _GridArea(puzzleId: puzzleId)),
          ),
        ),
        ClueBar(
          clue: clue,
          onPrev: () => c.nextClue(backwards: true),
          onNext: c.nextClue,
          onToggle: () {
            final g = ref.read(provider).value;
            if (g != null) c.tapCell(g.cursor);
          },
        ),
        if (completed)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton(onPressed: () => context.go('/'), child: const Text('Back to puzzles')),
            ),
          )
        else
          CrosswordKeyboard(
            onLetter: c.type,
            onBackspace: c.backspace,
            pencilMode: pencil,
            onTogglePencil: c.togglePencil,
          ),
      ],
    );
  }
}

class _WideLayout extends ConsumerWidget {
  const _WideLayout({required this.puzzleId});

  final String puzzleId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = gameProvider(puzzleId);
    ref.watch(provider.select((s) => boardKey(s.value!)));
    final game = ref.read(provider).value!;
    final c = ref.read(provider.notifier);
    final active = game.currentClue;
    final crossing = game.index.clueAt(game.cursor, (active?.direction ?? game.direction).other);
    final summary = game.puzzle.summary;

    Widget list(Direction d) => ClueList(
          direction: d,
          clues: game.puzzle.clues(d),
          active: active,
          crossing: crossing,
          isFilled: game.clueFilled,
          onTap: c.selectClue,
        );

    return LayoutBuilder(builder: (context, constraints) {
      final twoColumns = constraints.maxWidth >= 1100;
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 5,
              child: Column(children: [
                Container(
                  color: Palette.clueHighlight,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  width: double.infinity,
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: '${active?.label ?? ''}  ', style: Fonts.sans(size: 17, weight: FontWeight.w700)),
                    TextSpan(text: active?.text ?? '', style: Fonts.sans(size: 17)),
                  ])),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      // Keep minis from ballooning on big screens.
                      constraints: BoxConstraints(maxWidth: game.puzzle.width * 88.0),
                      child: _GridArea(puzzleId: puzzleId),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  DifficultyBadge(summary.difficulty),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      [if (summary.author.isNotEmpty) 'By ${summary.author}', summary.publishDate ?? '']
                          .where((s) => s.isNotEmpty)
                          .join(' · '),
                      style: Fonts.sans(size: 13, color: Palette.muted),
                    ),
                  ),
                  if (game.completed)
                    FilledButton(onPressed: () => context.go('/'), child: const Text('Back to puzzles')),
                ]),
              ]),
            ),
            const SizedBox(width: 24),
            Expanded(
              flex: twoColumns ? 5 : 3,
              child: Card(
                clipBehavior: Clip.antiAlias,
                child: twoColumns
                    ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Expanded(child: list(Direction.across)),
                        const VerticalDivider(width: 1),
                        Expanded(child: list(Direction.down)),
                      ])
                    : Column(children: [
                        Expanded(child: list(Direction.across)),
                        const Divider(height: 1),
                        Expanded(child: list(Direction.down)),
                      ]),
              ),
            ),
          ],
        ),
      );
    });
  }
}

/// Completion screen with time, hints and streak (server streak when logged
/// in, otherwise computed from local solves).
Future<void> showCompletionDialog(BuildContext context, WidgetRef ref, GameState game) {
  final repo = ref.read(progressRepositoryProvider);
  final db = ref.read(databaseProvider);
  final loggedIn = ref.read(authProvider).loggedIn;
  final streak = () async {
    if (loggedIn) {
      await repo.sync().timeout(const Duration(seconds: 6), onTimeout: () {});
      final server = await repo.serverStreak();
      if (server != null) return server;
    }
    return localStreak(await db.allProgress());
  }();

  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 32, 28, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.emoji_events_outlined, size: 48, color: Palette.selected),
            const SizedBox(height: 12),
            Text('Congratulations!', style: Fonts.display(size: 30)),
            const SizedBox(height: 6),
            Text('You solved ${game.puzzle.summary.title}.', style: Fonts.sans(size: 15, color: Palette.muted)),
            const SizedBox(height: 24),
            FutureBuilder(
              future: streak,
              builder: (context, snap) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _Stat(label: 'Time', value: formatDuration(game.elapsed)),
                  _Stat(label: 'Hints used', value: '${game.hintsUsed}'),
                  _Stat(label: 'Streak', value: snap.hasData ? '${snap.data!.current}' : '…'),
                ],
              ),
            ),
            const SizedBox(height: 28),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    context.go('/stats');
                  },
                  child: const Text('Stats'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    context.go('/');
                  },
                  child: const Text('More puzzles'),
                ),
              ),
            ]),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Admire the grid')),
          ]),
        ),
      ),
    ),
  );
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(children: [
        Text(value, style: Fonts.serif(size: 26)),
        const SizedBox(height: 2),
        Text(label, style: Fonts.sans(size: 12, color: Palette.muted)),
      ]);
}

/// Everything the board depends on except the timer. Collections are
/// compared by identity, which only changes when GameState edits them, so
/// timer ticks don't rebuild the grid.
Object boardKey(GameState g) => (
      g.letters,
      g.pencil,
      g.revealed,
      g.incorrect,
      g.verified,
      g.cursor,
      g.direction,
      g.paused,
      g.completed,
      g.pencilMode,
    );
