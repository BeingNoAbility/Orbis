import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// Immutable drag payload carried by in-app Desktop Explorer drag operations
/// (list rows & grid cards -> subfolders, breadcrumbs, or opposite Split Pane).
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
  /// semantics as well as mid-drag `Ctrl`/`Option` toggles.
  final ValueNotifier<({Object owner, DesktopDropDecision decision})?>?
  hoverFeedback;

  /// Reports [decision] from [owner] to the live floating pill.
  void reportHover(Object owner, DesktopDropDecision decision) {
    final notifier = hoverFeedback;
    if (notifier == null) return;
    if (decision.accepted) {
      final cur = notifier.value;
      if (cur == null ||
          !identical(cur.owner, owner) ||
          cur.decision.accepted != decision.accepted ||
          cur.decision.isMove != decision.isMove) {
        notifier.value = (owner: owner, decision: decision);
      }
    } else if (identical(notifier.value?.owner, owner)) {
      notifier.value = null;
    }
  }

  /// Clears live hover feedback when [owner] is no longer hovered.
  void clearHover(Object owner) {
    final notifier = hoverFeedback;
    if (notifier != null && identical(notifier.value?.owner, owner)) {
      notifier.value = null;
    }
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
  /// `readonly`, `noop`).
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = widget.payload.entries;
    final first = entries.first;
    final count = entries.length;
    final hoveredDecision = widget.payload.hoverFeedback?.value?.decision;
    final isCopyMode = hoveredDecision != null && hoveredDecision.accepted
        ? !hoveredDecision.isMove
        : (_copyModifier || !widget.srcCanMove);
    final badgeLabel = isCopyMode
        ? widget.strings.l10n.dragCopyLabel
        : widget.strings.l10n.dragMoveLabel;
    final isMac = Theme.of(context).platform == TargetPlatform.macOS;
    final modifierHint = !isCopyMode
        ? (isMac
              ? widget.strings.l10n.dragHoldOptionToCopy
              : widget.strings.l10n.dragHoldCtrlToCopy)
        : null;

    return IgnorePointer(
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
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
                        if (modifierHint != null)
                          Text(
                            modifierHint,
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
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: isCopyMode
                          ? scheme.secondaryContainer
                          : scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isCopyMode
                              ? Icons.copy_rounded
                              : Icons.drive_file_move_outlined,
                          size: 13,
                          color: isCopyMode
                              ? scheme.onSecondaryContainer
                              : scheme.onPrimaryContainer,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          count > 1 ? '$badgeLabel $count' : badgeLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: isCopyMode
                                ? scheme.onSecondaryContainer
                                : scheme.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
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

/// Adaptive desktop [Draggable] that:
/// - Starts immediately on mouse/trackpad/stylus drags once pointer travel
///   exceeds 6px (eliminating accidental drags during clicks/double-clicks).
/// - Requires a long press on touch pointers (and when [touchPrimary] is true)
///   so vertical finger scrolling inside `ListView`/`GridView` never collides
///   with drag-and-drop.
class DesktopAdaptiveDraggable<T extends Object> extends Draggable<T> {
  /// Creates an adaptive desktop draggable.
  const DesktopAdaptiveDraggable({
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.feedbackOffset,
    super.dragAnchorStrategy,
    super.maxSimultaneousDrags,
    super.onDragStarted,
    super.onDragEnd,
    super.onDraggableCanceled,
    super.onDragCompleted,
    this.touchPrimary = false,
    super.key,
  });

  /// When true (e.g. Android/iOS wide tablet), always requires long-press.
  final bool touchPrimary;

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) {
    if (touchPrimary) {
      return DelayedMultiDragGestureRecognizer(
          delay: kLongPressTimeout,
          allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
        )
        ..onStart = (position) {
          final drag = onStart(position);
          if (drag != null) {
            HapticFeedback.selectionClick();
          }
          return drag;
        };
    }
    return _DesktopAdaptiveMultiDragRecognizer()..onStart = onStart;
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
class DesktopBreadcrumbDropTarget extends StatefulWidget {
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
  State<DesktopBreadcrumbDropTarget> createState() =>
      _DesktopBreadcrumbDropTargetState();
}

class _DesktopBreadcrumbDropTargetState
    extends State<DesktopBreadcrumbDropTarget> {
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
    _applyDecision(payload, widget.evaluateDrop(payload, widget.targetPath));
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = widget.evaluateDrop(details.data, widget.targetPath);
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
          widget.evaluateDrop(details.data, widget.targetPath),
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
        final decision = widget.evaluateDrop(details.data, widget.targetPath);
        if (!decision.accepted) return;
        widget.onAcceptDrop(details.data, widget.targetPath, decision.isMove);
      },
      builder: (context, _, _) {
        if (!_hovering) return widget.child;
        final accent = _hoverMove ? scheme.primary : scheme.secondary;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            border: Border.all(color: accent, width: 1.5),
          ),
          child: widget.child,
        );
      },
    );
  }
}
