import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_session.dart';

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
///   focus loss cancel immediately with guaranteed cleanup, drives
///   [DesktopDragSession] global coordinates for cross-pane edge auto-scroll,
///   and mounts a translucent topmost cursor overlay for forbidden drops.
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
            unawaited(HapticFeedback.selectionClick());
          }
          return drag;
        });
    }
    return _DesktopAdaptiveMultiDragRecognizer()..onStart = _wrapStart(onStart);
  }
}

class _CancellableDrag
    with WidgetsBindingObserver
    implements Drag, DesktopDragHandle {
  _CancellableDrag({
    required this.inner,
    required Offset initialPosition,
    required OverlayState? overlayState,
    required this.hoverFeedback,
  }) : _lastGlobalPosition = initialPosition {
    DesktopDragSession.beginDrag(this, initialPosition);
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

  @override
  void cancelFromOutside() => _triggerCancel();

  @override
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
    DesktopDragSession.endDrag(this);
  }

  @override
  void update(DragUpdateDetails details) {
    if (_finished) return;
    _lastGlobalPosition = details.globalPosition;
    DesktopDragSession.updateDragPosition(this, details.globalPosition);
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
