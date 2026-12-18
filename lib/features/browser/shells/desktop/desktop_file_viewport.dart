import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/platform/form_factor.dart';
import 'package:orbis/core/platform/platform_capabilities.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_tab_model.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Shared double-click activation threshold across Primary & Secondary Desktop panes.
const int kDesktopDoubleClickMs = 380;

/// Unified selection mutation result for Desktop list/grid clicks & keyboard nav.
class DesktopSelectionUpdate {
  /// Creates a selection update snapshot.
  const DesktopSelectionUpdate({
    required this.selectedPaths,
    required this.focusedIndex,
    required this.anchorPath,
    this.shouldActivate = false,
  });

  /// Next selected entry paths.
  final Set<String> selectedPaths;

  /// Next active virtual keyboard cursor index (`null` when cleared).
  final int? focusedIndex;

  /// Next Shift-range anchor entry path (`null` when cleared).
  final String? anchorPath;

  /// True when the interaction should activate (open/preview) the target entry.
  final bool shouldActivate;
}

/// Computes unified Primary + Secondary selection state for keyboard arrow /
/// Home / End navigation inside a Composite Listbox viewport.
DesktopSelectionUpdate computeDesktopKeyboardNavigation({
  required List<FileEntry> visibleEntries,
  required Set<String> currentSelectedPaths,
  required int? currentFocusedIndex,
  required String? currentAnchorPath,
  required int nextIndex,
  required bool extendSelection,
}) {
  if (visibleEntries.isEmpty) {
    return const DesktopSelectionUpdate(
      selectedPaths: <String>{},
      focusedIndex: null,
      anchorPath: null,
    );
  }
  final clamped = nextIndex.clamp(0, visibleEntries.length - 1);
  if (extendSelection) {
    var anchorIdx = currentAnchorPath != null
        ? visibleEntries.indexWhere((e) => e.path == currentAnchorPath)
        : -1;
    if (anchorIdx < 0) {
      anchorIdx = (currentFocusedIndex ?? clamped).clamp(
        0,
        visibleEntries.length - 1,
      );
    }
    final start = anchorIdx < clamped ? anchorIdx : clamped;
    final end = anchorIdx > clamped ? anchorIdx : clamped;
    final nextSelected = <String>{
      for (var i = start; i <= end; i++) visibleEntries[i].path,
    };
    return DesktopSelectionUpdate(
      selectedPaths: nextSelected,
      focusedIndex: clamped,
      anchorPath: visibleEntries[anchorIdx].path,
    );
  }
  final target = visibleEntries[clamped];
  return DesktopSelectionUpdate(
    selectedPaths: <String>{target.path},
    focusedIndex: clamped,
    anchorPath: target.path,
  );
}

/// Shared Desktop file viewport powering BOTH Primary Explorer and Secondary
/// Split View panes:
/// - Details table ([DesktopSortHeader] + `ListView.builder`) and Poster/Thumbnail
///   `GridView.builder` with `Ctrl/Cmd + Wheel` live tile zoom
/// - Unified Loading / Empty / Hidden-dotfiles / 2FA & Folder-Password error card
///   / 200-item incremental pagination footer / blank-area context menu
/// - Composite Listbox keyboard focus (`↑/↓`, `Shift+↑/↓`, `Home/End`, `Enter`,
///   `Shift+F10` / `ContextMenu`) with WCAG AA focus outlines and exact auto-scroll
/// - In-app native Flutter drag-and-drop (`Draggable` rows/cards, subfolder
///   `DragTarget`, and full-pane `DragTarget` for left ↔ right transfers)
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
class DesktopFileViewportState extends ConsumerState<DesktopFileViewport> {
  final Map<String, BuildContext> _itemContexts = <String, BuildContext>{};
  final GlobalKey _surfaceKey = GlobalKey();
  final ValueNotifier<({Object owner, DesktopDropDecision decision})?>
  _dragHoverFeedback =
      ValueNotifier<({Object owner, DesktopDropDecision decision})?>(null);
  bool _viewportFocused = false;
  bool _surfaceDropHovering = false;
  bool _surfaceDropIsMove = false;
  int _surfaceDropCount = 0;
  DesktopDragPayload? _surfaceTrackedPayload;
  double _lastViewportWidth = 0;

  @override
  void dispose() {
    _stopSurfaceTracking();
    _dragHoverFeedback.dispose();
    super.dispose();
  }

  void _startSurfaceTracking(DesktopDragPayload payload) {
    if (_surfaceTrackedPayload == null) {
      HardwareKeyboard.instance.addHandler(_onSurfaceHardwareKey);
    }
    _surfaceTrackedPayload = payload;
  }

  void _stopSurfaceTracking() {
    final payload = _surfaceTrackedPayload;
    if (payload != null) {
      payload.clearHover(this);
      HardwareKeyboard.instance.removeHandler(_onSurfaceHardwareKey);
      _surfaceTrackedPayload = null;
    }
  }

  bool _onSurfaceHardwareKey(KeyEvent event) {
    final payload = _surfaceTrackedPayload;
    if (payload == null || !mounted) return false;
    _applySurfaceDecision(
      payload,
      _evaluateDropForDir(payload, widget.state.path),
    );
    return false;
  }

  void _applySurfaceDecision(
    DesktopDragPayload payload,
    DesktopDropDecision decision,
  ) {
    payload.reportHover(this, decision);
    if (mounted &&
        (_surfaceDropHovering != decision.accepted ||
            _surfaceDropIsMove != decision.isMove ||
            _surfaceDropCount != payload.entries.length)) {
      setState(() {
        _surfaceDropHovering = decision.accepted;
        _surfaceDropIsMove = decision.isMove;
        _surfaceDropCount = payload.entries.length;
      });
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
      const pad = 14.0;
      const spacing = 12.0;
      final usableW = _lastViewportWidth - pad * 2;
      final crossAxisCount =
          ((usableW + spacing) / (widget.gridTileExtent + spacing))
              .ceil()
              .clamp(1, 32);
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
  }) {
    final dstSid = widget.serverId;
    if (dstSid == null) {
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
      copyModifierPressed: isDesktopCopyModifierPressed(
        platform: Theme.of(context).platform,
      ),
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
    if (ModalRoute.of(context)?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    if (_isAnyTextFieldFocused()) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final entries = widget.visibleEntries;
    final isShift = HardwareKeyboard.instance.isShiftPressed;
    final isCtrlOrMeta =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final isAlt = HardwareKeyboard.instance.isAltPressed;

    // Context menu shortcut: Shift+F10 or dedicated ContextMenu key.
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

    if (entries.isEmpty) {
      return KeyEventResult.ignored;
    }

    // ArrowDown / ArrowUp / Home / End composite listbox navigation.
    if (!isCtrlOrMeta && !isAlt && widget.onKeyboardMoveFocus != null) {
      int? nextIdx;
      if (key == LogicalKeyboardKey.arrowDown) {
        nextIdx = widget.focusedIndex == null
            ? 0
            : (widget.focusedIndex! + 1).clamp(0, entries.length - 1);
      } else if (key == LogicalKeyboardKey.arrowUp) {
        nextIdx = widget.focusedIndex == null
            ? entries.length - 1
            : (widget.focusedIndex! - 1).clamp(0, entries.length - 1);
      } else if (key == LogicalKeyboardKey.home) {
        nextIdx = 0;
      } else if (key == LogicalKeyboardKey.end) {
        nextIdx = entries.length - 1;
      }
      if (nextIdx != null) {
        widget.onKeyboardMoveFocus!(nextIdx, extendSelection: isShift);
        scrollIndexIntoView(nextIdx, touchFriendly: touchFriendly);
        return KeyEventResult.handled;
      }
    }

    // Enter activates focused entry only when the viewport listbox itself holds
    // primary focus (never hijacking Enter from a focused trailing ⋮ button).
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

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final state = widget.state;

    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (widget.showInlineErrorState && state.errorMessage != null) {
      final formatted = formatCoreError(state.errorMessage!, strings);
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
                      label: Text(strings.l10n.verifyTwoFactorAction),
                    ),
                  if (state.requiresPassword && widget.onUnlockPassword != null)
                    FilledButton.icon(
                      onPressed: widget.onUnlockPassword,
                      icon: const Icon(Icons.lock_open_rounded, size: 16),
                      label: Text(strings.l10n.unlock),
                    ),
                  if (widget.onRetry != null)
                    OutlinedButton.icon(
                      onPressed: widget.onRetry,
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: Text(strings.l10n.retry),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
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
          late final double effSizeW;
          late final double effModW;
          if (widget.sizeColWidth != null && widget.modifiedColWidth != null) {
            final maxExtra = (constraints.maxWidth - 220).clamp(160.0, 520.0);
            var sizeW = widget.sizeColWidth!;
            var modW = widget.modifiedColWidth!;
            if (sizeW + modW > maxExtra) {
              final ratio = maxExtra / (sizeW + modW);
              sizeW = (sizeW * ratio).clamp(64.0, 220.0);
              modW = (modW * ratio).clamp(96.0, 280.0);
            }
            effSizeW = sizeW;
            effModW = modW;
          } else {
            final maxExtra = (constraints.maxWidth - 200).clamp(140.0, 320.0);
            effSizeW = (maxExtra * 0.42).clamp(64.0, 112.0);
            effModW = (maxExtra * 0.58).clamp(96.0, 168.0);
          }

          Widget surfaceBody = GestureDetector(
            key: _surfaceKey,
            behavior: HitTestBehavior.translucent,
            onTapDown: (_) {
              if (!widget.viewportFocusNode.hasFocus) {
                widget.viewportFocusNode.requestFocus();
              }
            },
            onSecondaryTapDown: (details) {
              if (!widget.viewportFocusNode.hasFocus) {
                widget.viewportFocusNode.requestFocus();
              }
              widget.onBlankContextMenu(details.globalPosition);
            },
            child: _buildEntriesSurface(
              context,
              strings: strings,
              sizeColWidth: effSizeW,
              modifiedColWidth: effModW,
              touchFriendly: isTouchPrimary,
              srcCanMove: srcPerms.canMove,
            ),
          );

          if (widget.enableDragDrop &&
              widget.serverId != null &&
              widget.onAcceptDrop != null) {
            surfaceBody = _wrapViewportDropTarget(
              context,
              strings: strings,
              child: surfaceBody,
            );
          }

          return Column(
            children: [
              if (widget.viewMode == DesktopViewMode.details) ...[
                DesktopSortHeader(
                  field: state.sortField,
                  ascending: state.ascending,
                  sizeWidth: effSizeW,
                  modifiedWidth: effModW,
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

  Widget _wrapViewportDropTarget(
    BuildContext context, {
    required AppStrings strings,
    required Widget child,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final dstLabel = widget.state.path == '/'
        ? strings.l10n.home
        : widget.state.path.split('/').where((s) => s.isNotEmpty).lastOrNull ??
              widget.state.path;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = _evaluateDropForDir(details.data, widget.state.path);
        final track = decision.accepted || decision.canAcceptWithCopyModifier;
        if (track) {
          _startSurfaceTracking(details.data);
        }
        _applySurfaceDecision(details.data, decision);
        return track;
      },
      onMove: (details) {
        _startSurfaceTracking(details.data);
        _applySurfaceDecision(
          details.data,
          _evaluateDropForDir(details.data, widget.state.path),
        );
      },
      onLeave: (_) {
        _stopSurfaceTracking();
        if (_surfaceDropHovering && mounted) {
          setState(() => _surfaceDropHovering = false);
        }
      },
      onAcceptWithDetails: (details) {
        _stopSurfaceTracking();
        if (_surfaceDropHovering && mounted) {
          setState(() => _surfaceDropHovering = false);
        }
        final decision = _evaluateDropForDir(details.data, widget.state.path);
        if (!decision.accepted) return;
        unawaited(
          widget.onAcceptDrop!(
            details.data,
            widget.state.path,
            decision.isMove,
          ),
        );
      },
      builder: (context, _, _) {
        if (!_surfaceDropHovering) return child;
        final accent = _surfaceDropIsMove ? scheme.primary : scheme.secondary;
        final onAccent = _surfaceDropIsMove
            ? scheme.onPrimary
            : scheme.onSecondary;
        final bannerText = _surfaceDropIsMove
            ? strings.l10n.dragMoveItemsTo(_surfaceDropCount, dstLabel)
            : strings.l10n.dragCopyItemsTo(_surfaceDropCount, dstLabel);
        return Stack(
          fit: StackFit.expand,
          children: [
            child,
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.06),
                    border: Border.all(
                      color: accent.withValues(alpha: 0.72),
                      width: 2,
                    ),
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 14,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.22),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _surfaceDropIsMove
                              ? Icons.drive_file_move_outlined
                              : Icons.copy_rounded,
                          size: 15,
                          color: onAccent,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          bannerText,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: onAccent,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildEntriesSurface(
    BuildContext context, {
    required AppStrings strings,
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
                  ? strings.l10n.showHiddenDotfiles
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
                  '${strings.l10n.showHiddenDotfiles} (${widget.state.entries.length})',
                ),
              ),
            ],
          ],
        ),
      );
    }

    return widget.viewMode == DesktopViewMode.details
        ? _buildDetailsList(
            context,
            visible,
            strings: strings,
            sizeColWidth: sizeColWidth,
            modifiedColWidth: modifiedColWidth,
            touchFriendly: touchFriendly,
            srcCanMove: srcCanMove,
          )
        : _buildThumbnailGrid(
            context,
            visible,
            strings: strings,
            touchFriendly: touchFriendly,
            srcCanMove: srcCanMove,
          );
  }

  Widget _wrapItemWithDragAndDrop(
    BuildContext context, {
    required FileEntry entry,
    required AppStrings strings,
    required bool touchFriendly,
    required bool srcCanMove,
    required Widget child,
  }) {
    Widget result = _TrackedViewportItem(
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
      // Keep hit-testing locked strictly to the real pointer location while
      // visually offsetting the floating pill out of the cursor's way.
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
      result = _DesktopFolderDropTarget(
        folderEntry: entry,
        serverId: widget.serverId!,
        strings: strings,
        compactCard: widget.viewMode == DesktopViewMode.grid,
        evaluateDrop: (dragPayload, dstPerms) => _evaluateDropForDir(
          dragPayload,
          entry.path,
          dstPermsOverride: dstPerms,
        ),
        onAcceptDrop: (dragPayload, isMove) =>
            unawaited(widget.onAcceptDrop!(dragPayload, entry.path, isMove)),
        child: result,
      );
    }

    return result;
  }

  Widget _buildDetailsList(
    BuildContext context,
    List<FileEntry> entries, {
    required AppStrings strings,
    required double sizeColWidth,
    required double modifiedColWidth,
    required bool touchFriendly,
    required bool srcCanMove,
  }) {
    final rowExtent = (touchFriendly ? 50.0 : AppTheme.desktopRowHeight) + 4.0;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (widget.showLoadMore &&
            !widget.state.isLoadingMore &&
            notification.metrics.extentAfter < 500) {
          widget.onLoadMore();
        }
        return false;
      },
      child: Scrollbar(
        controller: widget.scrollController,
        interactive: true,
        child: ListView.builder(
          controller: widget.scrollController,
          padding: const EdgeInsets.symmetric(vertical: 6),
          itemExtent: rowExtent,
          itemCount: entries.length + (widget.showLoadMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= entries.length) {
              return DesktopLoadMoreRow(
                isLoading: widget.state.isLoadingMore,
                onLoadMore: widget.onLoadMore,
              );
            }
            final entry = entries[index];
            final isSelected = widget.selectedPaths.contains(entry.path);
            final isFocused = _viewportFocused && widget.focusedIndex == index;
            final tile = GestureDetector(
              onSecondaryTapDown: (details) {
                if (!widget.viewportFocusNode.hasFocus) {
                  widget.viewportFocusNode.requestFocus();
                }
                widget.onItemContextMenu(details.globalPosition, entry);
              },
              child: FileListTile(
                entry: entry,
                strings: strings,
                tabular: true,
                touchFriendly: touchFriendly,
                sizeColumnWidth: sizeColWidth,
                modifiedColumnWidth: modifiedColWidth,
                selected: isSelected,
                focused: isFocused,
                canRequestFocus: false,
                onTap: () {
                  if (!widget.viewportFocusNode.hasFocus) {
                    widget.viewportFocusNode.requestFocus();
                  }
                  widget.onItemTap(index, entry);
                },
                onActivate: () => widget.onItemActivate(entry),
                onMorePressed: (pos) => widget.onItemContextMenu(pos, entry),
              ),
            );
            return _wrapItemWithDragAndDrop(
              context,
              entry: entry,
              strings: strings,
              touchFriendly: touchFriendly,
              srcCanMove: srcCanMove,
              child: tile,
            );
          },
        ),
      ),
    );
  }

  Widget _buildThumbnailGrid(
    BuildContext context,
    List<FileEntry> entries, {
    required AppStrings strings,
    required bool touchFriendly,
    required bool srcCanMove,
  }) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (widget.showLoadMore &&
            !widget.state.isLoadingMore &&
            notification.metrics.extentAfter < 600) {
          widget.onLoadMore();
        }
        return false;
      },
      child: Listener(
        onPointerSignal: (signal) {
          if (signal is PointerScrollEvent) {
            final keys = HardwareKeyboard.instance.logicalKeysPressed;
            final ctrlOrMeta =
                keys.contains(LogicalKeyboardKey.controlLeft) ||
                keys.contains(LogicalKeyboardKey.controlRight) ||
                keys.contains(LogicalKeyboardKey.metaLeft) ||
                keys.contains(LogicalKeyboardKey.metaRight);
            if (ctrlOrMeta) {
              widget.onGridTileExtentChanged(
                (widget.gridTileExtent - signal.scrollDelta.dy * 0.25).clamp(
                  128.0,
                  260.0,
                ),
              );
            }
          }
        },
        child: Scrollbar(
          controller: widget.scrollController,
          interactive: true,
          child: GridView.builder(
            controller: widget.scrollController,
            padding: const EdgeInsets.all(14),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: widget.gridTileExtent,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              // 0.72 matches 2:3 vertical movie/anime posters + 2-line caption.
              childAspectRatio: 0.72,
            ),
            itemCount: entries.length + (widget.showLoadMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= entries.length) {
                return Center(
                  child: widget.state.isLoadingMore
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : OutlinedButton.icon(
                          onPressed: widget.onLoadMore,
                          icon: const Icon(Icons.expand_more_rounded, size: 18),
                          label: Text(strings.l10n.loadMore),
                        ),
                );
              }
              final entry = entries[index];
              final isSelected = widget.selectedPaths.contains(entry.path);
              final isFocused =
                  _viewportFocused && widget.focusedIndex == index;
              final card = RepaintBoundary(
                child: DesktopGridFileCard(
                  entry: entry,
                  serverId: widget.serverId,
                  selected: isSelected,
                  focused: isFocused,
                  canRequestFocus: false,
                  onTap: () {
                    if (!widget.viewportFocusNode.hasFocus) {
                      widget.viewportFocusNode.requestFocus();
                    }
                    widget.onItemTap(index, entry);
                  },
                  onSecondaryTapDown: (details) {
                    if (!widget.viewportFocusNode.hasFocus) {
                      widget.viewportFocusNode.requestFocus();
                    }
                    widget.onItemContextMenu(details.globalPosition, entry);
                  },
                ),
              );
              return _wrapItemWithDragAndDrop(
                context,
                entry: entry,
                strings: strings,
                touchFriendly: touchFriendly,
                srcCanMove: srcCanMove,
                child: card,
              );
            },
          ),
        ),
      ),
    );
  }
}

class _TrackedViewportItem extends StatefulWidget {
  const _TrackedViewportItem({
    required this.entryPath,
    required this.registry,
    required this.child,
  });

  final String entryPath;
  final Map<String, BuildContext> registry;
  final Widget child;

  @override
  State<_TrackedViewportItem> createState() => _TrackedViewportItemState();
}

class _TrackedViewportItemState extends State<_TrackedViewportItem> {
  @override
  void initState() {
    super.initState();
    widget.registry[widget.entryPath] = context;
  }

  @override
  void didUpdateWidget(covariant _TrackedViewportItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryPath != widget.entryPath) {
      if (identical(widget.registry[oldWidget.entryPath], context)) {
        widget.registry.remove(oldWidget.entryPath);
      }
      widget.registry[widget.entryPath] = context;
    }
  }

  @override
  void dispose() {
    if (identical(widget.registry[widget.entryPath], context)) {
      widget.registry.remove(widget.entryPath);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _DesktopFolderDropTarget extends ConsumerStatefulWidget {
  const _DesktopFolderDropTarget({
    required this.folderEntry,
    required this.serverId,
    required this.strings,
    required this.compactCard,
    required this.evaluateDrop,
    required this.onAcceptDrop,
    required this.child,
  });

  final FileEntry folderEntry;
  final String serverId;
  final AppStrings strings;
  final bool compactCard;
  final DesktopDropDecision Function(
    DesktopDragPayload payload,
    AccountPermissions? dstPerms,
  )
  evaluateDrop;
  final void Function(DesktopDragPayload payload, bool isMove) onAcceptDrop;
  final Widget child;

  @override
  ConsumerState<_DesktopFolderDropTarget> createState() =>
      _DesktopFolderDropTargetState();
}

class _DesktopFolderDropTargetState
    extends ConsumerState<_DesktopFolderDropTarget> {
  bool _hovering = false;
  bool _hoverMove = true;
  DesktopDragPayload? _trackedPayload;

  @override
  void dispose() {
    _stopTracking();
    super.dispose();
  }

  void _startTracking(DesktopDragPayload payload) {
    if (_trackedPayload == null) {
      HardwareKeyboard.instance.addHandler(_onHardwareKey);
    }
    _trackedPayload = payload;
  }

  void _stopTracking() {
    final payload = _trackedPayload;
    if (payload != null) {
      payload.clearHover(this);
      HardwareKeyboard.instance.removeHandler(_onHardwareKey);
      _trackedPayload = null;
    }
  }

  bool _onHardwareKey(KeyEvent event) {
    final payload = _trackedPayload;
    if (payload == null || !mounted) return false;
    _applyDecision(
      payload,
      widget.evaluateDrop(payload, _resolveFolderPerms()),
    );
    return false;
  }

  void _applyDecision(
    DesktopDragPayload payload,
    DesktopDropDecision decision,
  ) {
    payload.reportHover(this, decision);
    if (mounted &&
        (_hovering != decision.accepted || _hoverMove != decision.isMove)) {
      setState(() {
        _hovering = decision.accepted;
        _hoverMove = decision.isMove;
      });
    }
  }

  AccountPermissions? _resolveFolderPerms() {
    if (widget.serverId != kLocalServerId) {
      return ref.read(serverPermissionsProvider(widget.serverId)).value;
    }
    return ref
        .read(
          pathPermissionsProvider((
            serverId: kLocalServerId,
            path: widget.folderEntry.path,
          )),
        )
        .value;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = widget.evaluateDrop(
          details.data,
          _resolveFolderPerms(),
        );
        final track = decision.accepted || decision.canAcceptWithCopyModifier;
        if (track) {
          _startTracking(details.data);
        }
        _applyDecision(details.data, decision);
        return track;
      },
      onMove: (details) {
        _startTracking(details.data);
        _applyDecision(
          details.data,
          widget.evaluateDrop(details.data, _resolveFolderPerms()),
        );
      },
      onLeave: (_) {
        _stopTracking();
        if (_hovering && mounted) {
          setState(() => _hovering = false);
        }
      },
      onAcceptWithDetails: (details) {
        _stopTracking();
        if (_hovering && mounted) {
          setState(() => _hovering = false);
        }
        final decision = widget.evaluateDrop(
          details.data,
          _resolveFolderPerms(),
        );
        if (!decision.accepted) return;
        widget.onAcceptDrop(details.data, decision.isMove);
      },
      builder: (context, _, _) {
        if (!_hovering) return widget.child;
        final accent = _hoverMove ? scheme.primary : scheme.secondary;
        final onAccent = _hoverMove ? scheme.onPrimary : scheme.onSecondary;
        final hint = _hoverMove
            ? widget.strings.l10n.dragMoveSingleTo(widget.folderEntry.name)
            : widget.strings.l10n.dragCopySingleTo(widget.folderEntry.name);
        return Stack(
          fit: StackFit.passthrough,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                border: Border.all(color: accent, width: 2),
              ),
              child: widget.child,
            ),
            Positioned(
              left: 6,
              right: widget.compactCard ? 6 : 44,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: Align(
                  alignment: widget.compactCard
                      ? Alignment.center
                      : Alignment.centerRight,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: onAccent,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
