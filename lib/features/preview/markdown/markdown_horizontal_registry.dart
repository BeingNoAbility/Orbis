import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';

/// Tracks mounted horizontally scrollable Markdown blocks (tables and code
/// blocks) so Android TV D-pad `Left` / `Right` keys can scroll whichever
/// overflowing block is most centered inside the visible Markdown viewport.
class OrbisMarkdownHorizontalRegistry {
  final Map<Object, _HorizontalScrollEntry> _entries =
      <Object, _HorizontalScrollEntry>{};
  final ValueNotifier<Object?> _activeToken = ValueNotifier<Object?>(null);
  GlobalKey? _viewportKey;
  bool _refreshScheduled = false;
  bool _disposed = false;

  /// Token of the currently active visible overflowing horizontal block, or
  /// `null` when no overflowing block intersects the viewport.
  ValueListenable<Object?> get activeToken => _activeToken;

  /// Attaches the [GlobalKey] of the hosting vertical Markdown viewport so
  /// candidate blocks are clipped against the exact visible viewport rectangle.
  void attachViewport(GlobalKey key) {
    if (_disposed) return;
    _viewportKey = key;
    scheduleRefresh();
  }

  /// Detaches [key] when the hosting viewport unmounts or swaps.
  void detachViewport(GlobalKey key) {
    if (_disposed) return;
    if (identical(_viewportKey, key)) {
      _viewportKey = null;
      // Never notify ValueNotifier listeners synchronously from dispose() or
      // didUpdateWidget() while the widget tree is locked or building.
      scheduleRefresh();
    }
  }

  /// Registers a mounted horizontal scroller identified by [token].
  void register(
    Object token, {
    required ScrollController controller,
    required BuildContext? Function() getContext,
  }) {
    if (_disposed) return;
    _entries[token] = _HorizontalScrollEntry(
      token: token,
      controller: controller,
      getContext: getContext,
    );
    scheduleRefresh();
  }

  /// Unregisters [token] when its horizontal scroller unmounts.
  void unregister(Object token) {
    if (_disposed) return;
    final removed = _entries.remove(token);
    if (removed != null) {
      // Defer activeToken updates to post-frame because unregister() is called
      // during dispose()/didUpdateWidget() while sibling ValueListenableBuilders
      // may still be mounted in a locked/building element tree.
      scheduleRefresh();
    }
  }

  /// Coalesces a post-frame recalculation of [activeToken].
  void scheduleRefresh() {
    if (_disposed || _refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (_disposed) return;
      refreshActive();
    });
  }

  /// Recomputes [activeToken] immediately using the current laid-out geometry.
  ///
  /// Each overflowing block is clipped to its visible intersection
  /// `[visTop, visBottom]` with the hosting viewport (`visHeight >= 24.0`).
  /// The block whose visible intersection midpoint is closest to the viewport
  /// midpoint wins (breaking ties in favor of larger visible height), ensuring
  /// tall multi-screen tables stay active while on screen.
  void refreshActive() {
    if (_disposed) return;
    final next = _resolveActiveEntry();
    final nextToken = next?.token;
    if (_activeToken.value != nextToken) {
      _activeToken.value = nextToken;
    }
  }

  /// Scrolls the currently active visible overflowing block horizontally by
  /// [delta] pixels, clamping within `[minScrollExtent, maxScrollExtent]`.
  ///
  /// Returns `true` when an overflowing block is currently visible in the
  /// viewport, and `false` otherwise.
  bool scrollActiveHorizontally(double delta) {
    if (_disposed) return false;
    refreshActive();
    final token = _activeToken.value;
    if (token == null) return false;
    final entry = _entries[token];
    if (entry == null) return false;
    final controller = entry.controller;
    if (!controller.hasClients || controller.positions.length != 1) {
      return false;
    }
    final pos = controller.position;
    if (!pos.hasContentDimensions || !pos.hasPixels) return false;
    if (pos.maxScrollExtent <= 0.5) return false;
    final target = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((target - pos.pixels).abs() > 0.01) {
      controller.jumpTo(target);
    }
    return true;
  }

  _HorizontalScrollEntry? _resolveActiveEntry() {
    if (_entries.isEmpty) return null;
    final vpContext = _viewportKey?.currentContext;
    if (vpContext == null || !vpContext.mounted) return null;
    final vpRender = vpContext.findRenderObject();
    if (vpRender is! RenderBox || !vpRender.attached || !vpRender.hasSize) {
      return null;
    }
    final vpHeight = vpRender.size.height;
    if (vpHeight <= 0) return null;
    final vpTop = vpRender.localToGlobal(Offset.zero).dy;
    final vpBottom = vpTop + vpHeight;
    final vpMid = (vpTop + vpBottom) * 0.5;

    _HorizontalScrollEntry? best;
    var bestDistance = double.infinity;
    var bestVisibleHeight = -1.0;
    var bestVisTop = double.infinity;

    for (final entry in _entries.values) {
      final controller = entry.controller;
      if (!controller.hasClients || controller.positions.length != 1) {
        continue;
      }
      final pos = controller.position;
      if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0.5) continue;

      final ctx = entry.getContext();
      if (ctx == null || !ctx.mounted) continue;
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) continue;

      final top = ro.localToGlobal(Offset.zero).dy;
      final bottom = top + ro.size.height;
      final visTop = math.max(top, vpTop);
      final visBottom = math.min(bottom, vpBottom);
      final visHeight = visBottom - visTop;
      if (visHeight < 24.0) continue;

      final visMid = (visTop + visBottom) * 0.5;
      final distance = (visMid - vpMid).abs();
      final isCloser = distance < bestDistance - 0.5;
      final sameDistance = (distance - bestDistance).abs() <= 0.5;
      final isTieTaller = sameDistance && visHeight > bestVisibleHeight + 0.5;
      final isTieTopmost =
          sameDistance &&
          (visHeight - bestVisibleHeight).abs() <= 0.5 &&
          visTop < bestVisTop;
      if (isCloser || isTieTaller || isTieTopmost) {
        best = entry;
        bestDistance = distance;
        bestVisibleHeight = visHeight;
        bestVisTop = visTop;
      }
    }

    return best;
  }

  /// Releases resources held by this registry.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _entries.clear();
    _viewportKey = null;
    _activeToken.dispose();
  }
}

class _HorizontalScrollEntry {
  const _HorizontalScrollEntry({
    required this.token,
    required this.controller,
    required this.getContext,
  });

  final Object token;
  final ScrollController controller;
  final BuildContext? Function() getContext;
}

/// Horizontally scrollable container for wide Markdown tables and code blocks
/// with desktop-visible scrollbars and Android TV active-block highlighting.
class MarkdownHorizontalScroller extends StatefulWidget {
  /// Creates a horizontal Markdown scroller.
  const MarkdownHorizontalScroller({
    required this.child,
    required this.isTv,
    required this.registry,
    required this.contentPaddingWhenFits,
    required this.contentPaddingWhenScrollable,
    required this.activeBorderRadius,
    this.addTvFramePadding = false,
    super.key,
  });

  final Widget child;
  final bool isTv;
  final OrbisMarkdownHorizontalRegistry? registry;
  final EdgeInsetsGeometry contentPaddingWhenFits;
  final EdgeInsetsGeometry contentPaddingWhenScrollable;
  final BorderRadiusGeometry activeBorderRadius;
  final bool addTvFramePadding;

  @override
  State<MarkdownHorizontalScroller> createState() =>
      _MarkdownHorizontalScrollerState();
}

class _MarkdownHorizontalScrollerState
    extends State<MarkdownHorizontalScroller> {
  final ScrollController _controller = ScrollController();
  final Object _token = Object();
  bool _canScroll = false;
  bool _metricsSyncScheduled = false;
  bool _pendingRegistryRefresh = false;

  @override
  void initState() {
    super.initState();
    widget.registry?.register(
      _token,
      controller: _controller,
      getContext: () => mounted ? context : null,
    );
    _scheduleMetricsSync(forceRegistryRefresh: true);
  }

  @override
  void didUpdateWidget(covariant MarkdownHorizontalScroller oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.registry != oldWidget.registry) {
      oldWidget.registry?.unregister(_token);
      widget.registry?.register(
        _token,
        controller: _controller,
        getContext: () => mounted ? context : null,
      );
      _scheduleMetricsSync(forceRegistryRefresh: true);
    } else {
      _scheduleMetricsSync(forceRegistryRefresh: false);
    }
  }

  @override
  void dispose() {
    widget.registry?.unregister(_token);
    _controller.dispose();
    super.dispose();
  }

  void _scheduleMetricsSync({required bool forceRegistryRefresh}) {
    if (forceRegistryRefresh) {
      _pendingRegistryRefresh = true;
    }
    if (_metricsSyncScheduled) return;
    _metricsSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsSyncScheduled = false;
      final forceRefresh = _pendingRegistryRefresh;
      _pendingRegistryRefresh = false;
      if (!mounted ||
          !_controller.hasClients ||
          _controller.positions.length != 1) {
        return;
      }
      final pos = _controller.position;
      if (!pos.hasContentDimensions) return;
      final next = pos.maxScrollExtent > 0.5;
      if (next != _canScroll) {
        setState(() => _canScroll = next);
        widget.registry?.scheduleRefresh();
      } else if (forceRefresh) {
        widget.registry?.scheduleRefresh();
      }
    });
  }

  bool _isDesktopPlatform(BuildContext context) {
    if (widget.isTv) return false;
    final platform = Theme.of(context).platform;
    return platform == TargetPlatform.windows ||
        platform == TargetPlatform.linux ||
        platform == TargetPlatform.macOS;
  }

  Widget _buildScrollbarShell(
    BuildContext context, {
    required bool isActiveOnTv,
    required Widget scrollChild,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isDesktop = _isDesktopPlatform(context);

    final scrollbarTheme = ScrollbarThemeData(
      thickness: WidgetStatePropertyAll<double>(widget.isTv ? 6.0 : 8.0),
      radius: const Radius.circular(4),
      crossAxisMargin: 2.0,
      mainAxisMargin: 4.0,
      thumbColor: widget.isTv
          ? WidgetStatePropertyAll<Color>(
              isActiveOnTv
                  ? AppTheme.focusRing
                  : Colors.white.withValues(alpha: 0.42),
            )
          : WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.dragged)) {
                return scheme.onSurface.withValues(alpha: isDark ? 0.74 : 0.62);
              }
              if (states.contains(WidgetState.hovered)) {
                return scheme.onSurface.withValues(alpha: isDark ? 0.58 : 0.48);
              }
              return scheme.onSurface.withValues(alpha: isDark ? 0.40 : 0.34);
            }),
      trackColor: WidgetStatePropertyAll<Color>(
        scheme.onSurface.withValues(alpha: isDark ? 0.08 : 0.05),
      ),
      trackBorderColor: WidgetStatePropertyAll<Color>(
        scheme.onSurface.withValues(alpha: isDark ? 0.16 : 0.10),
      ),
    );

    final Widget scrollbar = MediaQuery.removePadding(
      context: context,
      removeBottom: true,
      removeLeft: true,
      removeRight: true,
      child: ScrollbarTheme(
        data: scrollbarTheme,
        child: Scrollbar(
          controller: _controller,
          thumbVisibility: _canScroll,
          trackVisibility: isDesktop && _canScroll,
          interactive: true,
          notificationPredicate: (notification) =>
              notification.depth == 0 &&
              notification.metrics.axis == Axis.horizontal,
          child: scrollChild,
        ),
      ),
    );

    if (!widget.isTv) return scrollbar;

    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 110),
      padding: widget.addTvFramePadding
          ? const EdgeInsets.all(2)
          : EdgeInsets.zero,
      decoration: BoxDecoration(
        color: isActiveOnTv
            ? AppTheme.focusRing.withValues(alpha: 0.06)
            : Colors.transparent,
        borderRadius: widget.activeBorderRadius,
        border: Border.all(
          color: isActiveOnTv
              ? AppTheme.focusRing.withValues(alpha: 0.78)
              : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: scrollbar,
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget scrollChild = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == Axis.horizontal) {
          final next = notification.metrics.maxScrollExtent > 0.5;
          if (next != _canScroll) {
            _scheduleMetricsSync(forceRegistryRefresh: true);
          }
        }
        return false;
      },
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        controller: _controller,
        padding: _canScroll
            ? widget.contentPaddingWhenScrollable
            : widget.contentPaddingWhenFits,
        child: widget.child,
      ),
    );

    final registry = widget.registry;
    if (widget.isTv && registry != null) {
      return ValueListenableBuilder<Object?>(
        valueListenable: registry.activeToken,
        child: scrollChild,
        builder: (context, activeToken, child) {
          return _buildScrollbarShell(
            context,
            isActiveOnTv: _canScroll && activeToken == _token,
            scrollChild: child!,
          );
        },
      );
    }

    return _buildScrollbarShell(
      context,
      isActiveOnTv: false,
      scrollChild: scrollChild,
    );
  }
}
