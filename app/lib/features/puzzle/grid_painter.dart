import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/theme.dart';

/// What to draw in one cell. Shared by the player grid and the admin editor.
class CellView {
  const CellView({
    required this.block,
    this.letter = '',
    this.number,
    this.pencil = false,
    this.revealed = false,
    this.incorrect = false,
    this.verified = false,
  });

  final bool block;
  final String letter;
  final int? number;
  final bool pencil;
  final bool revealed;
  final bool incorrect;
  final bool verified;
}

/// Loads the graphite-grain shader; null if the platform can't compile it,
/// in which case pencil letters fall back to flat gray.
final pencilShaderProvider = FutureProvider<ui.FragmentProgram?>((ref) async {
  try {
    return await ui.FragmentProgram.fromAsset('shaders/pencil.frag');
  } catch (_) {
    return null;
  }
});

/// NYT-style grid: thick black frame, thin gray rules, black blocks, clue
/// numbers top-left, yellow cursor and light-blue active word.
class CrosswordPainter extends CustomPainter {
  CrosswordPainter({
    required this.columns,
    required this.rows,
    required this.cells,
    this.cursor,
    this.highlighted = const {},
    this.pencilProgram,
    this.hideLetters = false,
    this.blockColor = Palette.ink,
    this.revision = 0,
  });

  final int columns;
  final int rows;
  final List<CellView> cells;
  final int? cursor;
  final Set<int> highlighted;
  final ui.FragmentProgram? pencilProgram;
  final bool hideLetters;
  final Color blockColor;

  /// Bumped to force a repaint, e.g. after web fonts load.
  final int revision;

  static double cellSizeFor(Size size, int columns, int rows) =>
      math.min(size.width / columns, size.height / rows);

  @override
  void paint(Canvas canvas, Size size) {
    final cell = cellSizeFor(size, columns, rows);
    final gridW = cell * columns, gridH = cell * rows;
    final fill = Paint();

    canvas.drawRect(Rect.fromLTWH(0, 0, gridW, gridH), fill..color = Palette.paper);

    for (var i = 0; i < cells.length; i++) {
      final r = i ~/ columns, c = i % columns;
      final rect = Rect.fromLTWH(c * cell, r * cell, cell, cell);
      final view = cells[i];
      if (view.block) {
        canvas.drawRect(rect, fill..color = blockColor);
        continue;
      }
      if (i == cursor) {
        canvas.drawRect(rect, fill..color = Palette.selected);
      } else if (highlighted.contains(i)) {
        canvas.drawRect(rect, fill..color = Palette.activeWord);
      }
    }

    // Thin inner rules.
    final rule = Paint()
      ..color = Palette.gridLine
      ..strokeWidth = math.max(0.75, cell * 0.025);
    for (var c = 1; c < columns; c++) {
      canvas.drawLine(Offset(c * cell, 0), Offset(c * cell, gridH), rule);
    }
    for (var r = 1; r < rows; r++) {
      canvas.drawLine(Offset(0, r * cell), Offset(gridW, r * cell), rule);
    }

    for (var i = 0; i < cells.length; i++) {
      final view = cells[i];
      if (view.block) continue;
      final r = i ~/ columns, c = i % columns;
      final rect = Rect.fromLTWH(c * cell, r * cell, cell, cell);
      if (view.number != null) _paintNumber(canvas, rect, view.number!);
      if (hideLetters) continue;
      if (view.revealed) _paintRevealMark(canvas, rect);
      if (view.letter.isNotEmpty) _paintLetter(canvas, rect, view, i);
      if (view.incorrect) _paintIncorrect(canvas, rect);
    }

    // Thick outer frame, drawn inside the bounds.
    final frame = (cell * 0.05).clamp(2.0, 4.0);
    canvas.drawRect(
      Rect.fromLTWH(frame / 2, frame / 2, gridW - frame, gridH - frame),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = frame
        ..color = Palette.ink,
    );
  }

  void _paintNumber(Canvas canvas, Rect rect, int number) {
    final tp = TextPainter(
      text: TextSpan(
        text: '$number',
        style: GoogleFonts.libreFranklin(fontSize: rect.width * 0.25, fontWeight: FontWeight.w500, color: Palette.ink),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, rect.topLeft + Offset(rect.width * 0.08 + 1, rect.height * 0.04 + 1));
  }

  void _paintLetter(Canvas canvas, Rect rect, CellView view, int index) {
    final size = rect.width;
    final TextStyle style;
    double angle = 0;
    if (view.pencil) {
      final program = pencilProgram;
      Paint? foreground;
      if (program != null) {
        final shader = program.fragmentShader()
          ..setFloat(0, Palette.graphite.r)
          ..setFloat(1, Palette.graphite.g)
          ..setFloat(2, Palette.graphite.b)
          ..setFloat(3, 0.95)
          ..setFloat(4, math.max(0.8, size / 40))
          ..setFloat(5, (index * 0.618) % 1.0);
        foreground = Paint()..shader = shader;
      }
      style = GoogleFonts.caveat(
        fontSize: size * 0.78,
        fontWeight: FontWeight.w600,
        color: foreground == null ? Palette.graphite : null,
        foreground: foreground,
      );
      // Deterministic tilt between roughly -5 and +5 degrees.
      angle = (((index * 7919) % 11) - 5) * math.pi / 180;
    } else {
      final color = view.revealed || view.verified ? Palette.revealed : Palette.ink;
      style = GoogleFonts.libreFranklin(fontSize: size * 0.6, fontWeight: FontWeight.w500, color: color);
    }
    final tp = TextPainter(
      text: TextSpan(text: view.letter, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    // Letters sit slightly below centre to leave room for the number.
    final center = rect.center + Offset(0, size * 0.09);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    if (angle != 0) canvas.rotate(angle);
    tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
    canvas.restore();
  }

  void _paintRevealMark(Canvas canvas, Rect rect) {
    final s = rect.width * 0.28;
    final path = Path()
      ..moveTo(rect.right - s, rect.top)
      ..lineTo(rect.right, rect.top)
      ..lineTo(rect.right, rect.top + s)
      ..close();
    canvas.drawPath(path, Paint()..color = Palette.incorrect);
  }

  void _paintIncorrect(Canvas canvas, Rect rect) {
    canvas.drawLine(
      rect.bottomLeft + Offset(rect.width * 0.1, -rect.height * 0.1),
      rect.topRight + Offset(-rect.width * 0.1, rect.height * 0.1),
      Paint()
        ..color = Palette.incorrect
        ..strokeWidth = math.max(1.5, rect.width * 0.05)
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(CrosswordPainter old) =>
      old.cells != cells ||
      old.cursor != cursor ||
      old.highlighted != highlighted ||
      old.hideLetters != hideLetters ||
      old.pencilProgram != pencilProgram ||
      old.columns != columns ||
      old.rows != rows ||
      old.revision != revision;
}

/// Square-celled grid that reports taps and swipes as cell indices/axes.
class CrosswordGrid extends ConsumerStatefulWidget {
  const CrosswordGrid({
    super.key,
    required this.columns,
    required this.rows,
    required this.cells,
    this.cursor,
    this.highlighted = const {},
    this.hideLetters = false,
    this.onTapCell,
    this.onSwipe,
    this.semanticLabel,
  });

  final int columns;
  final int rows;
  final List<CellView> cells;
  final int? cursor;
  final Set<int> highlighted;
  final bool hideLetters;
  final ValueChanged<int>? onTapCell;

  /// Called with (horizontal?, delta) for a swipe.
  final void Function(bool horizontal, int delta)? onSwipe;
  final String? semanticLabel;

  @override
  ConsumerState<CrosswordGrid> createState() => _CrosswordGridState();
}

class _CrosswordGridState extends ConsumerState<CrosswordGrid> {
  int _fontRevision = 0;

  @override
  void initState() {
    super.initState();
    // Repaint once web fonts arrive so letters switch from the fallback.
    GoogleFonts.pendingFonts([
      GoogleFonts.libreFranklin(),
      GoogleFonts.caveat(),
    ]).then((_) {
      if (mounted) setState(() => _fontRevision++);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final program = ref.watch(pencilShaderProvider).value;
    return AspectRatio(
      aspectRatio: widget.columns / widget.rows,
      child: LayoutBuilder(builder: (context, constraints) {
        final size = constraints.biggest;
        final cell = CrosswordPainter.cellSizeFor(size, widget.columns, widget.rows);
        int? hit(Offset p) {
          final c = (p.dx / cell).floor(), r = (p.dy / cell).floor();
          if (c < 0 || r < 0 || c >= widget.columns || r >= widget.rows) return null;
          return r * widget.columns + c;
        }

        return Semantics(
          label: widget.semanticLabel ?? 'Crossword grid',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final i = hit(d.localPosition);
              if (i != null) widget.onTapCell?.call(i);
            },
            onHorizontalDragEnd: widget.onSwipe == null
                ? null
                : (d) {
                    final v = d.primaryVelocity ?? 0;
                    if (v.abs() > 150) widget.onSwipe!(true, v > 0 ? 1 : -1);
                  },
            onVerticalDragEnd: widget.onSwipe == null
                ? null
                : (d) {
                    final v = d.primaryVelocity ?? 0;
                    if (v.abs() > 150) widget.onSwipe!(false, v > 0 ? 1 : -1);
                  },
            child: CustomPaint(
              size: size,
              painter: CrosswordPainter(
                columns: widget.columns,
                rows: widget.rows,
                cells: widget.cells,
                cursor: widget.cursor,
                highlighted: widget.highlighted,
                pencilProgram: program,
                hideLetters: widget.hideLetters,
                revision: _fontRevision,
              ),
            ),
          ),
        );
      }),
    );
  }
}
