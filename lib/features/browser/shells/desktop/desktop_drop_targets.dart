import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_session.dart';
import 'package:orbis/src/rust/models.dart';

/// Wraps a Desktop breadcrumb chip in a [DragTarget<DesktopDragPayload>] so
/// users can drag files directly onto any ancestor folder or root chip.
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
/// (Cloud Sites, Local Drives, and Quick Access pinned folders).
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

  ({
    AccountPermissions? localPerms,
    AccountPermissions? remotePerms,
    bool? sidecarRunning,
  })
  _watchActiveDragPermissions() {
    AccountPermissions? watchedLocalPerms;
    AccountPermissions? watchedRemotePerms;
    bool? watchedSidecarRunning;

    if (widget.dstServerId == kLocalServerId &&
        !isWindowsVirtualLocalRoot(
          serverId: widget.dstServerId,
          path: widget.targetPath,
          isWindowsOverride: widget.isWindowsOverride,
        )) {
      final key = (serverId: kLocalServerId, path: widget.targetPath);
      watchedLocalPerms = ref.watch(pathPermissionsProvider(key)).value;
      ref.listen<AsyncValue<AccountPermissions>>(pathPermissionsProvider(key), (
        _,
        next,
      ) {
        final payload = _trackedPayload;
        if (payload != null && mounted && next.hasValue) {
          _applyDecision(
            payload,
            _evaluate(payload, localPermsOverride: next.value),
          );
        }
      });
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
    return (
      localPerms: watchedLocalPerms,
      remotePerms: watchedRemotePerms,
      sidecarRunning: watchedSidecarRunning,
    );
  }

  @override
  Widget build(BuildContext context) {
    final dragActive =
        DesktopDragSession.isActive.value || _trackedPayload != null;
    final watched = dragActive
        ? _watchActiveDragPermissions()
        : (localPerms: null, remotePerms: null, sidecarRunning: null);
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<DesktopDragPayload>(
      onWillAcceptWithDetails: (details) {
        final decision = _evaluate(
          details.data,
          localPermsOverride: watched.localPerms,
          remotePermsOverride: watched.remotePerms,
          localOpenListRunningOverride: watched.sidecarRunning,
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
            localPermsOverride: watched.localPerms,
            remotePermsOverride: watched.remotePerms,
            localOpenListRunningOverride: watched.sidecarRunning,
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
          localPermsOverride: watched.localPerms,
          remotePermsOverride: watched.remotePerms,
          localOpenListRunningOverride: watched.sidecarRunning,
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
