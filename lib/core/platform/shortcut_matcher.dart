import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Parses and formats user-customizable shortcut strings (e.g. `Space`, `F`,
/// `F5`, `[`, `]`, `\`, `ArrowLeft`, `Ctrl+T`, `Ctrl+Shift+N`, `Ctrl+\`) into
/// Flutter [SingleActivator]s and direct [KeyEvent] matches.
abstract final class ShortcutMatcher {
  /// Parses [keySpec] into a [SingleActivator], or `null` if invalid.
  static SingleActivator? parseActivator(String? keySpec) {
    if (keySpec == null) return null;
    final trimmed = keySpec.trim();
    if (trimmed.isEmpty) return null;

    final parts = _splitParts(trimmed);
    if (parts.isEmpty) return null;

    var control = false;
    var meta = false;
    var alt = false;
    var shift = false;
    String? keyToken;

    for (final part in parts) {
      if (part == 'ctrl' || part == 'control') {
        control = true;
      } else if (part == 'cmd' || part == 'meta') {
        meta = true;
      } else if (part == 'alt' || part == 'option') {
        alt = true;
      } else if (part == 'shift') {
        shift = true;
      } else {
        keyToken = part;
      }
    }
    if (keyToken == null) return null;

    final key = _resolveKey(keyToken);
    if (key == null) return null;
    return SingleActivator(
      key,
      control: control,
      meta: meta,
      alt: alt,
      shift: shift,
    );
  }

  /// Returns `true` when [event] matches [keySpec] given current keyboard
  /// modifiers. When [allowMetaAsControl] is `true`, `Ctrl+...` also matches
  /// `Cmd+...` on macOS keyboards.
  static bool matchesEvent(
    KeyEvent event,
    String? keySpec, {
    bool allowMetaAsControl = true,
  }) {
    if (event is! KeyDownEvent) return false;
    final activator = parseActivator(keySpec);
    if (activator == null) return false;
    if (event.logicalKey != activator.trigger) return false;

    final kb = HardwareKeyboard.instance;
    final ctrlDown = kb.isControlPressed;
    final metaDown = kb.isMetaPressed;
    final altDown = kb.isAltPressed;
    final shiftDown = kb.isShiftPressed;

    if (activator.alt != altDown) return false;
    if (activator.shift != shiftDown) return false;

    if (allowMetaAsControl && activator.control && !activator.meta) {
      return ctrlDown || metaDown;
    }
    return activator.control == ctrlDown && activator.meta == metaDown;
  }

  /// Formats a pressed [KeyDownEvent] into a normalized shortcut specification
  /// string (for Settings shortcut recording), returning `null` for bare
  /// modifier keys.
  static String? formatKeyEvent(KeyDownEvent event) {
    final key = event.logicalKey;
    if (_isModifierOnly(key)) return null;
    final token = _tokenForKey(key);
    if (token == null) return null;
    final kb = HardwareKeyboard.instance;
    final parts = <String>[];
    if (kb.isControlPressed || kb.isMetaPressed) parts.add('Ctrl');
    if (kb.isAltPressed) parts.add('Alt');
    if (kb.isShiftPressed && !_isPunctuationWithImplicitShift(key)) {
      parts.add('Shift');
    }
    parts.add(token);
    return parts.join('+');
  }

  static bool _isModifierOnly(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.control ||
        key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.meta ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight ||
        key == LogicalKeyboardKey.alt ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.shift ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight;
  }

  static bool _isPunctuationWithImplicitShift(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.bracketLeft ||
        key == LogicalKeyboardKey.bracketRight ||
        key == LogicalKeyboardKey.backslash ||
        key == LogicalKeyboardKey.slash ||
        key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.equal;
  }

  static List<String> _splitParts(String raw) {
    // Handle '+' itself as a key token (e.g. 'Ctrl++' or '+') cleanly.
    if (raw == '+') return const <String>['+'];
    return raw
        .split('+')
        .map((part) => part.trim().toLowerCase())
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
  }

  static LogicalKeyboardKey? _resolveKey(String token) {
    return switch (token) {
      'space' || ' ' => LogicalKeyboardKey.space,
      'enter' || 'return' => LogicalKeyboardKey.enter,
      'esc' || 'escape' => LogicalKeyboardKey.escape,
      'tab' => LogicalKeyboardKey.tab,
      'backspace' => LogicalKeyboardKey.backspace,
      'delete' || 'del' => LogicalKeyboardKey.delete,
      'home' => LogicalKeyboardKey.home,
      'end' => LogicalKeyboardKey.end,
      'pageup' => LogicalKeyboardKey.pageUp,
      'pagedown' => LogicalKeyboardKey.pageDown,
      'arrowleft' || 'left' => LogicalKeyboardKey.arrowLeft,
      'arrowright' || 'right' => LogicalKeyboardKey.arrowRight,
      'arrowup' || 'up' => LogicalKeyboardKey.arrowUp,
      'arrowdown' || 'down' => LogicalKeyboardKey.arrowDown,
      '[' || 'bracketleft' => LogicalKeyboardKey.bracketLeft,
      ']' || 'bracketright' => LogicalKeyboardKey.bracketRight,
      '\\' || 'backslash' => LogicalKeyboardKey.backslash,
      '/' || 'slash' => LogicalKeyboardKey.slash,
      '-' || 'minus' => LogicalKeyboardKey.minus,
      '=' || 'equal' || '+' => LogicalKeyboardKey.equal,
      ',' || 'comma' => LogicalKeyboardKey.comma,
      '.' || 'period' => LogicalKeyboardKey.period,
      ';' || 'semicolon' => LogicalKeyboardKey.semicolon,
      'f1' => LogicalKeyboardKey.f1,
      'f2' => LogicalKeyboardKey.f2,
      'f3' => LogicalKeyboardKey.f3,
      'f4' => LogicalKeyboardKey.f4,
      'f5' => LogicalKeyboardKey.f5,
      'f6' => LogicalKeyboardKey.f6,
      'f7' => LogicalKeyboardKey.f7,
      'f8' => LogicalKeyboardKey.f8,
      'f9' => LogicalKeyboardKey.f9,
      'f10' => LogicalKeyboardKey.f10,
      'f11' => LogicalKeyboardKey.f11,
      'f12' => LogicalKeyboardKey.f12,
      'a' => LogicalKeyboardKey.keyA,
      'b' => LogicalKeyboardKey.keyB,
      'c' => LogicalKeyboardKey.keyC,
      'd' => LogicalKeyboardKey.keyD,
      'e' => LogicalKeyboardKey.keyE,
      'f' => LogicalKeyboardKey.keyF,
      'g' => LogicalKeyboardKey.keyG,
      'h' => LogicalKeyboardKey.keyH,
      'i' => LogicalKeyboardKey.keyI,
      'j' => LogicalKeyboardKey.keyJ,
      'k' => LogicalKeyboardKey.keyK,
      'l' => LogicalKeyboardKey.keyL,
      'm' => LogicalKeyboardKey.keyM,
      'n' => LogicalKeyboardKey.keyN,
      'o' => LogicalKeyboardKey.keyO,
      'p' => LogicalKeyboardKey.keyP,
      'q' => LogicalKeyboardKey.keyQ,
      'r' => LogicalKeyboardKey.keyR,
      's' => LogicalKeyboardKey.keyS,
      't' => LogicalKeyboardKey.keyT,
      'u' => LogicalKeyboardKey.keyU,
      'v' => LogicalKeyboardKey.keyV,
      'w' => LogicalKeyboardKey.keyW,
      'x' => LogicalKeyboardKey.keyX,
      'y' => LogicalKeyboardKey.keyY,
      'z' => LogicalKeyboardKey.keyZ,
      '0' => LogicalKeyboardKey.digit0,
      '1' => LogicalKeyboardKey.digit1,
      '2' => LogicalKeyboardKey.digit2,
      '3' => LogicalKeyboardKey.digit3,
      '4' => LogicalKeyboardKey.digit4,
      '5' => LogicalKeyboardKey.digit5,
      '6' => LogicalKeyboardKey.digit6,
      '7' => LogicalKeyboardKey.digit7,
      '8' => LogicalKeyboardKey.digit8,
      '9' => LogicalKeyboardKey.digit9,
      _ => null,
    };
  }

  static String? _tokenForKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.space) return 'Space';
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      return 'Enter';
    }
    if (key == LogicalKeyboardKey.escape) return 'Escape';
    if (key == LogicalKeyboardKey.tab) return 'Tab';
    if (key == LogicalKeyboardKey.backspace) return 'Backspace';
    if (key == LogicalKeyboardKey.delete) return 'Delete';
    if (key == LogicalKeyboardKey.home) return 'Home';
    if (key == LogicalKeyboardKey.end) return 'End';
    if (key == LogicalKeyboardKey.pageUp) return 'PageUp';
    if (key == LogicalKeyboardKey.pageDown) return 'PageDown';
    if (key == LogicalKeyboardKey.arrowLeft) return 'ArrowLeft';
    if (key == LogicalKeyboardKey.arrowRight) return 'ArrowRight';
    if (key == LogicalKeyboardKey.arrowUp) return 'ArrowUp';
    if (key == LogicalKeyboardKey.arrowDown) return 'ArrowDown';
    if (key == LogicalKeyboardKey.bracketLeft) return '[';
    if (key == LogicalKeyboardKey.bracketRight) return ']';
    if (key == LogicalKeyboardKey.backslash) return '\\';
    if (key == LogicalKeyboardKey.slash) return '/';
    if (key == LogicalKeyboardKey.minus) return '-';
    if (key == LogicalKeyboardKey.equal) return '=';
    if (key == LogicalKeyboardKey.comma) return ',';
    if (key == LogicalKeyboardKey.period) return '.';
    if (key == LogicalKeyboardKey.semicolon) return ';';
    final label = key.keyLabel.trim();
    if (label.length == 1) return label.toUpperCase();
    if (RegExp(r'^F([1-9]|1[0-2])$', caseSensitive: false).hasMatch(label)) {
      return label.toUpperCase();
    }
    return null;
  }
}
