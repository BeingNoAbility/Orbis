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
    this.excludeTooltipFromSemantics = false,
    this.selected,
    this.toggled,
    this.checked,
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

  /// When `true`, hides [tooltip] from screen readers to avoid announcing the
  /// same label twice when the surface already renders identical visible text.
  final bool excludeTooltipFromSemantics;

  /// Optional semantic selected state exposed to screen readers.
  final bool? selected;

  /// Optional semantic toggled (switch) state exposed to screen readers.
  final bool? toggled;

  /// Optional semantic checked (checkbox) state exposed to screen readers.
  final bool? checked;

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
      button: widget.toggled == null && widget.checked == null,
      enabled: widget.enabled,
      selected: widget.selected,
      toggled: widget.toggled,
      checked: widget.checked,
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
        ? Tooltip(
            message: widget.tooltip!,
            excludeFromSemantics: widget.excludeTooltipFromSemantics,
            child: surface,
          )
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

/// Two-stage 10-foot Android TV text field that eliminates D-pad focus traps:
///
/// 1. **Browse state (default)**: focuses like a standard [TvFocusableSurface]
///    without summoning the IME or capturing directional arrows, so the user can
///    freely move Up/Down/Left/Right across form fields.
/// 2. **Edit state (entered on OK/Select)**: mounts and focuses a high-contrast
///    dark [TextField]. Pressing TV `BACK` (via [exitEditSignal] + `PopScope`),
///    `Escape`, or IME `Done` exits edit mode, hides the keyboard, and restores
///    focus back to this field's browse surface without dismissing the dialog.
class TvEditableField extends StatefulWidget {
  /// Creates a two-stage TV text field.
  const TvEditableField({
    required this.controller,
    required this.focusNode,
    required this.label,
    required this.icon,
    required this.editHint,
    required this.editingHint,
    this.hintText,
    this.obscureText = false,
    this.autofocus = false,
    this.enabled = true,
    this.keyboardType,
    this.textInputAction = TextInputAction.done,
    this.inputFormatters,
    this.onChanged,
    this.onEditingChanged,
    this.exitEditSignal,
    this.onMoveUp,
    this.onMoveDown,
    this.onMoveLeft,
    this.onMoveRight,
    this.clampUp = false,
    this.clampDown = false,
    this.clampLeft = false,
    this.clampRight = false,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String label;
  final String? hintText;
  final IconData icon;
  final String editHint;
  final String editingHint;
  final bool obscureText;
  final bool autofocus;
  final bool enabled;
  final TextInputType? keyboardType;
  final TextInputAction textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<bool>? onEditingChanged;
  final Listenable? exitEditSignal;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;
  final bool clampUp;
  final bool clampDown;
  final bool clampLeft;
  final bool clampRight;

  @override
  State<TvEditableField> createState() => _TvEditableFieldState();
}

class _TvEditableFieldState extends State<TvEditableField>
    with WidgetsBindingObserver {
  final FocusNode _inputNode = FocusNode(debugLabel: 'tv-editable-input');
  bool _editing = false;
  bool _sawSoftKeyboardOpen = false;
  bool _inputEverFocused = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _inputNode.addListener(_onInputFocusChanged);
    widget.controller.addListener(_onTextChanged);
    widget.exitEditSignal?.addListener(_onExternalExit);
  }

  void _onInputFocusChanged() {
    if (_inputNode.hasFocus) {
      _inputEverFocused = true;
      return;
    }
    if (_editing && _inputEverFocused) {
      _inputEverFocused = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _editing && !_inputNode.hasFocus) {
          _exitEditing(restoreFocus: false);
        }
      });
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || !_editing) return;
    final view = View.maybeOf(context);
    final bottomInset = view?.viewInsets.bottom ?? 0.0;
    if (bottomInset > 0) {
      _sawSoftKeyboardOpen = true;
    } else if (_sawSoftKeyboardOpen) {
      // Android TV soft IME (e.g. Sogou / Leanback keyboard) consumes the
      // first physical BACK key to close itself without notifying Flutter's
      // PopScope. Auto-exiting edit mode when viewInsets collapses from >0 to 0
      // ensures a single BACK closes the keyboard AND returns to browse focus.
      _sawSoftKeyboardOpen = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _editing) {
          _exitEditing();
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant TvEditableField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
    if (oldWidget.exitEditSignal != widget.exitEditSignal) {
      oldWidget.exitEditSignal?.removeListener(_onExternalExit);
      widget.exitEditSignal?.addListener(_onExternalExit);
    }
    if (!widget.enabled && _editing) {
      // Never call setState() or parent callbacks synchronously inside
      // didUpdateWidget (prevents "setState() called during build").
      _editing = false;
      _sawSoftKeyboardOpen = false;
      _inputEverFocused = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(
          SystemChannels.textInput
              .invokeMethod<void>('TextInput.hide')
              .catchError((_) {}),
        );
        if (mounted) {
          widget.onEditingChanged?.call(false);
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _inputNode.removeListener(_onInputFocusChanged);
    widget.controller.removeListener(_onTextChanged);
    widget.exitEditSignal?.removeListener(_onExternalExit);
    _inputNode.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted && !_editing) {
      setState(() {});
    }
  }

  void _onExternalExit() {
    if (_editing) {
      _exitEditing();
    }
  }

  void _enterEditing() {
    if (!widget.enabled || _editing) return;
    _sawSoftKeyboardOpen = false;
    _inputEverFocused = false;
    setState(() => _editing = true);
    widget.onEditingChanged?.call(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_editing) return;
      _inputNode.requestFocus();
      // Place cursor at end so remote users can backspace/append naturally.
      widget.controller.selection = TextSelection.collapsed(
        offset: widget.controller.text.length,
      );
      final ctx = _inputNode.context;
      if (ctx != null && Scrollable.maybeOf(ctx) != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          alignment: 0.35,
        );
      }
    });
  }

  void _exitEditing({bool restoreFocus = true}) {
    if (!_editing) return;
    _sawSoftKeyboardOpen = false;
    _inputEverFocused = false;
    unawaited(
      SystemChannels.textInput
          .invokeMethod<void>('TextInput.hide')
          .catchError((_) {}),
    );
    setState(() => _editing = false);
    widget.onEditingChanged?.call(false);
    if (restoreFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.focusNode.context != null) {
          TvLinearFocusHelper.focusAndReveal(widget.focusNode);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_editing) {
      return Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          // Handle desktop/USB keyboard `Escape` here; Android TV remote BACK
          // (`LogicalKeyboardKey.goBack`) is handled exclusively by the
          // enclosing `PopScope` so a single physical BACK press never triggers
          // both `_exitEditing()` and a trailing route pop.
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _exitEditing();
            return KeyEventResult.handled;
          }
          // Intercept vertical D-pad navigation in edit mode so focus never
          // leaks out of `_inputNode` while `_editing` remains stuck at `true`.
          if (event is KeyDownEvent || event is KeyRepeatEvent) {
            if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
              if (event is KeyDownEvent) {
                final moveUp = widget.onMoveUp;
                _exitEditing(restoreFocus: moveUp == null);
                if (moveUp != null) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) moveUp();
                  });
                }
              }
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
              if (event is KeyDownEvent) {
                final moveDown = widget.onMoveDown;
                _exitEditing(restoreFocus: moveDown == null);
                if (moveDown != null) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) moveDown();
                  });
                }
              }
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          decoration: BoxDecoration(
            color: const Color(0xFF070D19),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.focusRing, width: 2.2),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: AppTheme.focusRing.withValues(alpha: 0.28),
                blurRadius: 12,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(widget.icon, size: 15, color: AppTheme.focusRing),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppTheme.focusRing,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.focusRing.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      widget.editingHint,
                      style: const TextStyle(
                        color: AppTheme.focusRing,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              TextField(
                controller: widget.controller,
                focusNode: _inputNode,
                autofocus: true,
                obscureText: widget.obscureText,
                keyboardType: widget.keyboardType,
                textInputAction: widget.textInputAction,
                inputFormatters: widget.inputFormatters,
                onChanged: widget.onChanged,
                onSubmitted: (_) => _exitEditing(),
                onEditingComplete: _exitEditing,
                cursorColor: AppTheme.focusRing,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: const Color(0xFF0E1729),
                  hintText: widget.hintText,
                  hintStyle: const TextStyle(
                    color: Color(0xFF94A3B8),
                    fontSize: 14,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                      color: Colors.white.withValues(alpha: 0.22),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                      color: Colors.white.withValues(alpha: 0.22),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(
                      color: AppTheme.focusRing,
                      width: 1.6,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final raw = widget.controller.text;
    final hasValue = raw.isNotEmpty;
    final displayText = !hasValue
        ? (widget.hintText ?? '')
        : widget.obscureText
        ? '•' * raw.length.clamp(1, 14)
        : raw;

    return TvFocusableSurface(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      enabled: widget.enabled,
      borderRadius: 14,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      backgroundColor: const Color(0xFF0B1220),
      focusedBackgroundColor: const Color(0xFF1A2B49),
      borderColor: Colors.white.withValues(alpha: 0.16),
      focusedBorderColor: AppTheme.focusRing,
      focusedGlow: true,
      onMoveUp: widget.onMoveUp,
      onMoveDown: widget.onMoveDown,
      onMoveLeft: widget.onMoveLeft,
      onMoveRight: widget.onMoveRight,
      clampUp: widget.clampUp,
      clampDown: widget.clampDown,
      clampLeft: widget.clampLeft,
      clampRight: widget.clampRight,
      onPressed: _enterEditing,
      builder: (context, focused) => Row(
        children: [
          Icon(
            widget.icon,
            size: 20,
            color: focused ? AppTheme.focusRing : Colors.white70,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: focused
                        ? AppTheme.focusRing
                        : const Color(0xFFCBD5E1),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  displayText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: hasValue ? Colors.white : const Color(0xFF94A3B8),
                    fontSize: 15,
                    fontWeight: hasValue ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          if (focused) ...[
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.focusRing.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: AppTheme.focusRing.withValues(alpha: 0.55),
                ),
              ),
              child: Text(
                widget.editHint,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
