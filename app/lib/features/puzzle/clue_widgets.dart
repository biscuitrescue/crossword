import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/theme.dart';

/// One direction's clues. The active clue is highlighted and scrolled into
/// view; the crossing clue gets a softer highlight.
class ClueList extends StatefulWidget {
  const ClueList({
    super.key,
    required this.direction,
    required this.clues,
    required this.active,
    required this.crossing,
    required this.isFilled,
    required this.onTap,
  });

  final Direction direction;
  final List<Clue> clues;
  final Clue? active;
  final Clue? crossing;
  final bool Function(Clue) isFilled;
  final ValueChanged<Clue> onTap;

  @override
  State<ClueList> createState() => _ClueListState();
}

class _ClueListState extends State<ClueList> {
  final _keys = <int, GlobalKey>{};

  GlobalKey _keyFor(Clue c) => _keys.putIfAbsent(c.number, GlobalKey.new);

  @override
  void didUpdateWidget(ClueList old) {
    super.didUpdateWidget(old);
    final target = widget.active?.direction == widget.direction ? widget.active : widget.crossing;
    final oldTarget = old.active?.direction == old.direction ? old.active : old.crossing;
    if (target != null && target != oldTarget) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _keys[target.number]?.currentContext;
        if (ctx != null && ctx.mounted) {
          Scrollable.ensureVisible(ctx, alignment: 0.3, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
          child: Text(widget.direction.label.toUpperCase(),
              style: Fonts.sans(size: 13, weight: FontWeight.w700, color: Palette.ink).copyWith(letterSpacing: 1.2)),
        ),
        const Divider(),
        Expanded(
          child: ListView.builder(
            itemCount: widget.clues.length,
            itemBuilder: (context, i) {
              final clue = widget.clues[i];
              final isActive = clue == widget.active;
              final isCrossing = clue == widget.crossing;
              return Material(
                key: _keyFor(clue),
                color: isActive ? Palette.clueHighlight : Colors.transparent,
                child: InkWell(
                  onTap: () => widget.onTap(clue),
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(
                          color: isActive ? Palette.activeWord : (isCrossing ? Palette.clueHighlight : Colors.transparent),
                          width: 5,
                        ),
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 30,
                          child: Text('${clue.number}',
                              textAlign: TextAlign.right, style: Fonts.sans(size: 15, weight: FontWeight.w700)),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            clue.text,
                            style: Fonts.sans(size: 15, color: widget.isFilled(clue) ? Palette.muted : Palette.ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Phone clue bar: current clue with previous/next arrows. Tapping the
/// text flips direction.
class ClueBar extends StatelessWidget {
  const ClueBar({super.key, required this.clue, required this.onPrev, required this.onNext, required this.onToggle});

  final Clue? clue;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Palette.clueHighlight,
      constraints: const BoxConstraints(minHeight: 56),
      child: Row(
        children: [
          IconButton(onPressed: onPrev, icon: const Icon(Icons.chevron_left), tooltip: 'Previous clue'),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: '${clue?.label ?? ''}  ', style: Fonts.sans(size: 15, weight: FontWeight.w700)),
                    TextSpan(text: clue?.text ?? '', style: Fonts.sans(size: 15)),
                  ]),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          IconButton(onPressed: onNext, icon: const Icon(Icons.chevron_right), tooltip: 'Next clue'),
        ],
      ),
    );
  }
}

/// Custom on-screen keyboard for phones, so the system keyboard never
/// covers the grid.
class CrosswordKeyboard extends StatelessWidget {
  const CrosswordKeyboard({
    super.key,
    required this.onLetter,
    required this.onBackspace,
    required this.pencilMode,
    required this.onTogglePencil,
  });

  final ValueChanged<String> onLetter;
  final VoidCallback onBackspace;
  final bool pencilMode;
  final VoidCallback onTogglePencil;

  static const _rows = ['QWERTYUIOP', 'ASDFGHJKL', 'ZXCVBNM'];

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFEDEDED),
      padding: const EdgeInsets.fromLTRB(3, 6, 3, 6),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var r = 0; r < _rows.length; r++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    if (r == 1) const Spacer(flex: 1),
                    if (r == 2)
                      _Key(
                        flex: 3,
                        onTap: onTogglePencil,
                        color: pencilMode ? Palette.selected : null,
                        semantics: pencilMode ? 'Pencil on' : 'Pencil off',
                        child: const Icon(Icons.edit_outlined, size: 20),
                      ),
                    for (final ch in _rows[r].split(''))
                      _Key(flex: 2, onTap: () => onLetter(ch), semantics: ch, child: Text(ch, style: Fonts.sans(size: 18, weight: FontWeight.w500))),
                    if (r == 1) const Spacer(flex: 1),
                    if (r == 2)
                      _Key(
                        flex: 3,
                        onTap: onBackspace,
                        semantics: 'Backspace',
                        child: const Icon(Icons.backspace_outlined, size: 20),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.flex, required this.onTap, required this.child, required this.semantics, this.color});

  final int flex;
  final VoidCallback onTap;
  final Widget child;
  final String semantics;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2.5),
        child: Semantics(
          button: true,
          label: semantics,
          child: Material(
            color: color ?? Palette.paper,
            borderRadius: BorderRadius.circular(5),
            elevation: 0.5,
            child: InkWell(
              borderRadius: BorderRadius.circular(5),
              onTap: onTap,
              child: SizedBox(height: 46, child: Center(child: child)),
            ),
          ),
        ),
      ),
    );
  }
}
