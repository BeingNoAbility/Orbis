import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Subfolder [DragTarget<DesktopDragPayload>] wrapping directory rows and grid
/// cards inside [DesktopFileViewport].
class DesktopFolderDropTarget extends ConsumerStatefulWidget {
  /// Creates a folder drop target wrapper.
  const DesktopFolderDropTarget({
    required this.folderEntry,
    required this.serverId,
    required this.strings,
    required this.compactCard,
    required this.evaluateDrop,
    required this.onAcceptDrop,
    required this.child,
    super.key,
  });

  /// Target subfolder entry.
  final FileEntry folderEntry;

  /// Owning server ID.
  final String serverId;

  /// Localized strings.
  final AppLocalizations strings;

  /// True for Grid cards, false for Details rows.
  final bool compactCard;

  /// Evaluates whether [payload] can be dropped into [folderEntry].
  final DesktopDropDecision Function(
    DesktopDragPayload payload,
    AccountPermissions? dstPerms, {
    bool? copyModifierPressed,
  })
  evaluateDrop;

  /// Executes the accepted drop onto [folderEntry].
  final void Function(DesktopDragPayload payload, bool isMove) onAcceptDrop;

  /// Wrapped folder row or card.
  final Widget child;

  @override
  ConsumerState<DesktopFolderDropTarget> createState() =>
      _DesktopFolderDropTargetState();
}

class _DesktopFolderDropTargetState
    extends ConsumerState<DesktopFolderDropTarget> {
  bool _hovering = false;
  bool _hoverMove = true;
  bool _hoverRejected = false;
  bool _watchLocalPermsDuringDrag = false;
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
        (_watchLocalPermsDuringDrag ||
            _hovering ||
            _hoverRejected ||
            _trackedPayload != null)) {
      _stopTracking();
      setState(() {
        _watchLocalPermsDuringDrag = false;
        _hovering = false;
        _hoverRejected = false;
      });
    }
  }

  void _startTracking(DesktopDragPayload payload) {
    final wasNull = _trackedPayload == null;
    if (wasNull) {
      HardwareKeyboard.instance.addHandler(_onHardwareKey);
    }
    _trackedPayload = payload;
    if (widget.serverId == kLocalServerId &&
        !_watchLocalPermsDuringDrag &&
        mounted) {
      setState(() => _watchLocalPermsDuringDrag = true);
    }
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

  Future<void> _acceptAfterResolvingLocalPerms(
    DesktopDragPayload payload, {
    required bool copyModifierPressed,
  }) async {
    final key = (serverId: kLocalServerId, path: widget.folderEntry.path);
    AccountPermissions resolved;
    try {
      resolved = await ref.read(pathPermissionsProvider(key).future);
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
          'DesktopFolderDropTarget: local permissions lookup failed: $error',
        );
      }
      resolved = loadingReadOnlyPermissions;
    }
    if (!mounted) return;
    final decision = widget.evaluateDrop(
      payload,
      resolved,
      copyModifierPressed: copyModifierPressed,
    );
    if (!decision.accepted) return;
    widget.onAcceptDrop(payload, decision.isMove);
  }

  @override
  Widget build(BuildContext context) {
    if ((_trackedPayload != null || _watchLocalPermsDuringDrag) &&
        widget.serverId == kLocalServerId) {
      final key = (serverId: kLocalServerId, path: widget.folderEntry.path);
      ref.watch(pathPermissionsProvider(key));
      ref.listen<AsyncValue<AccountPermissions>>(pathPermissionsProvider(key), (
        _,
        next,
      ) {
        final payload = _trackedPayload;
        if (payload != null && mounted && next.hasValue) {
          _applyDecision(payload, widget.evaluateDrop(payload, next.value));
        }
      });
    }
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = widget.evaluateDrop(
          details.data,
          _resolveFolderPerms(),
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
          widget.evaluateDrop(details.data, _resolveFolderPerms()),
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
        final cachedPerms = _resolveFolderPerms();
        if (widget.serverId == kLocalServerId && cachedPerms == null) {
          final copyPressed = isDesktopCopyModifierPressed(
            platform: Theme.of(context).platform,
          );
          unawaited(
            _acceptAfterResolvingLocalPerms(
              details.data,
              copyModifierPressed: copyPressed,
            ),
          );
          return;
        }
        final decision = widget.evaluateDrop(details.data, cachedPerms);
        if (!decision.accepted) return;
        widget.onAcceptDrop(details.data, decision.isMove);
      },
      builder: (context, _, _) => _buildOverlay(context, scheme),
    );
  }

  Widget _buildOverlay(BuildContext context, ColorScheme scheme) {
    if (!_hovering && !_hoverRejected) return widget.child;
    if (_hoverRejected) {
      return Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.error.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  border: Border.all(
                    color: scheme.error.withValues(alpha: 0.78),
                    width: 1.8,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    final accent = _hoverMove ? scheme.primary : scheme.secondary;
    final onAccent = _hoverMove ? scheme.onPrimary : scheme.onSecondary;
    final hint = _hoverMove
        ? widget.strings.dragMoveSingleTo(widget.folderEntry.name)
        : widget.strings.dragCopySingleTo(widget.folderEntry.name);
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
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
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
  }
}
