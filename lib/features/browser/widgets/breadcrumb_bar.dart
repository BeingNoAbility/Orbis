import 'package:material_ui/material_ui.dart';

/// Clickable path breadcrumb: every ancestor segment jumps to that directory.
class BreadcrumbBar extends StatelessWidget {
  /// Creates the bar.
  const BreadcrumbBar({
    required this.path,
    required this.onNavigate,
    this.onRefresh,
    super.key,
  });

  /// Absolute virtual path currently displayed.
  final String path;

  /// Called with the absolute path of the clicked segment.
  final ValueChanged<String> onNavigate;

  /// Optional refresh callback rendered as a trailing icon button.
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final segments = path
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    final children = <Widget>[
      _Crumb(
        label: 'Home',
        icon: Icons.storage_outlined,
        onTap: () => onNavigate('/'),
        isLast: segments.isEmpty,
      ),
    ];
    var accumulated = '';
    for (var index = 0; index < segments.length; index += 1) {
      accumulated = '$accumulated/${segments[index]}';
      final target = accumulated;
      final isLast = index == segments.length - 1;
      children
        ..add(
          Icon(
            Icons.chevron_right,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        )
        ..add(
          _Crumb(
            label: segments[index],
            onTap: () => onNavigate(target),
            isLast: isLast,
          ),
        );
    }
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: children),
          ),
        ),
        if (onRefresh != null)
          IconButton(
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh, size: 20),
            tooltip: 'Refresh',
            visualDensity: VisualDensity.compact,
          ),
      ],
    );
  }
}

class _Crumb extends StatelessWidget {
  const _Crumb({
    required this.label,
    required this.onTap,
    required this.isLast,
    this.icon,
  });

  final String label;
  final VoidCallback onTap;
  final bool isLast;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = isLast
        ? theme.colorScheme.onSurface
        : theme.colorScheme.primary;
    return InkWell(
      onTap: isLast ? null : onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: color,
                fontWeight: isLast ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
