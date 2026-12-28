import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/l10n/app_localizations.dart';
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

/// Internal contract implemented by an active drag controller registered with
/// [DesktopDragSession].
abstract interface class DesktopDragHandle {
  /// Re-runs hit-testing at the latest global pointer coordinate.
  void rehitTest();

  /// Cancels the active drag programmatically.
  void cancelFromOutside();
}

/// Pointer-ID-scoped guard preventing a right-click `PointerDownEvent` that
/// cancelled an active drag from ALSO opening a context menu, without arming
/// any time-based cooldown that could swallow the user's next normal right-click.
abstract final class DesktopDragCancelGuard {
  static final Set<int> _suppressedPointers = <int>{};
  static bool _routeAttached = false;

  /// Marks [pointerId] as suppressed until its matching pointer up/cancel.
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

  static DesktopDragHandle? _activeDrag;
  static Object? _hoverOwner;

  /// Re-runs Flutter `_DragAvatar` hit-testing at the latest global pointer
  /// coordinate (called after edge auto-scroll frames).
  static void requestRehitTest() {
    _activeDrag?.rehitTest();
  }

  /// Programmatically cancels any active drag (e.g. tab/section change).
  static void cancelActiveDrag() {
    _activeDrag?.cancelFromOutside();
  }

  /// Registers [drag] as the active session starting at [initialPosition].
  static void beginDrag(DesktopDragHandle drag, Offset initialPosition) {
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

  /// Updates the active drag's global pointer position.
  static void updateDragPosition(DesktopDragHandle drag, Offset pos) {
    if (!identical(_activeDrag, drag)) return;
    if (globalPosition.value != pos) {
      globalPosition.value = pos;
    }
  }

  /// Reports [decision] from [owner] to the cursor overlay.
  static void reportHoverDecision(Object owner, DesktopDropDecision decision) {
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

  /// Clears hover feedback if [owner] currently owns it.
  static void clearHoverDecision(Object owner) {
    if (identical(_hoverOwner, owner)) {
      _hoverOwner = null;
      activeHoverDecision.value = null;
    }
  }

  /// Ends [drag] if it is still the active drag session.
  static void endDrag(DesktopDragHandle drag) {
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

/// Immutable drag payload carried by in-app Desktop Explorer drag operations.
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

  /// Optional live hover decision reported by the currently hovered drop target.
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
      DesktopDragSession.reportHoverDecision(owner, decision);
    } else {
      if (notifier != null && identical(notifier.value?.owner, owner)) {
        notifier.value = null;
      }
      DesktopDragSession.clearHoverDecision(owner);
    }
  }

  /// Clears live hover feedback when [owner] is no longer hovered.
  void clearHover(Object owner) {
    final notifier = hoverFeedback;
    if (notifier != null && identical(notifier.value?.owner, owner)) {
      notifier.value = null;
    }
    DesktopDragSession.clearHoverDecision(owner);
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

/// Resolves a logical volume/root identity so cross-drive Windows drags,
/// cross-UNC share drags, and cross-volume Android drags default to Copy,
/// while same-volume drags default to Move.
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
  final AppLocalizations strings;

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
    final l10n = widget.strings;
    return switch (reason) {
      'readonly' => l10n.readOnly,
      'self' || 'descendant' => l10n.dragRejectedSelfOrDescendant,
      'offline' => l10n.dragRejectedLocalEngineOffline,
      _ => l10n.dragCannotDropHere,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = widget.strings;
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
        : (isCopyMode ? l10n.copy : l10n.dragMoveLabel);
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
                  FileTypeBadge(
                    fileType: first.fileType,
                    fileName: first.name,
                    size: 28,
                  ),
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
