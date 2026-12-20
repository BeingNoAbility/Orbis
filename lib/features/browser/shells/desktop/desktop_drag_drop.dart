import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Returns true when [reason] represents a hard forbidden drop target that
/// should show an error badge, forbidden mouse cursor, and occlude outer
/// viewport drop targets (as opposed to `'noop'` or `'empty'`).
bool isHardDropRejection(String? reason) =>
    reason == 'readonly' ||
    reason == 'self' ||
    reason == 'descendant' ||
    reason == 'offline';

/// Returns true when `(serverId, path)` points to the non-writable Windows
/// virtual drive-list root (`'/'`) under local storage.
bool isWindowsVirtualLocalRoot({
  required String serverId,
  required String path,
  bool? isWindowsOverride,
}) {
  if (serverId != kLocalServerId) return false;
  final isWin = isWindowsOverride ?? (!kIsWeb && Platform.isWindows);
  return isWin && normalizeBoundaryPath(path) == '/';
}

/// Pointer-ID-scoped guard preventing a right-click `PointerDownEvent` that
/// cancelled an active drag from ALSO opening a context menu, without arming
/// any time-based cooldown that could swallow the user's next normal right-click.
///
/// On desktop platforms where left-hold + right-click arrives as a
/// `PointerMoveEvent` (`buttons & kSecondaryMouseButton != 0`), this guard is
/// never armed because no secondary `PointerDownEvent` occurred.
abstract final class DesktopDragCancelGuard {
  static final Set<int> _suppressedPointers = <int>{};
  static bool _routeAttached = false;

  /// Marks [pointerId] (from a secondary `PointerDownEvent` that cancelled an
  /// active drag) as suppressed until its matching `PointerUpEvent` /
  /// `PointerCancelEvent` completes.
  static void suppressPointer(int pointerId) {
    _suppressedPointers.add(pointerId);
    if (!_routeAttached) {
      _routeAttached = true;
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointerEvent);
    }
  }

  /// True while [pointerId] is being suppressed after cancelling a drag.
  static bool isSuppressed(int pointerId) =>
      _suppressedPointers.contains(pointerId);

  /// True when an in-flight secondary-button `PointerDownEvent` just cancelled
  /// a drag and its secondary tap callback should be ignored.
  static bool get isSecondaryTapSuppressed => _suppressedPointers.isNotEmpty;

  static void _onPointerEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _suppressedPointers.remove(event.pointer);
      if (_suppressedPointers.isEmpty && _routeAttached) {
        _routeAttached = false;
        GestureBinding.instance.pointerRouter.removeGlobalRoute(
          _onPointerEvent,
        );
      }
    }
  }

  /// Resets guard state between tests.
  @visibleForTesting
  static void reset() {
    _suppressedPointers.clear();
    if (_routeAttached) {
      _routeAttached = false;
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointerEvent);
    }
  }
}

/// Process-wide coordinator for an active Desktop Explorer drag session.
///
/// Uses lightweight [ValueNotifier]s (zero global Riverpod rebuild fan-out) to:
/// - Broadcast the live global pointer coordinate so Primary & Secondary split
///   viewports can run edge auto-scroll independently despite pointer capture.
/// - Track the active hovered [DesktopDropDecision] for the topmost transparent
///   forbidden-cursor [OverlayEntry].
/// - Re-trigger `_DragAvatar` hit-testing after every edge auto-scroll frame.
/// - Allow external callers (tab/section switch, dialogs) to cancel an active drag.
abstract final class DesktopDragSession {
  /// True while an in-app desktop drag is currently active.
  static final ValueNotifier<bool> isActive = ValueNotifier<bool>(false);

  /// Current global pointer position during an active drag (`null` when idle).
  static final ValueNotifier<Offset?> globalPosition = ValueNotifier<Offset?>(
    null,
  );

  /// Current drop decision from the hovered target (`null` when idle or neutral).
  static final ValueNotifier<DesktopDropDecision?> activeHoverDecision =
      ValueNotifier<DesktopDropDecision?>(null);

  static _CancellableDrag? _activeDrag;
  static Object? _hoverOwner;

  /// Re-runs Flutter `_DragAvatar` hit-testing at the latest global pointer
  /// coordinate (called after edge auto-scroll frames so hovering folders
  /// immediately stay in sync under a stationary cursor).
  static void requestRehitTest() {
    _activeDrag?.rehitTest();
  }

  /// Programmatically cancels any active drag (e.g. tab/section change).
  static void cancelActiveDrag() {
    _activeDrag?.cancelFromOutside();
  }

  static void _begin(_CancellableDrag drag, Offset initialPosition) {
    final prev = _activeDrag;
    if (prev != null && !identical(prev, drag)) {
      prev.cancelFromOutside();
    }
    _activeDrag = drag;
    _hoverOwner = null;
    activeHoverDecision.value = null;
    isActive.value = true;
    globalPosition.value = initialPosition;
  }

  static void _updatePosition(_CancellableDrag drag, Offset pos) {
    if (!identical(_activeDrag, drag)) return;
    if (globalPosition.value != pos) {
      globalPosition.value = pos;
    }
  }

  static void _reportHover(Object owner, DesktopDropDecision decision) {
    if (!isActive.value) return;
    final cur = activeHoverDecision.value;
    if (cur == null ||
        !identical(_hoverOwner, owner) ||
        cur.accepted != decision.accepted ||
        cur.isMove != decision.isMove ||
        cur.reason != decision.reason) {
      _hoverOwner = owner;
      activeHoverDecision.value = decision;
    }
  }

  static void _clearHover(Object owner) {
    if (identical(_hoverOwner, owner)) {
      _hoverOwner = null;
      activeHoverDecision.value = null;
    }
  }

  static void _end(_CancellableDrag drag) {
    if (!identical(_activeDrag, drag)) return;
    _activeDrag = null;
    _hoverOwner = null;
    activeHoverDecision.value = null;
    globalPosition.value = null;
    isActive.value = false;
  }

  /// Resets session state between tests.
  @visibleForTesting
  static void reset() {
    final active = _activeDrag;
    _activeDrag = null;
    active?.cancelFromOutside();
    _hoverOwner = null;
    activeHoverDecision.value = null;
    globalPosition.value = null;
    isActive.value = false;
    DesktopDragCancelGuard.reset();
  }
}

/// Immutable drag payload carried by in-app Desktop Explorer drag operations
/// (list rows & grid cards -> subfolders, breadcrumbs, sidebar, or opposite Split Pane).
@immutable
class DesktopDragPayload {
  /// Creates a drag payload.
  const DesktopDragPayload({
    required this.sourcePane,
    required this.srcServerId,
    required this.fallbackSrcDir,
    required this.entries,
    this.hoverFeedback,
  });

  /// Pane that originated the drag (`primary` or `secondary`).
  final BrowserPaneId sourcePane;

  /// Owning server ID (`kLocalServerId` or configured remote server ID).
  final String srcServerId;

  /// Fallback parent directory when an entry carries an empty path.
  final String fallbackSrcDir;

  /// One or more dragged entries (single item or active multi-selection).
  final List<FileEntry> entries;

  /// Optional live hover decision reported by the currently hovered drop target
  /// so [DesktopDragFeedbackPill] always matches cross-site/cross-drive Copy
  /// semantics, mid-drag `Ctrl`/`Option` toggles, and hard rejection reasons.
  final ValueNotifier<({Object owner, DesktopDropDecision decision})?>?
  hoverFeedback;

  /// Reports [decision] from [owner] to the live floating pill and cursor overlay.
  void reportHover(Object owner, DesktopDropDecision decision) {
    final notifier = hoverFeedback;
    final showBadge = decision.accepted || isHardDropRejection(decision.reason);
    if (showBadge) {
      if (notifier != null) {
        final cur = notifier.value;
        if (cur == null ||
            !identical(cur.owner, owner) ||
            cur.decision.accepted != decision.accepted ||
            cur.decision.isMove != decision.isMove ||
            cur.decision.reason != decision.reason) {
          notifier.value = (owner: owner, decision: decision);
        }
      }
      DesktopDragSession._reportHover(owner, decision);
    } else {
      if (notifier != null && identical(notifier.value?.owner, owner)) {
        notifier.value = null;
      }
      DesktopDragSession._clearHover(owner);
    }
  }

  /// Clears live hover feedback when [owner] is no longer hovered.
  void clearHover(Object owner) {
    final notifier = hoverFeedback;
    if (notifier != null && identical(notifier.value?.owner, owner)) {
      notifier.value = null;
    }
    DesktopDragSession._clearHover(owner);
  }
}

/// Pure evaluation outcome for dropping a [DesktopDragPayload] onto a destination.
@immutable
class DesktopDropDecision {
  /// Creates a drop decision.
  const DesktopDropDecision({
    required this.accepted,
    required this.isMove,
    this.reason,
    this.canAcceptWithCopyModifier = false,
  });

  /// Whether dropping onto the destination is valid and allowed.
  final bool accepted;

  /// True for Move, false for Copy (only meaningful when [accepted] is true).
  final bool isMove;

  /// Optional machine-readable rejection reason (`empty`, `self`, `descendant`,
  /// `readonly`, `offline`, `noop`).
  final String? reason;

  /// True when a same-directory Move is currently a no-op (`accepted == false`)
  /// yet pressing `Ctrl`/`Option` mid-drag would turn it into a valid Copy.
  final bool canAcceptWithCopyModifier;
}

/// Returns true when the platform's Copy-modifier key is currently held
/// (`Alt/Option` on macOS, `Ctrl` on Windows / Linux / other).
bool isDesktopCopyModifierPressed({TargetPlatform? platform}) {
  final isMac =
      platform == TargetPlatform.macOS ||
      (platform == null && !kIsWeb && Platform.isMacOS);
  return isMac
      ? HardwareKeyboard.instance.isAltPressed
      : HardwareKeyboard.instance.isControlPressed;
}

String _entryParentDir(FileEntry entry, String fallbackSrcDir) {
  final rawParent = entry.path.isNotEmpty
      ? p.posix.dirname(entry.path)
      : fallbackSrcDir;
  if (rawParent.isEmpty || rawParent == '.') return '/';
  return normalizeBoundaryPath(rawParent);
}

bool _isDriveLetterSegment(String seg) {
  if (seg.length != 2 || seg.codeUnitAt(1) != 0x3A) return false;
  final c = seg.codeUnitAt(0);
  return (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
}

/// Resolves a logical volume/root identity so cross-drive Windows drags
/// (`C:\` -> `D:\`), cross-UNC share drags, and cross-volume Android drags
/// default to Copy just like OS file managers, while same-volume drags default
/// to Move.
String resolveDragLogicalVolumeKey({
  required String serverId,
  required String path,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
}) {
  if (serverId != kLocalServerId) {
    return 'remote:$serverId';
  }
  final norm = normalizeBoundaryPath(path);
  if (isAndroid) {
    final eff = resolveEffectiveRootPath(
      serverId: kLocalServerId,
      currentPath: norm,
      localRoots: localRoots,
      isAndroid: true,
    );
    return 'android:$eff';
  }
  final segments = norm
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList(growable: false);
  if (segments.length >= 3 && segments.first == '__unc__') {
    return 'unc:${segments[1].toLowerCase()}/${segments[2].toLowerCase()}';
  }
  if (segments.isNotEmpty && _isDriveLetterSegment(segments.first)) {
    return 'drive:${segments.first.toLowerCase()}';
  }
  return 'posix:/';
}

/// Pure drop target validator & Move/Copy resolver for Desktop in-app drag-and-drop.
///
/// Rules (aligned with Windows Explorer / macOS Finder):
/// 1. Rejects empty payloads, dropping onto a dragged entry itself, or dropping
///    a folder into one of its own descendants.
/// 2. Same site AND same logical root/drive defaults to **Move**, switching to
///    **Copy** when [copyModifierPressed] (`Ctrl` on Win/Linux, `Option` on macOS).
///    Cross-site or cross-drive drags default to **Copy**.
/// 3. If source lacks move permission (or destination denies move) while Copy is
///    allowed into destination, gracefully degrades to **Copy**; otherwise rejects
///    read-only targets.
/// 4. Rejects same-site Move when every dragged entry already resides directly
///    inside [dstDir] (no-op).
DesktopDropDecision evaluateDesktopDrop({
  required DesktopDragPayload payload,
  required String dstServerId,
  required String dstDir,
  required AccountPermissions srcPerms,
  required AccountPermissions dstPerms,
  required List<LocalRootEntry> localRoots,
  required bool isAndroid,
  bool? copyModifierPressed,
}) {
  if (payload.entries.isEmpty) {
    return const DesktopDropDecision(
      accepted: false,
      isMove: false,
      reason: 'empty',
    );
  }
  final normDst = normalizeBoundaryPath(dstDir);
  final sameSite = payload.srcServerId == dstServerId;

  if (sameSite) {
    for (final entry in payload.entries) {
      final normEntry = normalizeBoundaryPath(entry.path);
      if (normEntry == normDst) {
        return const DesktopDropDecision(
          accepted: false,
          isMove: false,
          reason: 'self',
        );
      }
      if (entry.isDir && isPathWithinBoundary(normDst, normEntry)) {
        return const DesktopDropDecision(
          accepted: false,
          isMove: false,
          reason: 'descendant',
        );
      }
    }
  }

  final dstVol = resolveDragLogicalVolumeKey(
    serverId: dstServerId,
    path: normDst,
    localRoots: localRoots,
    isAndroid: isAndroid,
  );
  final allSameVolume =
      sameSite &&
      payload.entries.every((entry) {
        final parent = _entryParentDir(entry, payload.fallbackSrcDir);
        final srcVol = resolveDragLogicalVolumeKey(
          serverId: payload.srcServerId,
          path: parent,
          localRoots: localRoots,
          isAndroid: isAndroid,
        );
        return srcVol == dstVol;
      });

  final forceCopy = copyModifierPressed ?? isDesktopCopyModifierPressed();
  final prefersMove = allSameVolume && !forceCopy;

  final canMove =
      srcPerms.canMove &&
      canAcceptTransferInto(
        srcServerId: payload.srcServerId,
        dstServerId: dstServerId,
        isMove: true,
        dstPerms: dstPerms,
      );
  final canCopy = canAcceptTransferInto(
    srcServerId: payload.srcServerId,
    dstServerId: dstServerId,
    isMove: false,
    dstPerms: dstPerms,
  );

  late final bool effectiveMove;
  if (prefersMove) {
    if (canMove) {
      effectiveMove = true;
    } else if (canCopy) {
      effectiveMove = false;
    } else {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
  } else {
    if (canCopy) {
      effectiveMove = false;
    } else {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
  }

  if (sameSite && effectiveMove) {
    final allAlreadyInDst = payload.entries.every(
      (entry) => _entryParentDir(entry, payload.fallbackSrcDir) == normDst,
    );
    if (allAlreadyInDst) {
      return DesktopDropDecision(
        accepted: false,
        isMove: true,
        reason: 'noop',
        canAcceptWithCopyModifier: canCopy,
      );
    }
  }

  return DesktopDropDecision(accepted: true, isMove: effectiveMove);
}

/// Live-updating frosted floating pill shown under the pointer while dragging
/// items inside Desktop Explorer.
class DesktopDragFeedbackPill extends StatefulWidget {
  /// Creates the floating drag feedback pill.
  const DesktopDragFeedbackPill({
    required this.payload,
    required this.strings,
    required this.srcCanMove,
    super.key,
  });

  /// Dragged items payload.
  final DesktopDragPayload payload;

  /// Localized strings.
  final AppStrings strings;

  /// Whether the source directory allows Move (when false, pill shows Copy).
  final bool srcCanMove;

  @override
  State<DesktopDragFeedbackPill> createState() =>
      _DesktopDragFeedbackPillState();
}

class _DesktopDragFeedbackPillState extends State<DesktopDragFeedbackPill> {
  late bool _copyModifier;

  @override
  void initState() {
    super.initState();
    _copyModifier = isDesktopCopyModifierPressed();
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    widget.payload.hoverFeedback?.addListener(_onHoverChanged);
  }

  @override
  void didUpdateWidget(covariant DesktopDragFeedbackPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.payload.hoverFeedback != widget.payload.hoverFeedback) {
      oldWidget.payload.hoverFeedback?.removeListener(_onHoverChanged);
      widget.payload.hoverFeedback?.addListener(_onHoverChanged);
    }
  }

  @override
  void dispose() {
    widget.payload.hoverFeedback?.removeListener(_onHoverChanged);
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    super.dispose();
  }

  void _onHoverChanged() {
    if (mounted) setState(() {});
  }

  bool _onHardwareKey(KeyEvent event) {
    final next = isDesktopCopyModifierPressed();
    if (next != _copyModifier && mounted) {
      setState(() => _copyModifier = next);
    }
    return false;
  }

  String _rejectionBadgeText(String? reason) {
    final l10n = widget.strings.l10n;
    return switch (reason) {
      'readonly' => l10n.dragRejectedReadOnly,
      'self' || 'descendant' => l10n.dragRejectedSelfOrDescendant,
      'offline' => l10n.dragRejectedLocalEngineOffline,
      _ => l10n.dragCannotDropHere,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = widget.strings.l10n;
    final entries = widget.payload.entries;
    if (entries.isEmpty) return const SizedBox.shrink();
    final first = entries.first;
    final count = entries.length;
    final hoveredDecision = widget.payload.hoverFeedback?.value?.decision;
    final isRejected =
        hoveredDecision != null &&
        !hoveredDecision.accepted &&
        isHardDropRejection(hoveredDecision.reason);
    final isCopyMode = hoveredDecision != null && hoveredDecision.accepted
        ? !hoveredDecision.isMove
        : (_copyModifier || !widget.srcCanMove);
    final badgeLabel = isRejected
        ? _rejectionBadgeText(hoveredDecision.reason)
        : (isCopyMode ? l10n.dragCopyLabel : l10n.dragMoveLabel);
    final isMac = Theme.of(context).platform == TargetPlatform.macOS;
    final subtitleHint = (!isRejected && !isCopyMode)
        ? (isMac
              ? l10n.dragHoldOptionWithCancelHint
              : l10n.dragHoldCtrlWithCancelHint)
        : l10n.dragCancelHint;

    final badgeBg = isRejected
        ? scheme.errorContainer
        : (isCopyMode ? scheme.secondaryContainer : scheme.primaryContainer);
    final badgeFg = isRejected
        ? scheme.onErrorContainer
        : (isCopyMode
              ? scheme.onSecondaryContainer
              : scheme.onPrimaryContainer);
    final badgeIcon = isRejected
        ? Icons.block_rounded
        : (isCopyMode ? Icons.copy_rounded : Icons.drive_file_move_outlined);
    final badgeDisplayText = (!isRejected && count > 1)
        ? '$badgeLabel $count'
        : badgeLabel;

    return IgnorePointer(
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: AppTheme.frostedPanel(
            context,
            borderRadius: AppTheme.radiusLg,
            blurSigma: 18,
            elevated: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FileTypeBadge(fileType: first.fileType, size: 28),
                  const SizedBox(width: 9),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          count == 1
                              ? first.name
                              : '${first.name} (+${count - 1})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          subtitleHint,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 210),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(badgeIcon, size: 13, color: badgeFg),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              badgeDisplayText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: badgeFg,
                                fontWeight: FontWeight.w700,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DragLaunchContext<T extends Object> {
  T? data;
  OverlayState? overlayState;
}

/// Adaptive desktop [Draggable] that:
/// - Starts immediately on mouse/trackpad/stylus drags once pointer travel
///   exceeds 6px (eliminating accidental drags during clicks/double-clicks).
/// - Requires a long press on touch pointers (and when [touchPrimary] is true)
///   so vertical finger scrolling inside `ListView`/`GridView` never collides
///   with drag-and-drop.
/// - Wraps active drags in [_CancellableDrag] so `Esc`, right-click, and app
///   focus loss cancel immediately with guaranteed cleanup (even if the source
///   row scrolls offscreen and unmounts), drives [DesktopDragSession] global
///   coordinates for cross-pane edge auto-scroll, and mounts a translucent
///   topmost cursor overlay for `SystemMouseCursors.forbidden`.
class DesktopAdaptiveDraggable<T extends Object> extends StatefulWidget {
  /// Creates an adaptive desktop draggable.
  const DesktopAdaptiveDraggable({
    required this.child,
    required this.feedback,
    this.data,
    this.childWhenDragging,
    this.feedbackOffset = Offset.zero,
    this.dragAnchorStrategy = childDragAnchorStrategy,
    this.maxSimultaneousDrags,
    this.onDragStarted,
    this.onDragEnd,
    this.onDraggableCanceled,
    this.onDragCompleted,
    this.rootOverlay = false,
    this.touchPrimary = false,
    super.key,
  });

  /// Resting widget displayed when not dragging.
  final Widget child;

  /// Floating feedback widget shown beneath the pointer while dragging.
  final Widget feedback;

  /// Dragged payload data.
  final T? data;

  /// Optional placeholder shown in place of [child] while dragging.
  final Widget? childWhenDragging;

  /// Hit-test offset for [feedback].
  final Offset feedbackOffset;

  /// Anchor strategy positioning [feedback] relative to the pointer.
  final DragAnchorStrategy dragAnchorStrategy;

  /// Optional maximum concurrent drags.
  final int? maxSimultaneousDrags;

  /// Invoked when the drag begins.
  final VoidCallback? onDragStarted;

  /// Invoked when the drag completes or is cancelled.
  final DragEndCallback? onDragEnd;

  /// Invoked when the drag ends without an accepting target.
  final DraggableCanceledCallback? onDraggableCanceled;

  /// Invoked when a target accepts the drag.
  final VoidCallback? onDragCompleted;

  /// Whether to insert feedback and cursor overlays into the root [Overlay].
  final bool rootOverlay;

  /// When true (e.g. Android/iOS wide tablet), always requires long-press.
  final bool touchPrimary;

  @override
  State<DesktopAdaptiveDraggable<T>> createState() =>
      _DesktopAdaptiveDraggableState<T>();
}

class _DesktopAdaptiveDraggableState<T extends Object>
    extends State<DesktopAdaptiveDraggable<T>> {
  final _DragLaunchContext<T> _launchContext = _DragLaunchContext<T>();

  @override
  Widget build(BuildContext context) {
    _launchContext
      ..data = widget.data
      ..overlayState = Overlay.maybeOf(
        context,
        rootOverlay: widget.rootOverlay,
      );
    return _DesktopAdaptiveDraggableCore<T>(
      launchContext: _launchContext,
      data: widget.data,
      childWhenDragging: widget.childWhenDragging,
      feedbackOffset: widget.feedbackOffset,
      dragAnchorStrategy: widget.dragAnchorStrategy,
      maxSimultaneousDrags: widget.maxSimultaneousDrags,
      onDragStarted: widget.onDragStarted,
      onDragEnd: widget.onDragEnd,
      onDraggableCanceled: widget.onDraggableCanceled,
      onDragCompleted: widget.onDragCompleted,
      rootOverlay: widget.rootOverlay,
      touchPrimary: widget.touchPrimary,
      feedback: widget.feedback,
      child: widget.child,
    );
  }
}

class _DesktopAdaptiveDraggableCore<T extends Object> extends Draggable<T> {
  const _DesktopAdaptiveDraggableCore({
    required this.launchContext,
    required super.child,
    required super.feedback,
    required this.touchPrimary,
    super.data,
    super.childWhenDragging,
    super.feedbackOffset,
    super.dragAnchorStrategy,
    super.maxSimultaneousDrags,
    super.onDragStarted,
    super.onDragEnd,
    super.onDraggableCanceled,
    super.onDragCompleted,
    super.rootOverlay,
  });

  final _DragLaunchContext<T> launchContext;
  final bool touchPrimary;

  GestureMultiDragStartCallback _wrapStart(
    GestureMultiDragStartCallback baseStart,
  ) {
    return (Offset position) {
      final inner = baseStart(position);
      if (inner == null) return null;
      final currentData = launchContext.data;
      final hoverFeedback = currentData is DesktopDragPayload
          ? currentData.hoverFeedback
          : null;
      return _CancellableDrag(
        inner: inner,
        initialPosition: position,
        overlayState: launchContext.overlayState,
        hoverFeedback: hoverFeedback,
      );
    };
  }

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) {
    if (touchPrimary) {
      return DelayedMultiDragGestureRecognizer(
          delay: kLongPressTimeout,
          allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
        )
        ..onStart = _wrapStart((position) {
          final drag = onStart(position);
          if (drag != null) {
            HapticFeedback.selectionClick();
          }
          return drag;
        });
    }
    return _DesktopAdaptiveMultiDragRecognizer()..onStart = _wrapStart(onStart);
  }
}

/// Lifecycle-independent proxy around Flutter's `_DragAvatar` guaranteeing:
/// - Immediate native cancellation on `Esc`, right-click, and app focus loss.
/// - Idempotent teardown even if the originating row unmounts during scroll.
/// - Translucent topmost cursor overlay switching to `SystemMouseCursors.forbidden`.
/// - On-demand `rehitTest()` after edge auto-scroll frames.
class _CancellableDrag with WidgetsBindingObserver implements Drag {
  _CancellableDrag({
    required this.inner,
    required Offset initialPosition,
    required OverlayState? overlayState,
    required this.hoverFeedback,
  }) : _lastGlobalPosition = initialPosition {
    DesktopDragSession._begin(this, initialPosition);
    FocusManager.instance.addEarlyKeyEventHandler(_onEarlyKeyEvent);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onGlobalPointerEvent);
    WidgetsBinding.instance.addObserver(this);
    if (overlayState != null && overlayState.mounted) {
      _cursorOverlayEntry = OverlayEntry(
        builder: (context) => Positioned.fill(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) {
              if (!_finished && (event.buttons & kSecondaryMouseButton) != 0) {
                DesktopDragCancelGuard.suppressPointer(event.pointer);
                _triggerCancel();
              }
            },
            child: ValueListenableBuilder<DesktopDropDecision?>(
              valueListenable: DesktopDragSession.activeHoverDecision,
              builder: (context, decision, _) {
                final isForbidden =
                    decision != null &&
                    !decision.accepted &&
                    isHardDropRejection(decision.reason);
                return MouseRegion(
                  opaque: false,
                  hitTestBehavior: HitTestBehavior.translucent,
                  cursor: isForbidden
                      ? SystemMouseCursors.forbidden
                      : MouseCursor.defer,
                );
              },
            ),
          ),
        ),
      );
      overlayState.insert(_cursorOverlayEntry!);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      rehitTest();
    });
  }

  final Drag inner;
  final ValueNotifier<({Object owner, DesktopDropDecision decision})?>?
  hoverFeedback;
  OverlayEntry? _cursorOverlayEntry;
  Offset? _lastGlobalPosition;
  bool _finished = false;
  bool _cleanedUp = false;

  KeyEventResult _onEarlyKeyEvent(KeyEvent event) {
    if (_finished) return KeyEventResult.ignored;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _triggerCancel();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onGlobalPointerEvent(PointerEvent event) {
    if (_finished) return;
    if ((event is PointerDownEvent || event is PointerMoveEvent) &&
        (event.buttons & kSecondaryMouseButton) != 0) {
      if (event is PointerDownEvent) {
        DesktopDragCancelGuard.suppressPointer(event.pointer);
      }
      _triggerCancel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_finished) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _triggerCancel();
    }
  }

  void cancelFromOutside() => _triggerCancel();

  void rehitTest() {
    if (_finished) return;
    final pos = _lastGlobalPosition;
    if (pos == null) return;
    inner.update(DragUpdateDetails(delta: Offset.zero, globalPosition: pos));
  }

  void _triggerCancel() {
    if (_finished) return;
    _finished = true;
    try {
      inner.cancel();
    } finally {
      _cleanup();
    }
  }

  void _cleanup() {
    if (_cleanedUp) return;
    _cleanedUp = true;
    FocusManager.instance.removeEarlyKeyEventHandler(_onEarlyKeyEvent);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(
      _onGlobalPointerEvent,
    );
    WidgetsBinding.instance.removeObserver(this);
    final entry = _cursorOverlayEntry;
    _cursorOverlayEntry = null;
    if (entry != null) {
      if (entry.mounted) {
        entry.remove();
      }
      entry.dispose();
    }
    hoverFeedback?.value = null;
    DesktopDragSession._end(this);
  }

  @override
  void update(DragUpdateDetails details) {
    if (_finished) return;
    _lastGlobalPosition = details.globalPosition;
    DesktopDragSession._updatePosition(this, details.globalPosition);
    inner.update(details);
  }

  @override
  void end(DragEndDetails details) {
    if (_finished) return;
    _finished = true;
    try {
      inner.end(details);
    } finally {
      _cleanup();
    }
  }

  @override
  void cancel() {
    if (_finished) return;
    _finished = true;
    try {
      inner.cancel();
    } finally {
      _cleanup();
    }
  }
}

class _DesktopAdaptiveMultiDragRecognizer extends MultiDragGestureRecognizer {
  _DesktopAdaptiveMultiDragRecognizer()
    : super(
        debugOwner: null,
        allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
      );

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.touch) {
      return _TouchDelayedDragPointerState(
        event.position,
        kLongPressTimeout,
        event.kind,
        gestureSettings,
      );
    }
    return _MouseSlopDragPointerState(
      event.position,
      event.kind,
      gestureSettings,
    );
  }

  @override
  String get debugDescription => 'desktop adaptive multidrag';
}

class _MouseSlopDragPointerState extends MultiDragPointerState {
  _MouseSlopDragPointerState(
    super.initialPosition,
    super.kind,
    super.gestureSettings,
  );

  static const double _mouseDragSlop = 6.0;

  @override
  void checkForResolutionAfterMove() {
    final delta = pendingDelta;
    if (delta != null && delta.distance > _mouseDragSlop) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    starter(initialPosition);
  }
}

class _TouchDelayedDragPointerState extends MultiDragPointerState {
  _TouchDelayedDragPointerState(
    super.initialPosition,
    Duration delay,
    super.kind,
    super.gestureSettings,
  ) {
    _timer = Timer(delay, _delayPassed);
  }

  Timer? _timer;
  GestureMultiDragStartCallback? _starter;

  void _delayPassed() {
    _timer = null;
    if (_starter != null) {
      _starter!(initialPosition);
      _starter = null;
    } else {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    if (_timer == null) {
      starter(initialPosition);
    } else {
      _starter = starter;
    }
  }

  @override
  void checkForResolutionAfterMove() {
    if (_timer == null) return;
    final delta = pendingDelta;
    if (delta != null &&
        delta.distance > computeHitSlop(kind, gestureSettings)) {
      resolve(GestureDisposition.rejected);
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}

/// Wraps a Desktop breadcrumb chip in a [DragTarget<DesktopDragPayload>] so
/// users can drag files directly onto any ancestor folder or root chip.
///
/// Lazily watches `.autoDispose` `pathPermissionsProvider` for local ancestors
/// while a drag is active so read-only ancestor breadcrumbs (e.g. `/` on Unix)
/// accurately show forbidden feedback instead of inheriting child permissions.
class DesktopBreadcrumbDropTarget extends ConsumerStatefulWidget {
  /// Creates a drop-target breadcrumb wrapper.
  const DesktopBreadcrumbDropTarget({
    required this.dstServerId,
    required this.targetPath,
    required this.evaluateDrop,
    required this.onAcceptDrop,
    required this.child,
    super.key,
  });

  /// Owning pane's destination server ID.
  final String dstServerId;

  /// Target directory path represented by this crumb.
  final String targetPath;

  /// Evaluates whether [payload] can be dropped into [targetPath].
  final DesktopDropDecision Function(
    DesktopDragPayload payload,
    String targetPath,
  )
  evaluateDrop;

  /// Executes the accepted drop transfer.
  final void Function(
    DesktopDragPayload payload,
    String targetPath,
    bool isMove,
  )
  onAcceptDrop;

  /// Inner breadcrumb chip widget.
  final Widget child;

  @override
  ConsumerState<DesktopBreadcrumbDropTarget> createState() =>
      _DesktopBreadcrumbDropTargetState();
}

class _DesktopBreadcrumbDropTargetState
    extends ConsumerState<DesktopBreadcrumbDropTarget> {
  bool _hovering = false;
  bool _hoverMove = true;
  bool _hoverRejected = false;
  DesktopDragPayload? _trackedPayload;

  @override
  void initState() {
    super.initState();
    DesktopDragSession.isActive.addListener(_onDragSessionChanged);
  }

  @override
  void dispose() {
    DesktopDragSession.isActive.removeListener(_onDragSessionChanged);
    _stopTracking();
    super.dispose();
  }

  void _onDragSessionChanged() {
    if (!mounted) return;
    if (!DesktopDragSession.isActive.value &&
        (_hovering || _hoverRejected || _trackedPayload != null)) {
      _stopTracking();
      setState(() {
        _hovering = false;
        _hoverRejected = false;
      });
    } else if (widget.dstServerId == kLocalServerId) {
      setState(() {});
    }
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
    _applyDecision(payload, widget.evaluateDrop(payload, widget.targetPath));
    return false;
  }

  void _applyDecision(
    DesktopDragPayload payload,
    DesktopDropDecision decision,
  ) {
    payload.reportHover(this, decision);
    final nextRejected =
        !decision.accepted && isHardDropRejection(decision.reason);
    if (mounted &&
        (_hovering != decision.accepted ||
            _hoverMove != decision.isMove ||
            _hoverRejected != nextRejected)) {
      setState(() {
        _hovering = decision.accepted;
        _hoverMove = decision.isMove;
        _hoverRejected = nextRejected;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dragActive =
        DesktopDragSession.isActive.value || _trackedPayload != null;
    if (dragActive &&
        widget.dstServerId == kLocalServerId &&
        !isWindowsVirtualLocalRoot(
          serverId: widget.dstServerId,
          path: widget.targetPath,
        )) {
      final key = (serverId: kLocalServerId, path: widget.targetPath);
      ref.watch(pathPermissionsProvider(key));
      ref.listen<AsyncValue<AccountPermissions>>(pathPermissionsProvider(key), (
        _,
        next,
      ) {
        final payload = _trackedPayload;
        if (payload != null && mounted && next.hasValue) {
          _applyDecision(
            payload,
            widget.evaluateDrop(payload, widget.targetPath),
          );
        }
      });
    }
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = widget.evaluateDrop(details.data, widget.targetPath);
        final track =
            decision.accepted ||
            decision.canAcceptWithCopyModifier ||
            isHardDropRejection(decision.reason);
        if (track) {
          _startTracking(details.data);
          _applyDecision(details.data, decision);
        }
        return track;
      },
      onMove: (details) {
        if (_trackedPayload == null) return;
        _applyDecision(
          details.data,
          widget.evaluateDrop(details.data, widget.targetPath),
        );
      },
      onLeave: (_) {
        _stopTracking();
        if ((_hovering || _hoverRejected) && mounted) {
          setState(() {
            _hovering = false;
            _hoverRejected = false;
          });
        }
      },
      onAcceptWithDetails: (details) {
        _stopTracking();
        if ((_hovering || _hoverRejected) && mounted) {
          setState(() {
            _hovering = false;
            _hoverRejected = false;
          });
        }
        final decision = widget.evaluateDrop(details.data, widget.targetPath);
        if (!decision.accepted) return;
        widget.onAcceptDrop(details.data, widget.targetPath, decision.isMove);
      },
      builder: (context, _, _) {
        if (!_hovering && !_hoverRejected) return widget.child;
        final accent = _hoverRejected
            ? scheme.error
            : (_hoverMove ? scheme.primary : scheme.secondary);
        return AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: _hoverRejected ? 0.12 : 0.18),
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            border: Border.all(
              color: _hoverRejected ? accent.withValues(alpha: 0.78) : accent,
              width: 1.5,
            ),
          ),
          child: widget.child,
        );
      },
    );
  }
}

/// Unified [DragTarget<DesktopDragPayload>] wrapper for Desktop sidebar rows
/// (Cloud Sites, Local Drives, and Quick Access pinned folders):
/// - Lazily watches `.autoDispose` `pathPermissionsProvider` for local roots
///   only while a drag is active or hovering (preventing stale `null` read-only
///   false positives without leaking idle subscriptions).
/// - Hard-forbids Windows virtual root `'/'` under local storage.
/// - Checks [localOpenListProvider] for [kLocalOpenListServerId] and returns
///   `reason: 'offline'` when the local engine is stopped.
/// - Dynamically tracks mid-drag `Ctrl`/`Option` toggles and hard rejection UI.
class DesktopSidebarDropTarget extends ConsumerStatefulWidget {
  /// Creates a sidebar drop target wrapper.
  const DesktopSidebarDropTarget({
    required this.dstServerId,
    required this.targetPath,
    required this.onAcceptDrop,
    required this.child,
    this.borderRadius = const BorderRadius.all(
      Radius.circular(AppTheme.radiusMd),
    ),
    this.isWindowsOverride,
    super.key,
  });

  /// Destination site ID (`kLocalServerId` or configured remote site ID).
  final String dstServerId;

  /// Destination directory path (e.g. `'/'`, local root path, or pinned path).
  final String targetPath;

  /// Executes an accepted drop onto `(dstServerId, targetPath)`.
  final void Function(
    DesktopDragPayload payload,
    String dstServerId,
    String dstDir,
    bool isMove,
  )
  onAcceptDrop;

  /// Sidebar row child widget.
  final Widget child;

  /// Highlight border radius matching the wrapped row.
  final BorderRadius borderRadius;

  /// Optional test override simulating Windows virtual root `'/'` rejection.
  @visibleForTesting
  final bool? isWindowsOverride;

  @override
  ConsumerState<DesktopSidebarDropTarget> createState() =>
      _DesktopSidebarDropTargetState();
}

class _DesktopSidebarDropTargetState
    extends ConsumerState<DesktopSidebarDropTarget> {
  bool _hovering = false;
  bool _hoverMove = true;
  bool _hoverRejected = false;
  DesktopDragPayload? _trackedPayload;

  @override
  void initState() {
    super.initState();
    DesktopDragSession.isActive.addListener(_onDragSessionChanged);
  }

  @override
  void dispose() {
    DesktopDragSession.isActive.removeListener(_onDragSessionChanged);
    _stopTracking();
    super.dispose();
  }

  void _onDragSessionChanged() {
    if (!mounted) return;
    if (!DesktopDragSession.isActive.value &&
        (_hovering || _hoverRejected || _trackedPayload != null)) {
      _stopTracking();
      setState(() {
        _hovering = false;
        _hoverRejected = false;
      });
    } else {
      // Trigger lazy permission watch when a drag begins.
      setState(() {});
    }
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
    _applyDecision(payload, _evaluate(payload));
    return false;
  }

  DesktopDropDecision _evaluate(
    DesktopDragPayload payload, {
    AccountPermissions? localPermsOverride,
    AccountPermissions? remotePermsOverride,
    bool? localOpenListRunningOverride,
  }) {
    final dstSid = widget.dstServerId;
    if (dstSid == kLocalOpenListServerId) {
      final isRunning =
          localOpenListRunningOverride ??
          ref.read(localOpenListProvider).isRunning;
      if (!isRunning) {
        return const DesktopDropDecision(
          accepted: false,
          isMove: false,
          reason: 'offline',
        );
      }
    }
    if (isWindowsVirtualLocalRoot(
      serverId: dstSid,
      path: widget.targetPath,
      isWindowsOverride: widget.isWindowsOverride,
    )) {
      return const DesktopDropDecision(
        accepted: false,
        isMove: false,
        reason: 'readonly',
      );
    }
    final srcPerms = ref.read(
      paneDirectoryPermissionsProvider(payload.sourcePane),
    );
    final AccountPermissions dstPerms;
    if (dstSid == kLocalServerId) {
      dstPerms =
          localPermsOverride ??
          ref
              .read(
                pathPermissionsProvider((
                  serverId: kLocalServerId,
                  path: widget.targetPath,
                )),
              )
              .value ??
          loadingReadOnlyPermissions;
    } else {
      dstPerms =
          remotePermsOverride ??
          ref.read(serverPermissionsProvider(dstSid)).value ??
          loadingReadOnlyPermissions;
    }
    return evaluateDesktopDrop(
      payload: payload,
      dstServerId: dstSid,
      dstDir: widget.targetPath,
      srcPerms: srcPerms,
      dstPerms: dstPerms,
      localRoots: ref.read(localRootsProvider),
      isAndroid: ref.read(isAndroidHostProvider),
      copyModifierPressed: isDesktopCopyModifierPressed(
        platform: Theme.of(context).platform,
      ),
    );
  }

  void _applyDecision(
    DesktopDragPayload payload,
    DesktopDropDecision decision,
  ) {
    payload.reportHover(this, decision);
    final nextRejected =
        !decision.accepted && isHardDropRejection(decision.reason);
    if (mounted &&
        (_hovering != decision.accepted ||
            _hoverMove != decision.isMove ||
            _hoverRejected != nextRejected)) {
      setState(() {
        _hovering = decision.accepted;
        _hoverMove = decision.isMove;
        _hoverRejected = nextRejected;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dragActive =
        DesktopDragSession.isActive.value || _trackedPayload != null;
    AccountPermissions? watchedLocalPerms;
    AccountPermissions? watchedRemotePerms;
    bool? watchedSidecarRunning;

    if (dragActive) {
      if (widget.dstServerId == kLocalServerId &&
          !isWindowsVirtualLocalRoot(
            serverId: widget.dstServerId,
            path: widget.targetPath,
            isWindowsOverride: widget.isWindowsOverride,
          )) {
        final key = (serverId: kLocalServerId, path: widget.targetPath);
        watchedLocalPerms = ref.watch(pathPermissionsProvider(key)).value;
        ref.listen<AsyncValue<AccountPermissions>>(
          pathPermissionsProvider(key),
          (_, next) {
            final payload = _trackedPayload;
            if (payload != null && mounted && next.hasValue) {
              _applyDecision(
                payload,
                _evaluate(payload, localPermsOverride: next.value),
              );
            }
          },
        );
      } else if (widget.dstServerId != kLocalServerId) {
        watchedRemotePerms = ref
            .watch(serverPermissionsProvider(widget.dstServerId))
            .value;
        ref.listen<AsyncValue<AccountPermissions>>(
          serverPermissionsProvider(widget.dstServerId),
          (_, next) {
            final payload = _trackedPayload;
            if (payload != null && mounted && next.hasValue) {
              _applyDecision(
                payload,
                _evaluate(payload, remotePermsOverride: next.value),
              );
            }
          },
        );
        if (widget.dstServerId == kLocalOpenListServerId) {
          watchedSidecarRunning = ref.watch(
            localOpenListProvider.select((s) => s.isRunning),
          );
          ref.listen<bool>(localOpenListProvider.select((s) => s.isRunning), (
            _,
            running,
          ) {
            final payload = _trackedPayload;
            if (payload != null && mounted) {
              _applyDecision(
                payload,
                _evaluate(payload, localOpenListRunningOverride: running),
              );
            }
          });
        }
      }
    }

    final scheme = Theme.of(context).colorScheme;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = _evaluate(
          details.data,
          localPermsOverride: watchedLocalPerms,
          remotePermsOverride: watchedRemotePerms,
          localOpenListRunningOverride: watchedSidecarRunning,
        );
        final track =
            decision.accepted ||
            decision.canAcceptWithCopyModifier ||
            isHardDropRejection(decision.reason);
        if (track) {
          _startTracking(details.data);
          _applyDecision(details.data, decision);
        }
        return track;
      },
      onMove: (details) {
        if (_trackedPayload == null) return;
        _applyDecision(
          details.data,
          _evaluate(
            details.data,
            localPermsOverride: watchedLocalPerms,
            remotePermsOverride: watchedRemotePerms,
            localOpenListRunningOverride: watchedSidecarRunning,
          ),
        );
      },
      onLeave: (_) {
        _stopTracking();
        if ((_hovering || _hoverRejected) && mounted) {
          setState(() {
            _hovering = false;
            _hoverRejected = false;
          });
        }
      },
      onAcceptWithDetails: (details) {
        _stopTracking();
        if ((_hovering || _hoverRejected) && mounted) {
          setState(() {
            _hovering = false;
            _hoverRejected = false;
          });
        }
        final decision = _evaluate(
          details.data,
          localPermsOverride: watchedLocalPerms,
          remotePermsOverride: watchedRemotePerms,
          localOpenListRunningOverride: watchedSidecarRunning,
        );
        if (!decision.accepted) return;
        widget.onAcceptDrop(
          details.data,
          widget.dstServerId,
          widget.targetPath,
          decision.isMove,
        );
      },
      builder: (context, _, _) {
        if (!_hovering && !_hoverRejected) return widget.child;
        final accent = _hoverRejected
            ? scheme.error
            : (_hoverMove ? scheme.primary : scheme.secondary);
        return Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: accent.withValues(
                      alpha: _hoverRejected ? 0.10 : 0.14,
                    ),
                    borderRadius: widget.borderRadius,
                    border: Border.all(
                      color: _hoverRejected
                          ? accent.withValues(alpha: 0.78)
                          : accent,
                      width: 1.8,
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
