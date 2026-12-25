import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Single selectable action item rendered inside [showOrbisFrostedMenu] or
/// [showOrbisEntryPopover].
class OrbisMenuItem {
  /// Creates a menu item.
  const OrbisMenuItem({
    required this.id,
    required this.label,
    this.subtitle,
    this.icon,
    this.trailingHint,
    this.destructive = false,
    this.enabled = true,
    this.checked = false,
  });

  /// Stable action identifier returned when tapped.
  final String id;

  /// Localized display text.
  final String label;

  /// Optional secondary line (e.g. protocol / read-only note).
  final String? subtitle;

  /// Optional leading icon.
  final IconData? icon;

  /// Optional subtle trailing label (e.g. shortcut key).
  final String? trailingHint;

  /// Renders in error/danger colour when true.
  final bool destructive;

  /// Disables taps and dims the row when false.
  final bool enabled;

  /// Displays a checkmark indicator on the trailing side when true.
  final bool checked;
}

/// Union entry inside [showOrbisFrostedMenu]: either an action or a hairline divider.
sealed class OrbisMenuEntry {
  const OrbisMenuEntry();
}

/// Action entry wrapping an [OrbisMenuItem].
class OrbisMenuAction extends OrbisMenuEntry {
  /// Wraps [item].
  const OrbisMenuAction(this.item);

  /// The action descriptor.
  final OrbisMenuItem item;
}

/// Subtle hairline divider separating logical action groups.
class OrbisMenuDivider extends OrbisMenuEntry {
  /// Creates a divider.
  const OrbisMenuDivider();
}

/// Non-interactive group heading inside [showOrbisFrostedMenu].
class OrbisMenuHeader extends OrbisMenuEntry {
  /// Creates a section header.
  const OrbisMenuHeader(this.label);

  /// Localized group label.
  final String label;
}

/// Compact square/pill quick action tile rendered in the top strip of
/// [showOrbisEntryPopover] (e.g. Preview, Download, Share, Open External).
class OrbisQuickTile {
  /// Creates a quick tile.
  const OrbisQuickTile({
    required this.id,
    required this.icon,
    required this.label,
    this.enabled = true,
  });

  /// Stable action identifier returned when tapped.
  final String id;

  /// Leading icon.
  final IconData icon;

  /// Short localized label (2–4 CJK chars or 1 short English word).
  final String label;

  /// Whether clickable.
  final bool enabled;
}

/// Option A unified cross-platform anchored frosted-glass popover menu.
///
/// Replaces both Flutter's raw opaque Desktop `showMenu` and Mobile's raw
/// `showModalBottomSheet` for lightweight menus (context menus, sort, quick-create).
/// Uses a SINGLE static `BackdropFilter` on the outer glass container so
/// scrolling & animations stay locked at 60/120fps.
Future<String?> showOrbisFrostedMenu({
  required BuildContext context,
  required Offset anchorPosition,
  required List<OrbisMenuEntry> entries,
  double minWidth = 204,
  double maxWidth = 276,
  bool preferAbove = false,
  bool alignRight = false,
}) async {
  if (entries.isEmpty) return null;
  final previousFocus = FocusManager.instance.primaryFocus;
  final result = await showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 150),
    pageBuilder: (dialogCtx, _, _) {
      return _AnchoredOverlayShell(
        anchor: anchorPosition,
        preferAbove: preferAbove,
        alignRight: alignRight,
        child: _FrostedMenuHost(
          entries: entries,
          minWidth: minWidth,
          maxWidth: maxWidth,
          onSelect: (id) => Navigator.of(dialogCtx).pop(id),
          onDismiss: () => Navigator.of(dialogCtx).pop(),
        ),
      );
    },
    transitionBuilder: (ctx, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
          alignment: preferAbove
              ? (alignRight ? Alignment.bottomRight : Alignment.bottomLeft)
              : (alignRight ? Alignment.topRight : Alignment.topLeft),
          child: child,
        ),
      );
    },
  );
  if (result == null &&
      previousFocus != null &&
      previousFocus.context?.mounted == true &&
      previousFocus.canRequestFocus) {
    previousFocus.requestFocus();
  }
  return result;
}

class _FrostedMenuHost extends StatefulWidget {
  const _FrostedMenuHost({
    required this.entries,
    required this.minWidth,
    required this.maxWidth,
    required this.onSelect,
    required this.onDismiss,
  });

  final List<OrbisMenuEntry> entries;
  final double minWidth;
  final double maxWidth;
  final ValueChanged<String> onSelect;
  final VoidCallback onDismiss;

  @override
  State<_FrostedMenuHost> createState() => _FrostedMenuHostState();
}

class _FrostedMenuHostState extends State<_FrostedMenuHost> {
  final FocusScopeNode _menuScopeNode = FocusScopeNode(
    debugLabel: 'orbis-frosted-menu-scope',
  );
  final List<({OrbisMenuItem item, FocusNode node})> _enabledActions =
      <({OrbisMenuItem item, FocusNode node})>[];
  final Map<int, FocusNode> _nodeByEntryIndex = <int, FocusNode>{};
  int _activeIndex = 0;
  bool _completed = false;

  void _completeSelect(String id) {
    if (_completed) return;
    _completed = true;
    widget.onSelect(id);
  }

  void _completeDismiss() {
    if (_completed) return;
    _completed = true;
    widget.onDismiss();
  }

  @override
  void initState() {
    super.initState();
    var firstCheckedIdx = -1;
    for (var i = 0; i < widget.entries.length; i++) {
      final entry = widget.entries[i];
      if (entry is OrbisMenuAction && entry.item.enabled) {
        final node = FocusNode(debugLabel: 'orbis-menu-${entry.item.id}');
        final actionIdx = _enabledActions.length;
        if (firstCheckedIdx < 0 && entry.item.checked) {
          firstCheckedIdx = actionIdx;
        }
        _enabledActions.add((item: entry.item, node: node));
        _nodeByEntryIndex[i] = node;
      }
    }
    _activeIndex = firstCheckedIdx >= 0 ? firstCheckedIdx : 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_enabledActions.isNotEmpty) {
        _focusAction(_activeIndex);
      } else {
        _menuScopeNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final a in _enabledActions) {
      a.node.dispose();
    }
    _menuScopeNode.dispose();
    super.dispose();
  }

  void _focusAction(int index) {
    if (_enabledActions.isEmpty) return;
    final next = index % _enabledActions.length;
    final wrapped = next < 0 ? next + _enabledActions.length : next;
    _activeIndex = wrapped;
    final node = _enabledActions[wrapped].node;
    node.requestFocus();
    final ctx = node.context;
    if (ctx != null && ctx.mounted) {
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: Duration.zero,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: Duration.zero,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ),
      );
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      _completeDismiss();
      return KeyEventResult.handled;
    }
    if (_enabledActions.isEmpty) return KeyEventResult.ignored;

    final focusedIdx = _enabledActions.indexWhere((a) => a.node.hasFocus);
    final current = focusedIdx >= 0 ? focusedIdx : _activeIndex;

    if (key == LogicalKeyboardKey.arrowDown) {
      _focusAction(current + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _focusAction(current - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      _focusAction(0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      _focusAction(_enabledActions.length - 1);
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.space)) {
      _completeSelect(_enabledActions[current].item.id);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: FocusScope(
        node: _menuScopeNode,
        autofocus: true,
        child: Focus(
          canRequestFocus: false,
          onKeyEvent: _handleKeyEvent,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: widget.minWidth,
              maxWidth: widget.maxWidth,
              maxHeight: MediaQuery.sizeOf(context).height * 0.74,
            ),
            child: AppTheme.frostedPanel(
              context,
              borderRadius: AppTheme.radiusXl,
              blurSigma: 20,
              elevated: true,
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < widget.entries.length; i++)
                      switch (widget.entries[i]) {
                        OrbisMenuDivider() => Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 4,
                            horizontal: 6,
                          ),
                          child: Divider(
                            height: 1,
                            color: Theme.of(context).colorScheme.outlineVariant
                                .withValues(alpha: 0.45),
                          ),
                        ),
                        OrbisMenuHeader(:final label) => Padding(
                          padding: const EdgeInsets.fromLTRB(10, 6, 10, 3),
                          child: Text(
                            label,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ),
                        OrbisMenuAction(:final item) => _FrostedMenuRow(
                          item: item,
                          focusNode: _nodeByEntryIndex[i],
                          onFocusChanged: (hasFocus) {
                            if (hasFocus) {
                              final idx = _enabledActions.indexWhere(
                                (a) => identical(a.node, _nodeByEntryIndex[i]),
                              );
                              if (idx >= 0) _activeIndex = idx;
                            }
                          },
                          onTap: () => _completeSelect(item.id),
                        ),
                      },
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Option A unified anchored frosted-glass entry action popover for Mobile
/// (`⋮` button & long-press), replacing the raw 9-row Material bottom sheet.
///
/// Features:
/// - Subtle dimmed & lightly blurred focus backdrop so the active entry stands out.
/// - Compact file header with badge, name, size, and inline Favorite star toggle.
/// - Top 4-tile quick action row (Preview / Download / Share / External).
/// - Grouped secondary actions card + physically isolated red Delete pill.
Future<String?> showOrbisEntryPopover({
  required BuildContext context,
  required Offset anchorPosition,
  required FileEntry entry,
  required AppLocalizations strings,
  required List<OrbisQuickTile> primaryTiles,
  required List<OrbisMenuItem> secondaryItems,
  OrbisMenuItem? dangerItem,
  bool showFavoriteToggle = false,
  bool isFavorite = false,
  VoidCallback? onToggleFavorite,
}) {
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.28),
    transitionDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 170),
    pageBuilder: (dialogCtx, _, _) {
      final theme = Theme.of(dialogCtx);
      final scheme = theme.colorScheme;
      final isDark = theme.brightness == Brightness.dark;
      final screenW = MediaQuery.sizeOf(dialogCtx).width;
      final cardWidth = math.min(312.0, math.max(256.0, screenW - 28.0));

      return Stack(
        fit: StackFit.expand,
        children: [
          // Lightweight tap-to-dismiss scrim (avoids stacking a second full-screen
          // BackdropFilter behind the frosted card).
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(dialogCtx).pop(),
              child: const SizedBox.expand(),
            ),
          ),
          _AnchoredOverlayShell(
            anchor: anchorPosition,
            preferAbove:
                anchorPosition.dy > MediaQuery.sizeOf(dialogCtx).height * 0.56,
            alignRight: true,
            child: SizedBox(
              width: cardWidth,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.78,
                ),
                child: AppTheme.frostedPanel(
                  dialogCtx,
                  borderRadius: AppTheme.radiusXl,
                  blurSigma: 22,
                  elevated: true,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 1. Compact file header with inline Favorite toggle
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 2, 2, 8),
                          child: Row(
                            children: [
                              FileTypeBadge(fileType: entry.fileType, size: 32),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      entry.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      entry.isDir
                                          ? strings.folder
                                          : formatFileSize(entry.size),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              if (showFavoriteToggle &&
                                  onToggleFavorite != null)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: isFavorite
                                      ? strings.unpinFromSidebar
                                      : strings.pinToQuickAccess,
                                  onPressed: () {
                                    Navigator.of(dialogCtx).pop();
                                    onToggleFavorite();
                                  },
                                  icon: Icon(
                                    isFavorite
                                        ? Icons.star_rounded
                                        : Icons.star_outline_rounded,
                                    size: 20,
                                    color: isFavorite
                                        ? (Theme.of(context).brightness ==
                                                  Brightness.dark
                                              ? const Color(0xFFFBBF24)
                                              : const Color(0xFFB45309))
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),

                        // 2. Top quick-action tile strip (max 4 per row)
                        if (primaryTiles.isNotEmpty) ...[
                          Row(
                            children: [
                              for (var i = 0; i < primaryTiles.length; i++) ...[
                                if (i > 0) const SizedBox(width: 6),
                                Expanded(
                                  child: _QuickActionTileButton(
                                    tile: primaryTiles[i],
                                    onTap: () =>
                                        Navigator.of(dialogCtx)
                                            .pop(primaryTiles[i].id),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 8),
                        ],

                        // 3. Grouped secondary actions capsule
                        if (secondaryItems.isNotEmpty)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: (isDark ? Colors.white : Colors.black)
                                  .withValues(alpha: isDark ? 0.05 : 0.035),
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusMd + 2,
                              ),
                              border: Border.all(
                                color: scheme.outlineVariant.withValues(
                                  alpha: 0.28,
                                ),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 3,
                                horizontal: 3,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (
                                    var i = 0;
                                    i < secondaryItems.length;
                                    i++
                                  ) ...[
                                    if (i > 0)
                                      Divider(
                                        height: 1,
                                        indent: 36,
                                        endIndent: 8,
                                        color: scheme.outlineVariant.withValues(
                                          alpha: 0.26,
                                        ),
                                      ),
                                    _FrostedMenuRow(
                                      item: secondaryItems[i],
                                      onTap: () =>
                                          Navigator.of(dialogCtx)
                                              .pop(secondaryItems[i].id),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),

                        // 4. Physically isolated destructive action capsule
                        if (dangerItem != null) ...[
                          const SizedBox(height: 8),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: scheme.error.withValues(
                                alpha: isDark ? 0.14 : 0.08,
                              ),
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusMd + 2,
                              ),
                              border: Border.all(
                                color: scheme.error.withValues(alpha: 0.24),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: _FrostedMenuRow(
                                item: dangerItem,
                                onTap: () =>
                                    Navigator.of(dialogCtx).pop(dangerItem.id),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (ctx, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.93, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _QuickActionTileButton extends StatelessWidget {
  const _QuickActionTileButton({required this.tile, required this.onTap});

  final OrbisQuickTile tile;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final fg = tile.enabled
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.36);

    return Material(
      color: (isDark ? Colors.white : scheme.primary).withValues(
        alpha: isDark ? 0.07 : 0.07,
      ),
      borderRadius: BorderRadius.circular(AppTheme.radiusMd + 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd + 2),
        onTap: tile.enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                tile.icon,
                size: 20,
                color: tile.enabled ? scheme.primary : fg,
              ),
              const SizedBox(height: 5),
              Text(
                tile.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FrostedMenuRow extends StatefulWidget {
  const _FrostedMenuRow({
    required this.item,
    required this.onTap,
    this.focusNode,
    this.onFocusChanged,
  });

  final OrbisMenuItem item;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChanged;

  @override
  State<_FrostedMenuRow> createState() => _FrostedMenuRowState();
}

class _FrostedMenuRowState extends State<_FrostedMenuRow> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final baseColor = item.destructive ? scheme.error : scheme.onSurface;
    final effectiveColor = item.enabled
        ? baseColor
        : baseColor.withValues(alpha: 0.38);

    return Semantics(
      button: true,
      enabled: item.enabled,
      checked: item.checked ? true : null,
      selected: item.checked,
      child: Material(
        color: _focused ? theme.focusColor : Colors.transparent,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: InkWell(
          focusNode: widget.focusNode,
          canRequestFocus: item.enabled,
          onFocusChange: (hasFocus) {
            if (_focused != hasFocus && mounted) {
              setState(() => _focused = hasFocus);
            }
            widget.onFocusChanged?.call(hasFocus);
          },
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          onTap: item.enabled ? widget.onTap : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              border: Border.all(
                color: _focused
                    ? AppTheme.focusBorder(context)
                    : Colors.transparent,
                width: 1.8,
              ),
            ),
            child: Row(
              children: [
                if (item.icon != null) ...[
                  Icon(item.icon, size: 17, color: effectiveColor),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: effectiveColor,
                          fontWeight: item.destructive || item.checked
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      if (item.subtitle != null && item.subtitle!.isNotEmpty)
                        Text(
                          item.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontSize: 11.5,
                          ),
                        ),
                    ],
                  ),
                ),
                if (item.trailingHint != null) ...[
                  const SizedBox(width: 10),
                  Text(
                    item.trailingHint!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (item.checked) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.check_rounded, size: 16, color: scheme.primary),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Positions a floating popover cleanly near [anchor] while guaranteeing it
/// never overflows outside the safe screen bounds.
class _AnchoredOverlayShell extends StatelessWidget {
  const _AnchoredOverlayShell({
    required this.anchor,
    required this.child,
    this.preferAbove = false,
    this.alignRight = false,
  });

  final Offset anchor;
  final Widget child;
  final bool preferAbove;
  final bool alignRight;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Material(
      type: MaterialType.transparency,
      child: CustomSingleChildLayout(
        delegate: _AnchoredPopoverDelegate(
          anchor: anchor,
          safePadding: padding,
          preferAbove: preferAbove,
          alignRight: alignRight,
        ),
        child: child,
      ),
    );
  }
}

class _AnchoredPopoverDelegate extends SingleChildLayoutDelegate {
  _AnchoredPopoverDelegate({
    required this.anchor,
    required this.safePadding,
    required this.preferAbove,
    required this.alignRight,
  });

  final Offset anchor;
  final EdgeInsets safePadding;
  final bool preferAbove;
  final bool alignRight;

  static const double _edgeMargin = 10;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints.loose(
      Size(
        math.max(
          0,
          constraints.maxWidth -
              safePadding.left -
              safePadding.right -
              _edgeMargin * 2,
        ),
        math.max(
          0,
          constraints.maxHeight -
              safePadding.top -
              safePadding.bottom -
              _edgeMargin * 2,
        ),
      ),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final minX = _edgeMargin + safePadding.left;
    final maxX = math.max(
      minX,
      size.width - safePadding.right - _edgeMargin - childSize.width,
    );
    var dx = alignRight ? anchor.dx - childSize.width : anchor.dx;
    if (dx > maxX) dx = maxX;
    if (dx < minX) dx = minX;

    final minY = safePadding.top + _edgeMargin;
    final maxY = math.max(
      minY,
      size.height - safePadding.bottom - _edgeMargin - childSize.height,
    );

    double dy;
    if (preferAbove) {
      dy = anchor.dy - childSize.height - 6;
      if (dy < minY) {
        dy = anchor.dy + 6;
      }
    } else {
      dy = anchor.dy + 6;
      if (dy > maxY) {
        dy = anchor.dy - childSize.height - 6;
      }
    }
    dy = dy.clamp(minY, maxY);
    return Offset(dx, dy);
  }

  @override
  bool shouldRelayout(covariant _AnchoredPopoverDelegate oldDelegate) {
    return anchor != oldDelegate.anchor ||
        safePadding != oldDelegate.safePadding ||
        preferAbove != oldDelegate.preferAbove ||
        alignRight != oldDelegate.alignRight;
  }
}
