import 'dart:async';

import 'package:orbis/core/l10n/l10n_provider.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Descriptor for one option inside [OrbisSegmentedPill].
class OrbisSegmentOption<T> {
  /// Creates a segment descriptor.
  const OrbisSegmentOption({
    required this.value,
    required this.label,
    this.icon,
  });

  /// Segment value.
  final T value;

  /// Display text.
  final String label;

  /// Optional compact icon.
  final IconData? icon;
}

/// Sleek translucent rounded pill segment control replacing heavy Material
/// bordered `SegmentedButton` across Transfers, Library, Destination Picker,
/// and Settings.
class OrbisSegmentedPill<T> extends StatelessWidget {
  /// Creates a segmented pill.
  const OrbisSegmentedPill({
    required this.options,
    required this.selected,
    required this.onChanged,
    this.expand = true,
    this.compact = false,
    super.key,
  });

  /// Ordered options to display.
  final List<OrbisSegmentOption<T>> options;

  /// Currently selected value.
  final T selected;

  /// Invoked when the user selects another segment.
  final ValueChanged<T> onChanged;

  /// When true, segments share available width equally.
  final bool expand;

  /// Slightly tighter padding for narrow desktop drawers.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final trackColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : MicaPalette.lightInkDark.withValues(alpha: 0.06);
    final activeFill = isDark
        ? scheme.primary.withValues(alpha: 0.24)
        : Colors.white.withValues(alpha: 0.94);

    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    Widget buildSegment(OrbisSegmentOption<T> opt) {
      final isSelected = opt.value == selected;
      final fg = isSelected ? scheme.primary : scheme.onSurfaceVariant;
      final radius = BorderRadius.circular(AppTheme.radiusMd - 2);
      // Omit redundant `label:` here because the child `Text(opt.label)`
      // merges its semantic label directly into this button node, preventing
      // TalkBack / VoiceOver from announcing the segment label twice.
      final item = Semantics(
        button: true,
        selected: isSelected,
        inMutuallyExclusiveGroup: true,
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: () {
              if (!isSelected) onChanged(opt.value);
            },
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              constraints: BoxConstraints(minHeight: compact ? 36 : 48),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 14,
                vertical: compact ? 8 : 10,
              ),
              decoration: BoxDecoration(
                color: isSelected ? activeFill : Colors.transparent,
                borderRadius: radius,
                border: Border.all(
                  color: isSelected
                      ? scheme.primary.withValues(alpha: isDark ? 0.55 : 0.38)
                      : Colors.transparent,
                  width: 1,
                ),
                boxShadow: isSelected && !isDark
                    ? <BoxShadow>[
                        BoxShadow(
                          color: MicaPalette.lightInkDark.withValues(
                            alpha: 0.06,
                          ),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (opt.icon != null) ...[
                    Icon(opt.icon, size: compact ? 14 : 15, color: fg),
                    const SizedBox(width: 5),
                  ],
                  Flexible(
                    child: Text(
                      opt.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: fg,
                        fontWeight: isSelected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return expand ? Expanded(child: item) : item;
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(color: AppTheme.hairline(context)),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [for (final opt in options) buildSegment(opt)],
      ),
    );
  }
}

/// Option item inside [OrbisFrostedDropdown].
class OrbisDropdownItem<T> {
  /// Creates a dropdown item.
  const OrbisDropdownItem({
    required this.value,
    required this.label,
    this.subtitle,
    this.icon,
    this.trailingHint,
    this.enabled = true,
  });

  final T value;
  final String label;
  final String? subtitle;
  final IconData? icon;
  final String? trailingHint;
  final bool enabled;
}

/// Unified Orbis 2B frosted-glass dropdown capsule replacing raw Material
/// `DropdownButton` / `DropdownButtonFormField` everywhere.
class OrbisFrostedDropdown<T> extends StatelessWidget {
  /// Creates a frosted dropdown.
  const OrbisFrostedDropdown({
    required this.value,
    required this.items,
    required this.onChanged,
    this.leadingIcon,
    this.labelOverride,
    this.badgeText,
    this.compact = false,
    this.expand = false,
    this.minMenuWidth = 210,
    this.maxMenuWidth = 300,
    this.alignRight = false,
    super.key,
  });

  final T value;
  final List<OrbisDropdownItem<T>> items;
  final ValueChanged<T> onChanged;
  final IconData? leadingIcon;
  final String? labelOverride;
  final String? badgeText;
  final bool compact;
  final bool expand;
  final double minMenuWidth;
  final double maxMenuWidth;
  final bool alignRight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final current = items.where((i) => i.value == value).firstOrNull;
    final display = labelOverride ?? current?.label ?? '';
    final icon = leadingIcon ?? current?.icon;

    return Semantics(
      button: true,
      label: badgeText != null && badgeText!.isNotEmpty
          ? '$display, $badgeText'
          : display,
      value: display,
      child: Builder(
        builder: (btnCtx) => Material(
          color: AppTheme.panelSurface(context).withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: () async {
              final renderObject = btnCtx.findRenderObject();
              final box = renderObject is RenderBox ? renderObject : null;
              final anchor = box != null
                  ? box.localToGlobal(
                      Offset(
                        alignRight ? box.size.width : 0,
                        box.size.height + 4,
                      ),
                    )
                  : const Offset(24, 64);
              final entries = <OrbisMenuEntry>[
                for (var i = 0; i < items.length; i++)
                  OrbisMenuAction(
                    OrbisMenuItem(
                      id: '$i',
                      label: items[i].label,
                      subtitle: items[i].subtitle,
                      icon: items[i].icon,
                      trailingHint: items[i].trailingHint,
                      enabled: items[i].enabled,
                      checked: items[i].value == value,
                    ),
                  ),
              ];
              final picked = await showOrbisFrostedMenu(
                context: context,
                anchorPosition: anchor,
                entries: entries,
                minWidth: minMenuWidth,
                maxWidth: maxMenuWidth,
                alignRight: alignRight,
              );
              if (picked == null) return;
              final idx = int.tryParse(picked);
              if (idx != null && idx >= 0 && idx < items.length) {
                onChanged(items[idx].value);
              }
            },
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 9 : 12,
                vertical: compact ? 5 : 7,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                border: Border.all(color: AppTheme.hairline(context)),
              ),
              child: Row(
                mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: compact ? 15 : 16, color: scheme.primary),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    fit: expand ? FlexFit.tight : FlexFit.loose,
                    child: Text(
                      display,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (badgeText != null && badgeText!.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer.withValues(
                          alpha: 0.85,
                        ),
                        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                      ),
                      child: Text(
                        badgeText!,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 3),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: compact ? 17 : 18,
                    color: scheme.onSurfaceVariant,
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

/// Unified frosted storage / site selector shared by Mobile top-left AppBar
/// dropdown and Desktop Split View secondary pane.
class OrbisStorageSelector extends ConsumerWidget {
  /// Creates a unified storage selector.
  const OrbisStorageSelector({
    required this.activeServerId,
    required this.onSelectServer,
    this.isReadOnly = false,
    this.compact = false,
    this.expand = false,
    this.pillStyle = false,
    this.onAddSite,
    super.key,
  });

  final String? activeServerId;
  final ValueChanged<String> onSelectServer;
  final bool isReadOnly;
  final bool compact;
  final bool expand;
  final bool pillStyle;
  final VoidCallback? onAddSite;

  static const String _addActionId = '__add_site__';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final isLocal = activeServerId == kLocalServerId;
    final activeServer = servers
        .where((s) => s.id == activeServerId)
        .firstOrNull;
    final label = isLocal
        ? (strings.localStorage)
        : (activeServer?.name ??
              (servers.isEmpty ? strings.addSite : strings.sitesTooltip));
    final leadingIcon = isLocal
        ? Icons.storage_rounded
        : activeServer == null
        ? Icons.add_circle_outline_rounded
        : switch (activeServer.serverType) {
            ServerType.openList => Icons.cloud_outlined,
            ServerType.webDav => Icons.dns_outlined,
          };

    final radius = pillStyle ? 22.0 : AppTheme.radiusMd;

    return Semantics(
      button: true,
      label: strings.sitesTooltip,
      value: isReadOnly ? '$label, ${strings.readOnly}' : label,
      child: Builder(
        builder: (btnCtx) => Material(
          color: pillStyle
              ? scheme.primary.withValues(alpha: 0.11)
              : AppTheme.panelSurface(context).withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(radius),
          child: InkWell(
            borderRadius: BorderRadius.circular(radius),
            onTap: () => unawaited(
              _openMenu(
                context: context,
                buttonContext: btnCtx,
                ref: ref,
                servers: servers,
              ),
            ),
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 9 : 12,
                vertical: compact ? 5 : 7,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color: pillStyle
                      ? scheme.primary.withValues(alpha: 0.24)
                      : AppTheme.hairline(context),
                ),
              ),
              child: LayoutBuilder(
                builder: (context, selectorConstraints) {
                  final showInlineReadOnly =
                      isReadOnly && selectorConstraints.maxWidth >= 170;
                  return Row(
                    mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      Icon(
                        leadingIcon,
                        size: compact ? 15 : 17,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        fit: expand ? FlexFit.tight : FlexFit.loose,
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              (pillStyle
                                      ? theme.textTheme.titleSmall
                                      : theme.textTheme.labelMedium)
                                  ?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                        ),
                      ),
                      if (showInlineReadOnly) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.secondaryContainer.withValues(
                              alpha: 0.85,
                            ),
                            borderRadius: BorderRadius.circular(
                              AppTheme.radiusSm,
                            ),
                          ),
                          child: Text(
                            strings.readOnly,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSecondaryContainer,
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 3),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: scheme.primary,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openMenu({
    required BuildContext context,
    required BuildContext buttonContext,
    required WidgetRef ref,
    required List<ServerConfig> servers,
  }) async {
    final strings = ref.read(appLocalizationsProvider);
    final renderObject = buttonContext.findRenderObject();
    final box = renderObject is RenderBox ? renderObject : null;
    final anchor = box != null
        ? box.localToGlobal(Offset(0, box.size.height + 6))
        : const Offset(14, 62);

    final entries = <OrbisMenuEntry>[
      OrbisMenuHeader(strings.cloudSites),
      if (servers.isEmpty)
        OrbisMenuAction(
          OrbisMenuItem(
            id: _addActionId,
            label: strings.noSitesYetAddSite,
            icon: Icons.add_circle_outline_rounded,
          ),
        )
      else
        for (final s in servers)
          OrbisMenuAction(
            OrbisMenuItem(
              id: s.id,
              label: s.name,
              subtitle: _siteSubtitle(ref, s, strings),
              icon: s.serverType == ServerType.openList
                  ? Icons.cloud_outlined
                  : Icons.dns_outlined,
              checked: s.id == activeServerId,
            ),
          ),
      const OrbisMenuDivider(),
      OrbisMenuHeader(strings.thisDevice),
      OrbisMenuAction(
        OrbisMenuItem(
          id: kLocalServerId,
          label: strings.localStorage,
          subtitle: strings.browseLocalDrivesFolders,
          icon: Icons.storage_rounded,
          checked: activeServerId == kLocalServerId,
        ),
      ),
      if (onAddSite != null) ...[
        const OrbisMenuDivider(),
        OrbisMenuAction(
          OrbisMenuItem(
            id: _addActionId,
            label: strings.addSite,
            icon: Icons.add_rounded,
          ),
        ),
      ],
    ];

    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      entries: entries,
      minWidth: 236,
      maxWidth: 312,
    );
    if (picked == null) return;
    if (picked == _addActionId) {
      onAddSite?.call();
    } else {
      onSelectServer(picked);
    }
  }

  static String _siteSubtitle(
    WidgetRef ref,
    ServerConfig s,
    AppLocalizations l10n,
  ) {
    final proto = s.serverType == ServerType.openList ? 'OpenList' : 'WebDAV';
    final perms = ref.read(serverPermissionsProvider(s.id)).value;
    if (perms != null && perms.isReadOnly) {
      return '$proto · ${l10n.readOnly}';
    }
    return proto;
  }
}

/// Unified Orbis 2B frosted-glass modal shell replacing opaque stock `AlertDialog`
/// for rich pickers and dialogs. Automatically disables `BackdropFilter` on
/// Android TV to maintain locked 60fps on low-end ARM TV GPUs.
class OrbisFrostedDialog extends ConsumerWidget {
  /// Creates a frosted dialog.
  const OrbisFrostedDialog({
    required this.child,
    this.maxWidth = 680,
    this.maxHeight = 560,
    this.padding = const EdgeInsets.all(20),
    this.enableBlur,
    super.key,
  });

  final Widget child;
  final double maxWidth;
  final double maxHeight;
  final EdgeInsetsGeometry padding;

  /// Optional explicit blur override (`null` = enabled on Desktop/Mobile, off on TV).
  final bool? enableBlur;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screen = MediaQuery.sizeOf(context);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final blur = enableBlur ?? !isTv;
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth < screen.width - 32 ? maxWidth : screen.width - 32,
          maxHeight: maxHeight < screen.height - 48
              ? maxHeight
              : screen.height - 48,
        ),
        child: AppTheme.frostedPanel(
          context,
          borderRadius: AppTheme.radiusXl,
          blurSigma: 22,
          elevated: true,
          enableBlur: blur,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}
