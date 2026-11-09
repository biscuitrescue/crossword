import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';

const defaultCategories = [
  ('daily', 'Daily'),
  ('mini', 'Mini 5x5'),
  ('midi', 'Midi 9x9'),
  ('sunday', 'Sunday 15x15'),
  ('themed', 'Themed'),
  ('science', 'Science'),
  ('movies', 'Movies'),
  ('tech', 'Tech'),
];

final adminCategoriesProvider = FutureProvider<List<(String, String)>>((ref) async {
  final cats = await ref.watch(apiClientProvider).categories();
  return [for (final c in cats) (c.slug, c.name)];
});

Future<bool> confirmDialog(BuildContext context, String title, String body, {String action = 'Continue'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
        ],
      ),
    ) ??
    false;

/// Flattens the server's validation details into one readable line.
String describeApiError(ApiError e) {
  final details = e.details;
  if (details is Map) {
    final report = details['report'];
    if (report is Map && report['errors'] is List) {
      final msgs = [for (final err in report['errors'] as List) (err as Map)['message']];
      return '${details['message'] ?? e.message}: ${msgs.take(3).join('; ')}';
    }
    if (details['errors'] is List) {
      final items = [
        for (final err in details['errors'] as List)
          '#${(err as Map)['index']} ${err['title'] ?? ''}: ${(err['error'] as Map?)?['message'] ?? ''}',
      ];
      return 'Import failed — ${items.take(3).join('; ')}';
    }
    if (details['message'] != null) return '${details['message']}';
  }
  return e.message;
}

/// Saves JSON to a file on desktop/mobile; on web, where a save dialog isn't
/// available, copies it to the clipboard instead.
Future<String> exportJson(String suggestedName, Object data) async {
  final text = const JsonEncoder.withIndent('  ').convert(data);
  if (kIsWeb) {
    await Clipboard.setData(ClipboardData(text: text));
    return 'Copied JSON to the clipboard.';
  }
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: const [XTypeGroup(label: 'JSON', extensions: ['json'])],
  );
  if (location == null) return 'Export cancelled.';
  await XFile.fromData(Uint8List.fromList(utf8.encode(text)), mimeType: 'application/json', name: suggestedName)
      .saveTo(location.path);
  return 'Saved ${location.path}.';
}

/// Picks a JSON file (works on web and desktop).
Future<Object?> pickJsonFile() async {
  final file = await openFile(acceptedTypeGroups: const [XTypeGroup(label: 'JSON', extensions: ['json'])]);
  if (file == null) return null;
  return jsonDecode(await file.readAsString());
}

/// Navigation shell for the admin area: rail on wide screens, drawer on narrow.
class AdminShell extends StatelessWidget {
  const AdminShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  static const _items = [
    ('/admin', Icons.dashboard_outlined, 'Dashboard'),
    ('/admin/puzzles', Icons.grid_on, 'Puzzles'),
    ('/admin/calendar', Icons.calendar_month_outlined, 'Calendar'),
  ];

  int get _index {
    if (location.startsWith('/admin/calendar')) return 2;
    if (location.startsWith('/admin/puzzles')) return 1;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final rail = NavigationRail(
      selectedIndex: _index,
      labelType: NavigationRailLabelType.all,
      backgroundColor: Palette.paper,
      leading: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: IconButton(tooltip: 'Back to app', onPressed: () => context.go('/'), icon: const Icon(Icons.home_outlined)),
      ),
      onDestinationSelected: (i) => context.go(_items[i].$1),
      destinations: [
        for (final (_, icon, label) in _items) NavigationRailDestination(icon: Icon(icon), label: Text(label)),
      ],
    );
    if (wide) {
      return Row(children: [rail, const VerticalDivider(width: 1), Expanded(child: child)]);
    }
    return Column(children: [
      Expanded(child: child),
      NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => context.go(_items[i].$1),
        destinations: [for (final (_, icon, label) in _items) NavigationDestination(icon: Icon(icon), label: label)],
      ),
    ]);
  }
}

class StatusChip extends StatelessWidget {
  const StatusChip(this.status, {super.key});

  final PuzzleStatus status;

  @override
  Widget build(BuildContext context) {
    final color = switch (status) {
      PuzzleStatus.draft => Palette.muted,
      PuzzleStatus.scheduled => Palette.accent,
      PuzzleStatus.published => Palette.success,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
      child: Text(status.label, style: Fonts.sans(size: 11, weight: FontWeight.w600, color: color)),
    );
  }
}
