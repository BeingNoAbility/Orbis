import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_details_table.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_folder_drop_target.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_grid_view.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_viewport_drop_overlay.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_viewport_nav.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

export 'desktop_selection_model.dart'
    show
        DesktopSelectionUpdate,
        computeDesktopKeyboardNavigation,
        kDesktopDoubleClickMs;

/// Shared Desktop file viewport powering BOTH Primary Explorer and Secondary
/// Split View panes.
class DesktopFileViewport extends ConsumerStatefulWidget {
  /// Creates a shared desktop file viewport.
  const DesktopFileViewport({
    required this.paneId,
    required this.serverId,
    required this.state,
    required this.visibleEntries,
    required this.selectedPaths,
    required this.viewMode,
    required this.scrollController,
    required this.viewportFocusNode,
    required this.gridTileExtent,
    required this.onGridTileExtentChanged,
    required this.onSort,
    required this.onLoadMore,
    required this.onItemTap,
    required this.onItemActivate,
    required this.onItemContextMenu,
    required this.onBlankContextMenu,
    this.onItemMiddleClick,
    this.focusedIndex,
    this.onKeyboardMoveFocus,
    this.onAcceptDrop,
    this.directoryPermissions,
    this.sizeColWidth,
    this.modifiedColWidth,
    this.onResizeSize,
    this.onResizeModified,
    this.onResetColumnWidths,
    this.showLoadMore = false,
    this.showHiddenOnlyHint = false,
    this.onShowHiddenFiles,
    this.showInlineErrorState = false,
    this.onRetry,
    this.onUnlockPassword,
    this.onVerify2fa,
    this.enableDragDrop = true,
    this.autofocusViewport = false,
    this.scrollRestoreGeneration = 0,
    super.key,
  });

  /// Owning pane (`primary` or `secondary`).
  final BrowserPaneId paneId;

  /// Active server ID for this pane (`kLocalServerId` or remote site ID).
  final String? serverId;

  /// Current directory snapshot.
  final BrowserState state;

  /// Entries after dotfile & local filter predicates.
  final List<FileEntry> visibleEntries;

  /// Active selection paths.
  final Set<String> selectedPaths;

  /// Active virtual keyboard cursor index inside [visibleEntries].
  final int? focusedIndex;

  /// Details vs Thumbnail Grid layout mode.
  final DesktopViewMode viewMode;

  /// Scroll controller shared with the owning tab/pane.
  final ScrollController scrollController;

  /// Monotonically incremented when restoring cached tab scroll offset.
  final int scrollRestoreGeneration;

  /// Composite Listbox focus node (single Tab stop for the whole file surface).
  final FocusNode viewportFocusNode;

  /// Current thumbnail grid max cross-axis extent.
  final double gridTileExtent;

  /// Called on `Ctrl/Cmd + Wheel` zoom in Grid mode.
  final ValueChanged<double> onGridTileExtentChanged;

  /// Optional explicit Size column width (primary pane user preference).
  final double? sizeColWidth;

  /// Optional explicit Modified column width (primary pane user preference).
  final double? modifiedColWidth;

  /// Optional column resize callbacks (enabled in primary pane).
  final ValueChanged<double>? onResizeSize;

  /// Optional column resize callback for Modified column.
  final ValueChanged<double>? onResizeModified;

  /// Optional double-click column reset callback.
  final VoidCallback? onResetColumnWidths;

  /// Whether to render incremental pagination footer & trigger near-bottom loadMore.
  final bool showLoadMore;

  /// True when a local folder has entries but all are hidden dotfiles.
  final bool showHiddenOnlyHint;

  /// Reveals hidden dotfiles when [showHiddenOnlyHint] is true.
  final VoidCallback? onShowHiddenFiles;

  /// Renders centered inline error card with 2FA / Password / Retry actions.
  final bool showInlineErrorState;

  /// Retries loading on error.
  final VoidCallback? onRetry;

  /// Prompts folder password unlock when `state.requiresPassword` is true.
  final VoidCallback? onUnlockPassword;

  /// Prompts OpenList 2FA verification when `state.requires2fa` is true.
  final VoidCallback? onVerify2fa;

  /// Effective permissions for the current directory (used for drag validation).
  final AccountPermissions? directoryPermissions;

  /// Enables in-app drag-and-drop source & targets.
  final bool enableDragDrop;

  /// Whether this viewport requests autofocus on mount.
  final bool autofocusViewport;

  /// Sort column callback.
  final ValueChanged<SortField> onSort;

  /// Incremental next-page callback.
  final VoidCallback onLoadMore;

  /// Single/modifier/double tap handler.
  final void Function(int index, FileEntry entry) onItemTap;

  /// Opens/enters [entry].
  final ValueChanged<FileEntry> onItemActivate;

  /// Shows entry context menu at [globalPosition].
  final void Function(Offset globalPosition, FileEntry entry) onItemContextMenu;

  /// Shows blank-area context menu at [globalPosition].
  final ValueChanged<Offset> onBlankContextMenu;

  /// Invoked when the user middle-clicks a directory entry (opens in new tab).
  final ValueChanged<FileEntry>? onItemMiddleClick;

  /// Called when keyboard arrows / Home / End move focus inside the viewport.
  final void Function(int nextIndex, {required bool extendSelection})?
  onKeyboardMoveFocus;

  /// Executes a validated drop into [dstDir] (`isMove == true` for Move, false for Copy).
  final Future<void> Function(
    DesktopDragPayload payload,
    String dstDir,
    bool isMove,
  )?
  onAcceptDrop;

  @override
  ConsumerState<DesktopFileViewport> createState() =>
      DesktopFileViewportState();
}

/// Public state for [DesktopFileViewport] so parent shells can query anchor
/// positions or ensure a keyboard-focused item is scrolled into view.
class DesktopFileViewportState extends ConsumerState<DesktopFileViewport>
    with SingleTickerProviderStateMixin {
  final Map<String, BuildContext> _itemContexts = <String, BuildContext>{};
  final GlobalKey _surfaceKey = GlobalKey();
  final ValueNotifier<({Object owner, DesktopDropDecision decision})?>
  _dragHoverFeedback =
      ValueNotifier<({Object owner, DesktopDropDecision decision})?>(null);
  bool _viewportFocused = false;
  double _lastViewportWidth = 0;

  Ticker? _autoScrollTicker;
  Duration _lastAutoScrollElapsed = Duration.zero;
  bool _rehitScheduled = false;
  int _autoScrollLoadMoreRequestedCount = -1;

  String _typeAheadBuffer = '';
  Timer? _typeAheadTimer;

  @override
  void initState() {
    super.initState();
    DesktopDragSession.globalPosition.addListener(_onGlobalDragPositionChanged);
  }

  @override
  void didUpdateWidget(covariant DesktopFileViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.path != widget.state.path ||
        oldWidget.serverId != widget.serverId) {
      _resetTypeAhead(notify: false);
      _autoScrollLoadMoreRequestedCount = -1;
      final restoredFromTab =
          oldWidget.scrollRestoreGeneration != widget.scrollRestoreGeneration;
      if (!restoredFromTab) {
        final expectedPath = widget.state.path;
        final expectedServerId = widget.serverId;
        final expectedRestoreGen = widget.scrollRestoreGeneration;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (widget.state.path != expectedPath ||
              widget.serverId != expectedServerId ||
              widget.scrollRestoreGeneration != expectedRestoreGen) {
            return;
          }
          if (widget.scrollController.hasClients &&
              widget.scrollController.positions.length == 1 &&
              widget.scrollController.offset > 0) {
            widget.scrollController.jumpTo(0.0);
          }
        });
      }
    } else if (oldWidget.visibleEntries.length !=
        widget.visibleEntries.length) {
      _autoScrollLoadMoreRequestedCount = -1;
    }
  }

  @override
  void dispose() {
    DesktopDragSession.globalPosition.removeListener(
      _onGlobalDragPositionChanged,
    );
    _stopAutoScroll();
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _typeAheadTimer?.cancel();
    _typeAheadTimer = null;
    _dragHoverFeedback.dispose();
    super.dispose();
  }

  void _resetTypeAhead({bool notify = true}) {
    _typeAheadTimer?.cancel();
    _typeAheadTimer = null;
    if (_typeAheadBuffer.isEmpty) return;
    if (notify && mounted) {
      setState(() => _typeAheadBuffer = '');
    } else {
      _typeAheadBuffer = '';
    }
  }

  double _computeEdgeAutoScrollVelocity(Offset? globalPos) {
    if (globalPos == null || !widget.enableDragDrop) return 0;
    final ctx = _surfaceKey.currentContext;
    if (ctx == null || !ctx.mounted) return 0;
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return 0;
    final local = box.globalToLocal(globalPos);
    final size = box.size;
    if (local.dx < 0 ||
        local.dx > size.width ||
        local.dy < 0 ||
        local.dy > size.height) {
      return 0;
    }
    final sc = widget.scrollController;
    if (!sc.hasClients || sc.positions.length != 1) return 0;
    final pos = sc.position;
    final zone = math.min(48.0, size.height * 0.25);
    if (zone <= 0) return 0;
    if (local.dy < zone) {
      if (pos.pixels <= pos.minScrollExtent + 0.1) return 0;
      final ratio = (1.0 - local.dy / zone).clamp(0.0, 1.0);
      return -(180.0 + 540.0 * ratio);
    }
    if (local.dy > size.height - zone) {
      final atBottom = pos.pixels >= pos.maxScrollExtent - 0.1;
      if (atBottom && !widget.showLoadMore) return 0;
      final dist = (size.height - local.dy).clamp(0.0, zone);
      final ratio = (1.0 - dist / zone).clamp(0.0, 1.0);
      return 180.0 + 540.0 * ratio;
    }
    return 0;
  }

  void _onGlobalDragPositionChanged() {
    if (!mounted) {
      _stopAutoScroll();
      return;
    }
    final vel = _computeEdgeAutoScrollVelocity(
      DesktopDragSession.globalPosition.value,
    );
    if (vel != 0) {
      _startAutoScroll();
    } else {
      _stopAutoScroll();
    }
  }

  void _startAutoScroll() {
    _autoScrollTicker ??= createTicker(_onAutoScrollTick);
    if (!_autoScrollTicker!.isActive) {
      _lastAutoScrollElapsed = Duration.zero;
      _autoScrollTicker!.start();
    }
  }

  void _stopAutoScroll() {
    if (_autoScrollTicker?.isActive == true) {
      _autoScrollTicker!.stop();
    }
    _lastAutoScrollElapsed = Duration.zero;
  }

  void _onAutoScrollTick(Duration elapsed) {
    if (!mounted) {
      _stopAutoScroll();
      return;
    }
    final dt = _lastAutoScrollElapsed == Duration.zero
        ? (1.0 / 60.0)
        : ((elapsed - _lastAutoScrollElapsed).inMicroseconds / 1e6).clamp(
            0.0,
            0.05,
          );
    _lastAutoScrollElapsed = elapsed;

    final vel = _computeEdgeAutoScrollVelocity(
      DesktopDragSession.globalPosition.value,
    );
    if (vel == 0) {
      _stopAutoScroll();
      return;
    }
    final sc = widget.scrollController;
    if (!sc.hasClients || sc.positions.length != 1) {
      _stopAutoScroll();
      return;
    }
    final pos = sc.position;
    final target = (pos.pixels + vel * dt).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((target - pos.pixels).abs() > 0.1) {
      sc.jumpTo(target);
      if (!_rehitScheduled) {
        _rehitScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _rehitScheduled = false;
          if (mounted) {
            DesktopDragSession.requestRehitTest();
          }
        });
      }
    } else if (vel > 0 && widget.showLoadMore) {
      if (!widget.state.isLoadingMore &&
          _autoScrollLoadMoreRequestedCount != widget.visibleEntries.length) {
        _autoScrollLoadMoreRequestedCount = widget.visibleEntries.length;
        widget.onLoadMore();
      }
    } else {
      _stopAutoScroll();
    }
  }

  bool _isAnyTextFieldFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Resolves the global anchor position for [entryPath] if currently mounted.
  Offset? anchorForEntry(String entryPath) {
    final ctx = _itemContexts[entryPath];
    if (ctx == null || !ctx.mounted) return null;
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(
      Offset((box.size.width * 0.42).clamp(24.0, 260.0), box.size.height * 0.8),
    );
  }

  /// Resolves a centered anchor position inside this viewport for blank-area menus.
  Offset viewportCenterAnchor() {
    final ctx = _surfaceKey.currentContext;
    if (ctx != null && ctx.mounted) {
      final box = ctx.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize && box.attached) {
        return box.localToGlobal(
          Offset(box.size.width * 0.35, box.size.height * 0.25),
        );
      }
    }
    return const Offset(360, 220);
  }

  /// Ensures [index] is visible inside [widget.scrollController].
  void scrollIndexIntoView(int index, {required bool touchFriendly}) {
    if (index < 0 || index >= widget.visibleEntries.length) return;
    if (!widget.scrollController.hasClients) return;
    final entry = widget.visibleEntries[index];
    final mountedCtx = _itemContexts[entry.path];
    if (mountedCtx != null && mountedCtx.mounted) {
      unawaited(
        Scrollable.ensureVisible(
          mountedCtx,
          duration: Duration.zero,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
      unawaited(
        Scrollable.ensureVisible(
          mountedCtx,
          duration: Duration.zero,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ),
      );
      return;
    }
    if (widget.viewMode == DesktopViewMode.details) {
      final rowExtent =
          (touchFriendly ? 50.0 : AppTheme.desktopRowHeight) + 4.0;
      const topPad = 6.0;
      final itemTop = topPad + index * rowExtent;
      final itemBottom = itemTop + rowExtent;
      final pos = widget.scrollController.position;
      if (itemTop < pos.pixels) {
        widget.scrollController.jumpTo(itemTop.clamp(0.0, pos.maxScrollExtent));
      } else if (itemBottom > pos.pixels + pos.viewportDimension) {
        widget.scrollController.jumpTo(
          (itemBottom - pos.viewportDimension).clamp(0.0, pos.maxScrollExtent),
        );
      }
    } else if (_lastViewportWidth > 28) {
      const pad = DesktopViewportNav.gridPadding;
      const spacing = DesktopViewportNav.gridSpacing;
      final usableW = _lastViewportWidth - pad * 2;
      final crossAxisCount = DesktopViewportNav.computeGridCrossAxisCount(
        viewportWidth: _lastViewportWidth,
        gridTileExtent: widget.gridTileExtent,
      );
      final tileWidth =
          (usableW - spacing * (crossAxisCount - 1)) / crossAxisCount;
      final tileHeight = tileWidth / 0.72;
      final rowIndex = index ~/ crossAxisCount;
      final itemTop = pad + rowIndex * (tileHeight + spacing);
      final itemBottom = itemTop + tileHeight;
      final pos = widget.scrollController.position;
      if (itemTop < pos.pixels) {
        widget.scrollController.jumpTo(itemTop.clamp(0.0, pos.maxScrollExtent));
      } else if (itemBottom > pos.pixels + pos.viewportDimension) {
        widget.scrollController.jumpTo(
          (itemBottom - pos.viewportDimension).clamp(0.0, pos.maxScrollExtent),
        );
      }
    }
  }

  DesktopDropDecision _evaluateDropForDir(
    DesktopDragPayload payload,
    String dstDir, {
    AccountPermissions? dstPermsOverride,
    bool? copyModifierPressed,
  }) {
    final dstSid = widget.serverId;
    if (dstSid == null) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
    if (dstSid == kLocalOpenListServerId &&
        !ref.read(localOpenListProvider).isRunning) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'offline',
      );
    }
    if (isWindowsVirtualLocalRoot(serverId: dstSid, path: dstDir)) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
    final srcPerms = ref.read(
      paneDirectoryPermissionsProvider(payload.sourcePane),
    );
    final AccountPermissions dstPerms =
        dstPermsOverride ??
        widget.directoryPermissions ??
        ref.read(paneDirectoryPermissionsProvider(widget.paneId));
    return evaluateDesktopDrop(
      payload: payload,
      dstServerId: dstSid,
      dstDir: dstDir,
      srcPerms: srcPerms,
      dstPerms: dstPerms,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
      copyModifierPressed:
          copyModifierPressed ??
          isDesktopCopyModifierPressed(platform: Theme.of(context).platform),
    );
  }

  DesktopDragPayload _buildPayloadFor(FileEntry entry) {
    final sid = widget.serverId ?? '';
    final dragged = widget.selectedPaths.contains(entry.path)
        ? widget.visibleEntries
              .where((e) => widget.selectedPaths.contains(e.path))
              .toList(growable: false)
        : <FileEntry>[entry];
    return DesktopDragPayload(
      sourcePane: widget.paneId,
      srcServerId: sid,
      fallbackSrcDir: widget.state.path,
      entries: dragged.isEmpty ? <FileEntry>[entry] : dragged,
      hoverFeedback: _dragHoverFeedback,
    );
  }

  KeyEventResult _handleViewportKeyEvent(
    BuildContext context,
    KeyEvent event, {
    required bool touchFriendly,
  }) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (ModalRoute.of(context)?.isCurrent == false ||
        _isAnyTextFieldFocused()) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final entries = widget.visibleEntries;
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isCtrlOrMeta =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    if (event is KeyDownEvent &&
        key == LogicalKeyboardKey.escape &&
        _typeAheadBuffer.isNotEmpty) {
      _resetTypeAhead();
      return KeyEventResult.handled;
    }

    if (event is KeyDownEvent &&
        ((key == LogicalKeyboardKey.f10 && isShift) ||
            key == LogicalKeyboardKey.contextMenu)) {
      final idx = widget.focusedIndex;
      if (idx != null && idx >= 0 && idx < entries.length) {
        final target = entries[idx];
        final anchor = anchorForEntry(target.path) ?? viewportCenterAnchor();
        widget.onItemContextMenu(anchor, target);
      } else {
        widget.onBlankContextMenu(viewportCenterAnchor());
      }
      return KeyEventResult.handled;
    }

    if (entries.isEmpty) return KeyEventResult.ignored;

    if (!isCtrlOrMeta && !isAlt && widget.onKeyboardMoveFocus != null) {
      final nextIdx = _resolveNavigationKeyIndex(key, entries.length);
      if (nextIdx != null) {
        widget.onKeyboardMoveFocus!(nextIdx, extendSelection: isShift);
        scrollIndexIntoView(nextIdx, touchFriendly: touchFriendly);
        return KeyEventResult.handled;
      }
    }

    if (event is KeyDownEvent &&
        widget.viewportFocusNode.hasPrimaryFocus &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      final idx = widget.focusedIndex;
      if (idx != null && idx >= 0 && idx < entries.length) {
        widget.onItemActivate(entries[idx]);
        return KeyEventResult.handled;
      }
      final selected = entries
          .where((e) => widget.selectedPaths.contains(e.path))
          .toList(growable: false);
      if (selected.length == 1) {
        widget.onItemActivate(selected.first);
        return KeyEventResult.handled;
      }
    }

    if (event is KeyDownEvent &&
        widget.viewportFocusNode.hasPrimaryFocus &&
        !isCtrlOrMeta &&
        !isAlt &&
        widget.onKeyboardMoveFocus != null) {
      return _handleTypeAheadKey(
        event,
        entries: entries,
        touchFriendly: touchFriendly,
      );
    }

    return KeyEventResult.ignored;
  }

  int? _resolveNavigationKeyIndex(LogicalKeyboardKey key, int count) {
    final isGrid = widget.viewMode == DesktopViewMode.grid;
    final cols = isGrid
        ? DesktopViewportNav.computeGridCrossAxisCount(
            viewportWidth: _lastViewportWidth,
            gridTileExtent: widget.gridTileExtent,
          )
        : 1;
    return DesktopViewportNav.resolveNavigationKeyIndex(
      key: key,
      count: count,
      focusedIndex: widget.focusedIndex,
      isGridView: isGrid,
      crossAxisCount: cols,
    );
  }

  KeyEventResult _handleTypeAheadKey(
    KeyDownEvent event, {
    required List<FileEntry> entries,
    required bool touchFriendly,
  }) {
    final ch = event.character;
    if (ch == null || ch.isEmpty) return KeyEventResult.ignored;
    final code = ch.codeUnitAt(0);
    final printable = _typeAheadBuffer.isEmpty
        ? (code > 0x20 && code != 0x7F)
        : (code >= 0x20 && code != 0x7F);
    if (!printable) return KeyEventResult.ignored;

    final shortcuts = ref.read(appSettingsProvider).shortcuts;
    for (final id in kFileManagerShortcutIds) {
      final spec = shortcuts[id] ?? defaultAppShortcuts[id];
      if (ShortcutMatcher.matchesEvent(event, spec)) {
        return KeyEventResult.ignored;
      }
    }
    final lowerCh = ch.toLowerCase();
    final candidate = _typeAheadBuffer + lowerCh;
    var matchedIdx = entries.indexWhere(
      (e) => e.name.toLowerCase().startsWith(candidate),
    );
    var nextBuffer = candidate;
    if (matchedIdx < 0 &&
        _typeAheadBuffer.isNotEmpty &&
        _isRepeatedUnit(candidate, lowerCh)) {
      final start = ((widget.focusedIndex ?? -1) + 1) % entries.length;
      for (var offset = 0; offset < entries.length; offset += 1) {
        final idx = (start + offset) % entries.length;
        if (entries[idx].name.toLowerCase().startsWith(lowerCh)) {
          matchedIdx = idx;
          break;
        }
      }
      nextBuffer = lowerCh;
    }
    if (matchedIdx >= 0) {
      widget.onKeyboardMoveFocus!(matchedIdx, extendSelection: false);
      scrollIndexIntoView(matchedIdx, touchFriendly: touchFriendly);
    }
    _typeAheadTimer?.cancel();
    _typeAheadTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) _resetTypeAhead();
    });
    setState(() => _typeAheadBuffer = nextBuffer);
    return KeyEventResult.handled;
  }

  static bool _isRepeatedUnit(String value, String unit) {
    if (unit.isEmpty || value.isEmpty || value.length % unit.length != 0) {
      return false;
    }
    for (var i = 0; i < value.length; i += unit.length) {
      if (!value.startsWith(unit, i)) return false;
    }
    return true;
  }

  ({double sizeW, double modW}) _computeColumnWidths(double maxWidth) {
    if (widget.sizeColWidth != null && widget.modifiedColWidth != null) {
      final maxExtra = (maxWidth - 220).clamp(160.0, 520.0);
      var sizeW = widget.sizeColWidth!;
      var modW = widget.modifiedColWidth!;
      if (sizeW + modW > maxExtra) {
        final ratio = maxExtra / (sizeW + modW);
        sizeW = (sizeW * ratio).clamp(64.0, 220.0);
        modW = (modW * ratio).clamp(96.0, 280.0);
      }
      return (sizeW: sizeW, modW: modW);
    }
    final maxExtra = (maxWidth - 200).clamp(140.0, 320.0);
    return (
      sizeW: (maxExtra * 0.42).clamp(64.0, 112.0),
      modW: (maxExtra * 0.58).clamp(96.0, 168.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final state = widget.state;

    if (state.isLoading && (!state.hasLoaded || state.entries.isEmpty)) {
      return const Center(child: CircularProgressIndicator());
    }

    if (widget.showInlineErrorState &&
        (state.error != null || state.errorMessage != null) &&
        !state.hasLoaded) {
      return _buildInlineErrorState(theme, scheme, strings, state);
    }

    final isTouchPrimary = PlatformCapabilities.resolve(
      formFactor: AppFormFactor.desktop,
      platform: Theme.of(context).platform,
    ).isTouchPrimary;
    final AccountPermissions srcPerms =
        widget.directoryPermissions ??
        ref.watch(paneDirectoryPermissionsProvider(widget.paneId));

    return Focus(
      focusNode: widget.viewportFocusNode,
      autofocus: widget.autofocusViewport,
      onFocusChange: (focused) {
        if (!focused) {
          _resetTypeAhead();
        }
        if (_viewportFocused != focused && mounted) {
          setState(() => _viewportFocused = focused);
        }
      },
      onKeyEvent: (node, event) => _handleViewportKeyEvent(
        context,
        event,
        touchFriendly: isTouchPrimary,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          _lastViewportWidth = constraints.maxWidth;
          final cols = _computeColumnWidths(constraints.maxWidth);

          Widget surfaceBody = GestureDetector(
            key: _surfaceKey,
            behavior: HitTestBehavior.translucent,
            onTapDown: (_) {
              if (!widget.viewportFocusNode.hasPrimaryFocus) {
                widget.viewportFocusNode.requestFocus();
              }
            },
            onSecondaryTapDown: (details) {
              if (DesktopDragCancelGuard.isSecondaryTapSuppressed) return;
              if (!widget.viewportFocusNode.hasPrimaryFocus) {
                widget.viewportFocusNode.requestFocus();
              }
              widget.onBlankContextMenu(details.globalPosition);
            },
            child: _buildEntriesSurface(
              context,
              strings: strings,
              sizeColWidth: cols.sizeW,
              modifiedColWidth: cols.modW,
              touchFriendly: isTouchPrimary,
              srcCanMove: srcPerms.canMove,
            ),
          );

          if (widget.enableDragDrop &&
              widget.serverId != null &&
              widget.onAcceptDrop != null) {
            surfaceBody = DesktopViewportSurfaceDropTarget(
              targetPath: widget.state.path,
              strings: strings,
              evaluateDrop: (payload) =>
                  _evaluateDropForDir(payload, widget.state.path),
              onAcceptDrop: widget.onAcceptDrop!,
              child: surfaceBody,
            );
          }

          final showTopLoadingBar =
              state.isLoading && state.hasLoaded && state.entries.isNotEmpty;
          surfaceBody = Stack(
            fit: StackFit.expand,
            children: [
              surfaceBody,
              if (showTopLoadingBar)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
                ),
              if (_typeAheadBuffer.isNotEmpty)
                _buildTypeAheadBadge(context, theme, scheme),
            ],
          );

          return Column(
            children: [
              if (widget.viewMode == DesktopViewMode.details) ...[
                DesktopSortHeader(
                  field: state.sortField,
                  ascending: state.ascending,
                  sizeWidth: cols.sizeW,
                  modifiedWidth: cols.modW,
                  onSort: widget.onSort,
                  onResizeSize: widget.onResizeSize,
                  onResizeModified: widget.onResizeModified,
                  onResetColumnWidths: widget.onResetColumnWidths,
                ),
                const Divider(height: 1),
              ],
              Expanded(child: surfaceBody),
            ],
          );
        },
      ),
    );
  }

  Widget _buildInlineErrorState(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations strings,
    BrowserState state,
  ) {
    final formatted = formatCoreError(
      state.error ?? state.errorMessage!,
      strings,
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              formatted,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (state.requires2fa && widget.onVerify2fa != null)
                  FilledButton.icon(
                    onPressed: widget.onVerify2fa,
                    icon: const Icon(Icons.verified_user_outlined, size: 16),
                    label: Text(strings.verifyTwoFactorAction),
                  ),
                if (state.requiresPassword && widget.onUnlockPassword != null)
                  FilledButton.icon(
                    onPressed: widget.onUnlockPassword,
                    icon: const Icon(Icons.lock_open_rounded, size: 16),
                    label: Text(strings.unlock),
                  ),
                if (widget.onRetry != null)
                  OutlinedButton.icon(
                    onPressed: widget.onRetry,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(strings.retry),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTypeAheadBadge(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    return Positioned(
      right: 16,
      bottom: 16,
      child: IgnorePointer(
        child: AppTheme.frostedPanel(
          context,
          borderRadius: AppTheme.radiusMd,
          blurSigma: 14,
          elevated: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.keyboard_rounded, size: 14, color: scheme.primary),
                const SizedBox(width: 6),
                Text(
                  _typeAheadBuffer,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEntriesSurface(
    BuildContext context, {
    required AppLocalizations strings,
    required double sizeColWidth,
    required double modifiedColWidth,
    required bool touchFriendly,
    required bool srcCanMove,
  }) {
    final visible = widget.visibleEntries;
    if (widget.state.entries.isEmpty) {
      return Center(
        child: Text(
          strings.emptyFolder,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    }
    if (visible.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.showHiddenOnlyHint
                  ? strings.showHiddenDotfiles
                  : strings.emptyFolder,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (widget.showHiddenOnlyHint &&
                widget.onShowHiddenFiles != null) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: widget.onShowHiddenFiles,
                icon: const Icon(Icons.visibility_outlined, size: 16),
                label: Text(
                  '${strings.showHiddenDotfiles} (${widget.state.entries.length})',
                ),
              ),
            ],
          ],
        ),
      );
    }

    Widget wrapItem(BuildContext ctx, FileEntry entry, Widget child) =>
        _wrapItemWithDragAndDrop(
          ctx,
          entry: entry,
          strings: strings,
          touchFriendly: touchFriendly,
          srcCanMove: srcCanMove,
          child: child,
        );

    return widget.viewMode == DesktopViewMode.details
        ? DesktopDetailsTable(
            entries: visible,
            strings: strings,
            scrollController: widget.scrollController,
            viewportFocusNode: widget.viewportFocusNode,
            viewportFocused: _viewportFocused,
            selectedPaths: widget.selectedPaths,
            focusedIndex: widget.focusedIndex,
            sizeColWidth: sizeColWidth,
            modifiedColWidth: modifiedColWidth,
            touchFriendly: touchFriendly,
            showLoadMore: widget.showLoadMore,
            isLoadingMore: widget.state.isLoadingMore,
            onLoadMore: widget.onLoadMore,
            onItemTap: widget.onItemTap,
            onItemActivate: widget.onItemActivate,
            onItemContextMenu: widget.onItemContextMenu,
            onItemMiddleClick: widget.onItemMiddleClick,
            wrapItem: wrapItem,
          )
        : DesktopGridView(
            entries: visible,
            strings: strings,
            serverId: widget.serverId,
            scrollController: widget.scrollController,
            viewportFocusNode: widget.viewportFocusNode,
            viewportFocused: _viewportFocused,
            selectedPaths: widget.selectedPaths,
            focusedIndex: widget.focusedIndex,
            gridTileExtent: widget.gridTileExtent,
            onGridTileExtentChanged: widget.onGridTileExtentChanged,
            showLoadMore: widget.showLoadMore,
            isLoadingMore: widget.state.isLoadingMore,
            onLoadMore: widget.onLoadMore,
            onItemTap: widget.onItemTap,
            onItemContextMenu: widget.onItemContextMenu,
            onItemMiddleClick: widget.onItemMiddleClick,
            wrapItem: wrapItem,
          );
  }

  Widget _wrapItemWithDragAndDrop(
    BuildContext context, {
    required FileEntry entry,
    required AppLocalizations strings,
    required bool touchFriendly,
    required bool srcCanMove,
    required Widget child,
  }) {
    Widget result = TrackedViewportItem(
      entryPath: entry.path,
      registry: _itemContexts,
      child: child,
    );

    if (!widget.enableDragDrop || widget.serverId == null) {
      return result;
    }

    final payload = _buildPayloadFor(entry);
    result = DesktopAdaptiveDraggable<DesktopDragPayload>(
      data: payload,
      touchPrimary: touchFriendly,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedbackOffset: Offset.zero,
      onDragStarted: () => _dragHoverFeedback.value = null,
      onDragEnd: (_) => _dragHoverFeedback.value = null,
      feedback: Transform.translate(
        offset: const Offset(14, 14),
        child: DesktopDragFeedbackPill(
          payload: payload,
          strings: strings,
          srcCanMove: srcCanMove,
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.42, child: result),
      child: result,
    );

    if (entry.isDir && widget.onAcceptDrop != null) {
      result = DesktopFolderDropTarget(
        folderEntry: entry,
        serverId: widget.serverId!,
        strings: strings,
        compactCard: widget.viewMode == DesktopViewMode.grid,
        evaluateDrop: (dragPayload, dstPerms, {copyModifierPressed}) =>
            _evaluateDropForDir(
              dragPayload,
              entry.path,
              dstPermsOverride: dstPerms,
              copyModifierPressed: copyModifierPressed,
            ),
        onAcceptDrop: (dragPayload, isMove) =>
            unawaited(widget.onAcceptDrop!(dragPayload, entry.path, isMove)),
        child: result,
      );
    }

    return result;
  }
}
