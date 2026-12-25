import 'dart:async';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Custom scroll behavior enabling both touch swipe and desktop mouse-drag
/// horizontal panning on deep-directory breadcrumb bars.
class _BreadcrumbScrollBehavior extends MaterialScrollBehavior {
  const _BreadcrumbScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const <PointerDeviceKind>{
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
}

/// Windows Explorer-style horizontally scrollable breadcrumb address bar:
/// - Auto-scrolls to the trailing (current) folder whenever [path] changes so
///   deep directories never hide the current folder name.
/// - Converts desktop vertical mouse-wheel scrolling into smooth horizontal
///   panning and supports mouse-drag scrolling, with subtle left/right edge
///   fade masks whenever hidden ancestors exist.
/// - Click any ancestor segment to jump directly to that directory.
/// - Optional one-click favorite star for the current folder + path editing.
class BreadcrumbBar extends StatefulWidget {
  /// Creates the bar.
  const BreadcrumbBar({
    required this.path,
    required this.onNavigate,
    this.onRefresh,
    this.rootLabel = 'Home',
    this.rootPath = '/',
    this.hubLabel,
    this.onOpenHub,
    this.compact = false,
    this.allowEdit = true,
    this.isFavorite,
    this.onToggleFavorite,
    this.favoriteTooltip,
    this.crumbBuilder,
    this.touchTargets,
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

  /// Logical root ceiling (e.g. `/storage/emulated/0` on Android local storage).
  /// Tapping the root crumb navigates here instead of escaping to `/`.
  final String rootPath;

  /// Optional top-level hub label shown to the left of [rootLabel] (e.g. "全部位置").
  final String? hubLabel;

  /// Invoked when the user clicks [hubLabel].
  final VoidCallback? onOpenHub;

  /// Renders a borderless compact strip suitable for Split View & Destination Picker.
  final bool compact;

  /// Whether direct text path editing is enabled.
  final bool allowEdit;

  /// Whether the current folder is starred in Favorites (used when [onToggleFavorite] is set).
  final bool? isFavorite;

  /// Optional callback to star/unstar the current folder right from the address bar.
  final VoidCallback? onToggleFavorite;

  /// Optional tooltip for the favorite star button.
  final String? favoriteTooltip;

  /// Optional wrapper applied to each directory breadcrumb chip (root and path
  /// segments, skipping [hubLabel]), e.g. Desktop drag-and-drop targets.
  final Widget Function(BuildContext context, String targetPath, Widget child)?
  crumbBuilder;

  /// Controls 48×48dp touch targets for mobile/touch platforms.
  /// Defaults to `true` on non-compact Android/iOS surfaces and `false` on Desktop.
  final bool? touchTargets;

  @override
  State<BreadcrumbBar> createState() => _BreadcrumbBarState();
}

class _BreadcrumbBarState extends State<BreadcrumbBar> {
  static const _BreadcrumbScrollBehavior _scrollBehavior =
      _BreadcrumbScrollBehavior();

  bool _editing = false;
  bool _showLeftFade = false;
  bool _showRightFade = false;
  bool _pendingScrollToEnd = true;
  bool _pendingAnimateScroll = false;
  late final TextEditingController _controller;
  late final ScrollController _scrollController;
  late final FocusNode _focusNode;
  late final FocusNode _escapeKeyNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.path);
    _scrollController = ScrollController()..addListener(_updateEdgeFades);
    _focusNode = FocusNode(debugLabel: 'address-bar');
    _escapeKeyNode = FocusNode(
      debugLabel: 'address-bar-escape',
      skipTraversal: true,
    );
    _focusNode.addListener(_onFocusChange);
    _scheduleScrollToEnd(animate: false);
  }

  @override
  void didUpdateWidget(covariant BreadcrumbBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      if (!_editing) {
        _controller.text = widget.path;
      }
      _scheduleScrollToEnd(animate: true);
    } else if (oldWidget.rootLabel != widget.rootLabel ||
        oldWidget.hubLabel != widget.hubLabel) {
      _scheduleScrollToEnd(animate: false);
    }
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_updateEdgeFades)
      ..dispose();
    _focusNode
      ..removeListener(_onFocusChange)
      ..dispose();
    _escapeKeyNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _scheduleScrollToEnd({required bool animate}) {
    _pendingScrollToEnd = true;
    _pendingAnimateScroll = animate;
    WidgetsBinding.instance.addPostFrameCallback((_) => _flushScrollToEnd());
  }

  void _flushScrollToEnd() {
    if (!mounted || !_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    if (_pendingScrollToEnd && max > 0) {
      final animate =
          _pendingAnimateScroll && !MediaQuery.disableAnimationsOf(context);
      _pendingScrollToEnd = false;
      _pendingAnimateScroll = false;
      if (animate) {
        unawaited(
          _scrollController.animateTo(
            max,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          ),
        );
      } else {
        _scrollController.jumpTo(max);
      }
    }
    _updateEdgeFades();
  }

  void _updateEdgeFades() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final left = pos.pixels > 2;
    final right = pos.maxScrollExtent - pos.pixels > 2;
    if (left != _showLeftFade || right != _showRightFade) {
      setState(() {
        _showLeftFade = left;
        _showRightFade = right;
      });
    }
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.maxScrollExtent <= 0) return;
    final delta = event.scrollDelta.dx.abs() > event.scrollDelta.dy.abs()
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (delta == 0) return;
    final target = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    if (target != pos.pixels) {
      _scrollController.jumpTo(target);
    }
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus && _editing) {
      setState(() => _editing = false);
    }
  }

  void _startEditing() {
    if (!widget.allowEdit) return;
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

  static String _collapsePathSegments(String raw) {
    final replaced = raw.trim().replaceAll('\\', '/');
    final stack = <String>[];
    for (final seg in replaced.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (stack.isNotEmpty) {
          stack.removeLast();
        }
        continue;
      }
      stack.add(seg);
    }
    return stack.isEmpty ? '/' : '/${stack.join('/')}';
  }

  String get _normalizedRootPath {
    final raw = widget.rootPath.trim();
    if (raw.isEmpty || raw == '/') return '/';
    return normalizeBoundaryPath(raw);
  }

  void _submit(String raw) {
    // Normalize Windows backslash paths (`C:\Users\foo` -> `/C:/Users/foo`),
    // collapse `.`/`..` traversal segments, and enforce the configured root ceiling.
    final trimmed = raw.trim();
    final root = _normalizedRootPath;
    late final String target;
    if (trimmed.isEmpty) {
      target = root;
    } else if (root != '/') {
      final candidate = normalizeBoundaryPath(trimmed);
      target = isPathWithinBoundary(candidate, root) ? candidate : root;
    } else {
      target = _collapsePathSegments(trimmed);
    }
    setState(() => _editing = false);
    widget.onNavigate(target);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final useTouchTargets =
        widget.touchTargets ??
        (!widget.compact &&
            (theme.platform == TargetPlatform.android ||
                theme.platform == TargetPlatform.iOS));
    if (_editing && widget.allowEdit) {
      return _buildEditingField(context, theme, useTouchTargets);
    }

    final scrollStrip = _buildScrollStrip(
      _buildCrumbChildren(context, theme, useTouchTargets),
    );
    final barContent = _buildBarContent(
      context,
      scrollStrip: scrollStrip,
      useTouchTargets: useTouchTargets,
    );

    if (widget.compact && !useTouchTargets) {
      return SizedBox(height: 30, child: barContent);
    }

    return Container(
      constraints: BoxConstraints(minHeight: useTouchTargets ? 50 : 34),
      height: useTouchTargets ? null : 34,
      padding: EdgeInsets.symmetric(horizontal: useTouchTargets ? 4 : 6),
      decoration: widget.compact
          ? null
          : BoxDecoration(
              color: AppTheme.panelSurface(context).withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(color: AppTheme.hairline(context)),
            ),
      child: barContent,
    );
  }

  Widget _buildEditingField(
    BuildContext context,
    ThemeData theme,
    bool useTouchTargets,
  ) {
    final l10n = context.l10n;
    return KeyboardListener(
      focusNode: _escapeKeyNode,
      onKeyEvent: (event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          setState(() => _editing = false);
        }
      },
      child: SizedBox(
        height: useTouchTargets ? 48 : (widget.compact ? 30 : 34),
        child: TextField(
          controller: _controller,
          focusNode: _focusNode,
          style: theme.textTheme.bodySmall,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.folder_open, size: 16),
            contentPadding: const EdgeInsets.symmetric(vertical: 4),
            suffixIcon: IconButton(
              tooltip: l10n.cancel,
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

  List<Widget> _buildCrumbChildren(
    BuildContext context,
    ThemeData theme,
    bool useTouchTargets,
  ) {
    final root = _normalizedRootPath;
    final relPath =
        (root != '/' &&
            (widget.path == root || widget.path.startsWith('$root/')))
        ? widget.path.substring(root.length)
        : widget.path;
    final segments = relPath
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    Widget wrapCrumb(String targetPath, Widget crumb) =>
        widget.crumbBuilder != null
        ? widget.crumbBuilder!(context, targetPath, crumb)
        : crumb;
    final children = <Widget>[
      if (widget.hubLabel != null && widget.onOpenHub != null) ...[
        _Crumb(
          label: widget.hubLabel!,
          icon: Icons.hub_outlined,
          onTap: widget.onOpenHub!,
          isLast: false,
          touchTarget: useTouchTargets,
        ),
        Icon(
          Icons.chevron_right,
          size: 16,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ],
      wrapCrumb(
        root,
        _Crumb(
          label: widget.rootLabel,
          icon: Icons.storage_outlined,
          onTap: () => widget.onNavigate(root),
          isLast: segments.isEmpty,
          touchTarget: useTouchTargets,
        ),
      ),
    ];
    var accumulated = root == '/' ? '' : root;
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
          wrapCrumb(
            target,
            _Crumb(
              label: segments[index],
              onTap: () => widget.onNavigate(target),
              isLast: isLast,
              touchTarget: useTouchTargets,
            ),
          ),
        );
    }
    return children;
  }

  Widget _buildScrollStrip(List<Widget> children) {
    return ShaderMask(
      shaderCallback: (bounds) => LinearGradient(
        colors: [
          _showLeftFade ? Colors.transparent : Colors.white,
          Colors.white,
          Colors.white,
          _showRightFade ? Colors.transparent : Colors.white,
        ],
        stops: const [0.0, 0.06, 0.94, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: Listener(
        onPointerSignal: _onPointerSignal,
        child: ScrollConfiguration(
          behavior: _scrollBehavior,
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              if (_pendingScrollToEnd) {
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _flushScrollToEnd(),
                );
              } else {
                _updateEdgeFades();
              }
              return false;
            },
            child: SingleChildScrollView(
              controller: _scrollController,
              scrollDirection: Axis.horizontal,
              physics: const ClampingScrollPhysics(),
              child: Row(children: children),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBarContent(
    BuildContext context, {
    required Widget scrollStrip,
    required bool useTouchTargets,
  }) {
    final l10n = context.l10n;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) {
        final showFavBtn =
            widget.onToggleFavorite != null && constraints.maxWidth >= 200;
        final showEditBtn = widget.allowEdit && constraints.maxWidth >= 156;
        final showRefreshBtn =
            widget.onRefresh != null && constraints.maxWidth >= 112;
        final starred = widget.isFavorite ?? false;
        final btnConstraints = useTouchTargets
            ? const BoxConstraints(minWidth: 48, minHeight: 48)
            : const BoxConstraints(minWidth: 28, minHeight: 28);
        final btnDensity = useTouchTargets
            ? VisualDensity.standard
            : VisualDensity.compact;
        return Row(
          children: [
            Expanded(
              child: ClipRect(
                child: Tooltip(
                  message: widget.path,
                  waitDuration: const Duration(milliseconds: 500),
                  child: scrollStrip,
                ),
              ),
            ),
            if (showFavBtn)
              IconButton(
                onPressed: widget.onToggleFavorite,
                icon: Icon(
                  starred ? Icons.star_rounded : Icons.star_border_rounded,
                  size: useTouchTargets ? 20 : 16,
                  color: starred
                      ? (isDark
                            ? OrbisPalettes.warningDark
                            : OrbisPalettes.warningLight)
                      : null,
                ),
                tooltip:
                    widget.favoriteTooltip ??
                    (starred ? l10n.removeFromFavorites : l10n.favoriteFolder),
                padding: EdgeInsets.zero,
                constraints: btnConstraints,
                visualDensity: btnDensity,
              ),
            if (showEditBtn)
              IconButton(
                onPressed: _startEditing,
                icon: Icon(
                  Icons.edit_outlined,
                  size: useTouchTargets ? 18 : 15,
                ),
                tooltip: l10n.editPath,
                padding: EdgeInsets.zero,
                constraints: btnConstraints,
                visualDensity: btnDensity,
              ),
            if (showRefreshBtn)
              IconButton(
                onPressed: widget.onRefresh,
                icon: Icon(Icons.refresh, size: useTouchTargets ? 20 : 17),
                tooltip: l10n.refresh,
                padding: EdgeInsets.zero,
                constraints: btnConstraints,
                visualDensity: btnDensity,
              ),
          ],
        );
      },
    );
  }
}

class _Crumb extends StatelessWidget {
  const _Crumb({
    required this.label,
    required this.onTap,
    required this.isLast,
    this.icon,
    this.touchTarget = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool isLast;
  final IconData? icon;
  final bool touchTarget;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: touchTarget ? 10 : 6,
        vertical: touchTarget ? 6 : 4,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: isLast ? FontWeight.w600 : FontWeight.w400,
              color: isLast
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      onTap: onTap,
      child: touchTarget
          ? ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Center(child: content),
            )
          : content,
    );
  }
}
