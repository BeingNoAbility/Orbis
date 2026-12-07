import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Windows Explorer-style breadcrumb address bar:
/// - Click any ancestor segment to jump directly to that directory.
/// - Click the edit button (or empty trailing space) to type an absolute path
///   directly and press Enter to navigate.
class BreadcrumbBar extends StatefulWidget {
  /// Creates the bar.
  const BreadcrumbBar({
    required this.path,
    required this.onNavigate,
    this.onRefresh,
    this.rootLabel = 'Home',
    this.hubLabel,
    this.onOpenHub,
    super.key,
  });

  /// Absolute virtual path currently displayed.
  final String path;

  /// Called with the absolute path of the clicked segment or typed path.
  final ValueChanged<String> onNavigate;

  /// Optional refresh callback rendered as a trailing icon button.
  final VoidCallback? onRefresh;

  /// Localized label for the root directory (or active site name).
  final String rootLabel;

  /// Optional top-level hub label shown to the left of [rootLabel] (e.g. "全部位置").
  final String? hubLabel;

  /// Invoked when the user clicks [hubLabel].
  final VoidCallback? onOpenHub;

  @override
  State<BreadcrumbBar> createState() => _BreadcrumbBarState();
}

class _BreadcrumbBarState extends State<BreadcrumbBar> {
  bool _editing = false;
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  late final FocusNode _escapeKeyNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.path);
    _focusNode = FocusNode(debugLabel: 'address-bar');
    _escapeKeyNode = FocusNode(
      debugLabel: 'address-bar-escape',
      skipTraversal: true,
    );
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant BreadcrumbBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path && !_editing) {
      _controller.text = widget.path;
    }
  }

  @override
  void dispose() {
    _focusNode
      ..removeListener(_onFocusChange)
      ..dispose();
    _escapeKeyNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus && _editing) {
      setState(() => _editing = false);
    }
  }

  void _startEditing() {
    _controller.text = widget.path;
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  void _submit(String raw) {
    var target = raw.trim();
    if (target.isEmpty) target = '/';
    if (!target.startsWith('/')) target = '/$target';
    setState(() => _editing = false);
    widget.onNavigate(target);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_editing) {
      return KeyboardListener(
        focusNode: _escapeKeyNode,
        onKeyEvent: (event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            setState(() => _editing = false);
          }
        },
        child: SizedBox(
          height: 34,
          child: TextField(
            controller: _controller,
            focusNode: _focusNode,
            style: theme.textTheme.bodySmall,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.folder_open, size: 16),
              contentPadding: const EdgeInsets.symmetric(vertical: 4),
              suffixIcon: IconButton(
                tooltip: 'Cancel',
                iconSize: 16,
                onPressed: () => setState(() => _editing = false),
                icon: const Icon(Icons.close),
              ),
            ),
            onSubmitted: _submit,
          ),
        ),
      );
    }

    final segments = widget.path
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    final children = <Widget>[
      if (widget.hubLabel != null && widget.onOpenHub != null) ...[
        _Crumb(
          label: widget.hubLabel!,
          icon: Icons.hub_outlined,
          onTap: widget.onOpenHub!,
          isLast: false,
        ),
        Icon(
          Icons.chevron_right,
          size: 16,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ],
      _Crumb(
        label: widget.rootLabel,
        icon: Icons.storage_outlined,
        onTap: () => widget.onNavigate('/'),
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
            onTap: () => widget.onNavigate(target),
            isLast: isLast,
          ),
        );
    }

    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: AppTheme.panelSurface(context).withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: AppTheme.hairline(context)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showEditBtn = constraints.maxWidth >= 104;
          final showRefreshBtn =
              widget.onRefresh != null && constraints.maxWidth >= 76;
          return Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: children),
                ),
              ),
              if (showEditBtn)
                IconButton(
                  onPressed: _startEditing,
                  icon: const Icon(Icons.edit_outlined, size: 15),
                  tooltip: 'Edit path',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 26,
                    minHeight: 26,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
              if (showRefreshBtn)
                IconButton(
                  onPressed: widget.onRefresh,
                  icon: const Icon(Icons.refresh, size: 17),
                  tooltip: 'Refresh',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 26,
                    minHeight: 26,
                  ),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          );
        },
      ),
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
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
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
