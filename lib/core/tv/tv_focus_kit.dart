import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Returns `true` when [key] is a TV remote OK / Select / Confirm key.
bool isTvSelectKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.select ||
    key == LogicalKeyboardKey.enter ||
    key == LogicalKeyboardKey.numpadEnter ||
    key == LogicalKeyboardKey.gameButtonA;

/// Deterministic 1-D D-pad focus helpers replacing Flutter's heuristic spatial
/// traversal on Android TV rows and rails so focus never escapes into empty
/// gaps (`Spacer`, nested `SingleChildScrollView`, or root `Focus` wrappers).
abstract final class TvLinearFocusHelper {
  /// Ensures [node] becomes visible inside any enclosing `Scrollable` without
  /// jerking unrelated viewports.
  static void focusAndReveal(FocusNode node) {
    node.requestFocus();
    final ctx = node.context;
    if (ctx != null && Scrollable.maybeOf(ctx) != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
        alignment: 0.5,
      );
    }
  }

  /// Handles Left/Right/Up/Down on a horizontal row of [nodes].
  static KeyEventResult handleRowKey(
    KeyEvent event, {
    required FocusNode current,
    required List<FocusNode> nodes,
    VoidCallback? onMoveUp,
    VoidCallback? onMoveDown,
    bool clampHorizontal = true,
    bool clampUp = true,
    bool clampDown = true,
  }) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final idx = nodes.indexOf(current);
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (idx > 0) {
        for (var i = idx - 1; i >= 0; i--) {
          if (nodes[i].canRequestFocus && nodes[i].context != null) {
            focusAndReveal(nodes[i]);
            return KeyEventResult.handled;
          }
        }
      }
      return clampHorizontal ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (idx >= 0 && idx + 1 < nodes.length) {
        for (var i = idx + 1; i < nodes.length; i++) {
          if (nodes[i].canRequestFocus && nodes[i].context != null) {
            focusAndReveal(nodes[i]);
            return KeyEventResult.handled;
          }
        }
      }
      return clampHorizontal ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (onMoveUp != null) {
        onMoveUp();
        return KeyEventResult.handled;
      }
      return clampUp ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (onMoveDown != null) {
        onMoveDown();
        return KeyEventResult.handled;
      }
      return clampDown ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  /// Handles Up/Down/Left/Right on a vertical rail/column of [nodes].
  static KeyEventResult handleRailKey(
    KeyEvent event, {
    required FocusNode current,
    required List<FocusNode> nodes,
    VoidCallback? onMoveLeft,
    VoidCallback? onMoveRight,
    bool clampVertical = true,
    bool clampLeft = true,
    bool clampRight = true,
  }) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final idx = nodes.indexOf(current);
    if (key == LogicalKeyboardKey.arrowUp) {
      if (idx > 0) {
        for (var i = idx - 1; i >= 0; i--) {
          if (nodes[i].canRequestFocus && nodes[i].context != null) {
            focusAndReveal(nodes[i]);
            return KeyEventResult.handled;
          }
        }
      }
      return clampVertical ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (idx >= 0 && idx + 1 < nodes.length) {
        for (var i = idx + 1; i < nodes.length; i++) {
          if (nodes[i].canRequestFocus && nodes[i].context != null) {
            focusAndReveal(nodes[i]);
            return KeyEventResult.handled;
          }
        }
      }
      return clampVertical ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (onMoveLeft != null) {
        onMoveLeft();
        return KeyEventResult.handled;
      }
      return clampLeft ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (onMoveRight != null) {
        onMoveRight();
        return KeyEventResult.handled;
      }
      return clampRight ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }
}

/// Zero-jitter TV focusable surface with **constant border width** and
/// deterministic D-pad directional hooks.
///
/// Layout invariants guaranteed by this widget:
/// - `borderWidth` never changes between unfocused and focused states (0.0px
///   horizontal and vertical reflow).
/// - `InkWell(canRequestFocus: false)` prevents Material double-focus traps.
/// - Optional `onMoveUp/Down/Left/Right` and boundary clamp flags prevent focus
///   from escaping into invisible root nodes or off-screen regions.
class TvFocusableSurface extends StatefulWidget {
  /// Creates a zero-jitter TV focusable surface.
  const TvFocusableSurface({
    required this.builder,
    required this.onPressed,
    this.onLongPress,
    this.focusNode,
    this.autofocus = false,
    this.enabled = true,
    this.borderRadius = 14,
    this.borderWidth = 2.0,
    this.padding = EdgeInsets.zero,
    this.width,
    this.height,
    this.backgroundColor,
    this.focusedBackgroundColor,
    this.borderColor,
    this.focusedBorderColor,
    this.focusedGlow = false,
    this.onFocusChange,
    this.onDirectionalKey,
    this.onMoveUp,
    this.onMoveDown,
    this.onMoveLeft,
    this.onMoveRight,
    this.clampUp = false,
    this.clampDown = false,
    this.clampLeft = false,
    this.clampRight = false,
    this.tooltip,
    this.selected,
    super.key,
  });

  /// Builds inner content given the current `focused` state.
  final Widget Function(BuildContext context, bool focused) builder;

  /// Invoked on OK/Enter/Select or tap.
  final VoidCallback? onPressed;

  /// Optional callback invoked on long-press OK/Select (500ms), touch long-press,
  /// or TV remote Menu / Info key.
  final VoidCallback? onLongPress;

  /// Optional external [FocusNode] for deterministic focus graphs.
  final FocusNode? focusNode;

  /// Whether this control requests focus when first mounted.
  final bool autofocus;

  /// Whether this control can receive focus and activation.
  final bool enabled;

  /// Corner radius applied to both container and ink splash.
  final double borderRadius;

  /// Constant border thickness across all focus states (guarantees 0px jitter).
  final double borderWidth;

  /// Inner padding around [builder].
  final EdgeInsetsGeometry padding;

  /// Optional fixed width.
  final double? width;

  /// Optional fixed height.
  final double? height;

  /// Unfocused surface fill.
  final Color? backgroundColor;

  /// Focused surface fill.
  final Color? focusedBackgroundColor;

  /// Unfocused border stroke.
  final Color? borderColor;

  /// Focused border stroke.
  final Color? focusedBorderColor;

  /// Adds a non-layout-affecting outer glow shadow when focused.
  final bool focusedGlow;

  /// Notifies callers when focus enters or leaves.
  final ValueChanged<bool>? onFocusChange;

  /// Optional raw directional key interceptor.
  final KeyEventResult Function(KeyEvent event)? onDirectionalKey;

  /// Declarative directional move handlers.
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;

  /// Boundary clamp flags when the matching move callback is `null`.
  final bool clampUp;
  final bool clampDown;
  final bool clampLeft;
  final bool clampRight;

  /// Optional tooltip text.
  final String? tooltip;

  /// Optional semantic selected state exposed to screen readers.
  final bool? selected;

  @override
  State<TvFocusableSurface> createState() => _TvFocusableSurfaceState();
}

class _TvFocusableSurfaceState extends State<TvFocusableSurface> {
  bool _focused = false;
  Timer? _longPressTimer;
  bool _selectHeld = false;
  bool _longPressFired = false;

  @override
  void dispose() {
    _longPressTimer?.cancel();
    super.dispose();
  }

  void _cancelSelectHold() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _selectHeld = false;
    _longPressFired = false;
  }

  static bool _isTvMenuKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.contextMenu ||
      key == LogicalKeyboardKey.info ||
      key == LogicalKeyboardKey.gameButtonY;

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (widget.enabled &&
        widget.onLongPress != null &&
        event is KeyDownEvent &&
        _isTvMenuKey(event.logicalKey)) {
      widget.onLongPress!();
      return KeyEventResult.handled;
    }
    if (widget.enabled && isTvSelectKey(event.logicalKey)) {
      if (widget.onLongPress != null) {
        if (event is KeyDownEvent) {
          _cancelSelectHold();
          _selectHeld = true;
          _longPressTimer = Timer(const Duration(milliseconds: 500), () {
            if (!mounted || !_selectHeld || !widget.enabled) return;
            _longPressFired = true;
            widget.onLongPress?.call();
          });
          return KeyEventResult.handled;
        }
        if (event is KeyRepeatEvent) {
          return KeyEventResult.handled;
        }
        if (event is KeyUpEvent) {
          final shouldFirePress = _selectHeld && !_longPressFired;
          _cancelSelectHold();
          if (shouldFirePress) {
            widget.onPressed?.call();
          }
          return KeyEventResult.handled;
        }
      } else if (event is KeyDownEvent && widget.onPressed != null) {
        widget.onPressed!();
        return KeyEventResult.handled;
      }
    }
    final custom = widget.onDirectionalKey?.call(event);
    if (custom != null && custom != KeyEventResult.ignored) {
      return custom;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp) {
      if (widget.onMoveUp != null) {
        widget.onMoveUp!();
        return KeyEventResult.handled;
      }
      return widget.clampUp ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (widget.onMoveDown != null) {
        widget.onMoveDown!();
        return KeyEventResult.handled;
      }
      return widget.clampDown ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (widget.onMoveLeft != null) {
        widget.onMoveLeft!();
        return KeyEventResult.handled;
      }
      return widget.clampLeft ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (widget.onMoveRight != null) {
        widget.onMoveRight!();
        return KeyEventResult.handled;
      }
      return widget.clampRight
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final effectiveFocus = widget.enabled && _focused;
    final radius = BorderRadius.circular(widget.borderRadius);
    final bg = effectiveFocus
        ? (widget.focusedBackgroundColor ??
              AppTheme.focusRing.withValues(alpha: 0.24))
        : (widget.backgroundColor ?? Colors.white.withValues(alpha: 0.08));
    final border = effectiveFocus
        ? (widget.focusedBorderColor ?? AppTheme.focusRing)
        : (widget.borderColor ?? Colors.white.withValues(alpha: 0.14));

    final surface = Semantics(
      button: true,
      enabled: widget.enabled,
      selected: widget.selected,
      child: Focus(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus && widget.enabled,
        canRequestFocus: widget.enabled,
        skipTraversal: !widget.enabled,
        onFocusChange: (focused) {
          if (!focused) _cancelSelectHold();
          if (mounted) setState(() => _focused = focused);
          widget.onFocusChange?.call(focused);
        },
        onKeyEvent: _handleKey,
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            canRequestFocus: false,
            borderRadius: radius,
            onTap: widget.enabled ? widget.onPressed : null,
            onLongPress: widget.enabled ? widget.onLongPress : null,
            child: AnimatedContainer(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 110),
              width: widget.width,
              height: widget.height,
              padding: widget.padding,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: radius,
                // Constant border width across focused/unfocused prevents all jitter.
                border: Border.all(color: border, width: widget.borderWidth),
                boxShadow: effectiveFocus && widget.focusedGlow
                    ? <BoxShadow>[
                        BoxShadow(
                          color: AppTheme.focusRing.withValues(alpha: 0.34),
                          blurRadius: 12,
                        ),
                      ]
                    : null,
              ),
              child: widget.builder(context, effectiveFocus),
            ),
          ),
        ),
      ),
    );

    return widget.tooltip != null && widget.tooltip!.isNotEmpty
        ? Tooltip(message: widget.tooltip!, child: surface)
        : surface;
  }
}

/// TV-safe media seek bar:
/// - Touch & mouse dragging still use Flutter's native [Slider] (wrapped in
///   [ExcludeFocus] so Material's default `AdjustSliderIntent` never hijacks
///   `ArrowUp` / `ArrowDown`).
/// - D-pad `ArrowLeft` / `ArrowRight` seek backward/forward by [seekSeconds].
/// - D-pad `ArrowUp` / `ArrowDown` immediately transfer focus to the player
///   top bar or bottom dock (never trapping the user on the seek track).
/// - Constant 36dp outer container with constant 2px border guarantees 0px jitter.
class TvSeekBar extends StatefulWidget {
  /// Creates a TV-safe seek bar.
  const TvSeekBar({
    required this.value,
    required this.max,
    required this.onChanged,
    required this.seekSeconds,
    this.onStepSeek,
    this.onTogglePlayPause,
    this.focusNode,
    this.onMoveUp,
    this.onMoveDown,
    this.onFocusActivity,
    super.key,
  });

  /// Current playback position in milliseconds.
  final double value;

  /// Total duration in milliseconds (`>= 1`).
  final double max;

  /// Direct scrub callback from mouse/touch interaction.
  final ValueChanged<double> onChanged;

  /// D-pad horizontal seek step in seconds.
  final int seekSeconds;

  /// Optional relative seek callback (`-seekSeconds` / `+seekSeconds`) so TV
  /// horizontal seeking reuses the debounced seek preview overlay.
  final ValueChanged<int>? onStepSeek;

  /// Optional OK/Enter callback (typically toggles Play/Pause).
  final VoidCallback? onTogglePlayPause;

  /// External focus node owned by the player HUD focus graph.
  final FocusNode? focusNode;

  /// Invoked when pressing `ArrowUp` on the seek bar (e.g. jump to top bar).
  final VoidCallback? onMoveUp;

  /// Invoked when pressing `ArrowDown` on the seek bar (e.g. jump to dock).
  final VoidCallback? onMoveDown;

  /// Notifies the player HUD to reset the auto-hide timer on focus or activity.
  final VoidCallback? onFocusActivity;

  @override
  State<TvSeekBar> createState() => _TvSeekBarState();
}

class _TvSeekBarState extends State<TvSeekBar> {
  bool _focused = false;

  void _stepBy(int deltaSec) {
    widget.onFocusActivity?.call();
    if (widget.onStepSeek != null) {
      widget.onStepSeek!(deltaSec);
      return;
    }
    final next = (widget.value + deltaSec * 1000.0).clamp(0.0, widget.max);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final safeMax = widget.max <= 0 ? 1.0 : widget.max;
    final safeValue = widget.value.clamp(0.0, safeMax);

    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (focused) {
        if (mounted) setState(() => _focused = focused);
        if (focused) widget.onFocusActivity?.call();
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && isTvSelectKey(event.logicalKey)) {
          widget.onFocusActivity?.call();
          widget.onTogglePlayPause?.call();
          return KeyEventResult.handled;
        }
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowLeft) {
          _stepBy(-widget.seekSeconds);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowRight) {
          _stepBy(widget.seekSeconds);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowUp) {
          widget.onFocusActivity?.call();
          widget.onMoveUp?.call();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown) {
          widget.onFocusActivity?.call();
          widget.onMoveDown?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 110),
        alignment: Alignment.center,
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: _focused
              ? AppTheme.focusRing.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          // Constant 2px border guarantees zero vertical jump on focus.
          border: Border.all(
            color: _focused ? AppTheme.focusRing : Colors.transparent,
            width: 2.0,
          ),
        ),
        child: ExcludeFocus(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: _focused ? 4.5 : 3.5,
              activeTrackColor: AppTheme.focusRing,
              inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
              thumbColor: _focused ? AppTheme.focusRing : Colors.white,
              overlayColor: AppTheme.focusRing.withValues(alpha: 0.22),
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: _focused ? 7.5 : 6.0,
              ),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              value: safeValue,
              max: safeMax,
              semanticFormatterCallback: (ms) {
                final d = Duration(milliseconds: ms.round());
                final h = d.inHours;
                final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
                final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
                return h > 0 ? '$h:$m:$s' : '$m:$s';
              },
              onChanged: widget.onChanged,
            ),
          ),
        ),
      ),
    );
  }
}
