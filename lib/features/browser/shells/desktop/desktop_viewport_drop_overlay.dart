import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Full-surface [DragTarget<DesktopDragPayload>] wrapping a Desktop file
/// viewport so files dragged from another pane or folder highlight the target
/// surface with Move/Copy/Forbidden feedback.
class DesktopViewportSurfaceDropTarget extends StatefulWidget {
  /// Creates a viewport surface drop target.
  const DesktopViewportSurfaceDropTarget({
    required this.targetPath,
    required this.strings,
    required this.evaluateDrop,
    required this.onAcceptDrop,
    required this.child,
    super.key,
  });

  /// Current directory path of the viewport.
  final String targetPath;

  /// Localized strings.
  final AppLocalizations strings;

  /// Evaluates whether [payload] can be dropped into [targetPath].
  final DesktopDropDecision Function(DesktopDragPayload payload) evaluateDrop;

  /// Executes an accepted drop onto [targetPath].
  final Future<void> Function(
    DesktopDragPayload payload,
    String dstDir,
    bool isMove,
  )
  onAcceptDrop;

  /// Wrapped viewport surface widget.
  final Widget child;

  @override
  State<DesktopViewportSurfaceDropTarget> createState() =>
      _DesktopViewportSurfaceDropTargetState();
}

class _DesktopViewportSurfaceDropTargetState
    extends State<DesktopViewportSurfaceDropTarget> {
  bool _hovering = false;
  bool _isMove = false;
  bool _rejected = false;
  int _dropCount = 0;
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
    _applyDecision(payload, widget.evaluateDrop(payload));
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
            _isMove != decision.isMove ||
            _rejected != nextRejected ||
            _dropCount != payload.entries.length)) {
      setState(() {
        _hovering = decision.accepted;
        _isMove = decision.isMove;
        _rejected = nextRejected;
        _dropCount = payload.entries.length;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dstLabel = widget.targetPath == '/'
        ? widget.strings.home
        : widget.targetPath.split('/').where((s) => s.isNotEmpty).lastOrNull ??
              widget.targetPath;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = widget.evaluateDrop(details.data);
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
        _applyDecision(details.data, widget.evaluateDrop(details.data));
      },
      onLeave: (_) {
        _stopTracking();
        if ((_hovering || _rejected) && mounted) {
          setState(() {
            _hovering = false;
            _rejected = false;
          });
        }
      },
      onAcceptWithDetails: (details) {
        _stopTracking();
        if ((_hovering || _rejected) && mounted) {
          setState(() {
            _hovering = false;
            _rejected = false;
          });
        }
        final decision = widget.evaluateDrop(details.data);
        if (!decision.accepted) return;
        unawaited(
          widget.onAcceptDrop(details.data, widget.targetPath, decision.isMove),
        );
      },
      builder: (context, _, _) => _buildOverlay(context, scheme, dstLabel),
    );
  }

  Widget _buildOverlay(
    BuildContext context,
    ColorScheme scheme,
    String dstLabel,
  ) {
    if (!_hovering && !_rejected) return widget.child;
    if (_rejected) {
      return Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.error.withValues(alpha: 0.05),
                  border: Border.all(
                    color: scheme.error.withValues(alpha: 0.65),
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                ),
              ),
            ),
          ),
        ],
      );
    }
    final accent = _isMove ? scheme.primary : scheme.secondary;
    final onAccent = _isMove ? scheme.onPrimary : scheme.onSecondary;
    final bannerText = _isMove
        ? widget.strings.dragMoveItemsTo(_dropCount, dstLabel)
        : widget.strings.dragCopyItemsTo(_dropCount, dstLabel);
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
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
                      _isMove
                          ? Icons.drive_file_move_outlined
                          : Icons.copy_rounded,
                      size: 15,
                      color: onAccent,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      bannerText,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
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
  }
}

/// Registers an item's live [BuildContext] into [registry] for exact keyboard
/// context-menu anchoring and scroll-into-view lookup.
class TrackedViewportItem extends StatefulWidget {
  /// Creates a tracked viewport item wrapper.
  const TrackedViewportItem({
    required this.entryPath,
    required this.registry,
    required this.child,
    super.key,
  });

  /// Entry path key.
  final String entryPath;

  /// Shared mounted-context map owned by `DesktopFileViewportState`.
  final Map<String, BuildContext> registry;

  /// Wrapped row or card.
  final Widget child;

  @override
  State<TrackedViewportItem> createState() => _TrackedViewportItemState();
}

class _TrackedViewportItemState extends State<TrackedViewportItem> {
  @override
  void initState() {
    super.initState();
    widget.registry[widget.entryPath] = context;
  }

  @override
  void didUpdateWidget(covariant TrackedViewportItem oldWidget) {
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
