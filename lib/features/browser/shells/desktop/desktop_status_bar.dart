import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Bottom status bar displaying item count, selection bytes, SWR cache badge,
/// clickable active transfer counter, and frosted global speed limit menu.
class DesktopStatusBar extends ConsumerWidget {
  /// Creates the status bar.
  const DesktopStatusBar({
    required this.state,
    required this.selected,
    required this.speedLimitBps,
    required this.onSelectSpeedLimit,
    this.onOpenTransfers,
    this.customSummary,
    super.key,
  });

  /// Current directory state.
  final BrowserState state;

  /// Currently selected entries.
  final List<FileEntry> selected;

  /// Active global speed limit in bytes/sec (`0` = unlimited).
  final int speedLimitBps;

  /// Called when user selects a preset (`>= 0`) or custom speed (`-1`).
  final ValueChanged<int> onSelectSpeedLimit;

  /// Called when user clicks the active transfers status pill.
  final VoidCallback? onOpenTransfers;

  /// Optional override summary shown in non-file views (Hub / Favorites / History).
  final String? customSummary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final runningCount = ref.watch(runningTransferCountProvider);
    final totalBytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );
    final strings = ref.watch(appLocalizationsProvider);
    final speedLabel = speedLimitBps <= 0
        ? strings.speedUnlimited
        : strings.capS(formatFileSize(speedLimitBps));

    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      color: AppTheme.chromeSurface(context),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showCacheBadge = state.fromCache && constraints.maxWidth >= 380;
          final compactSpeed = constraints.maxWidth < 260;
          return Row(
            children: [
              Expanded(
                child: _buildSummaryRow(
                  theme: theme,
                  scheme: scheme,
                  strings: strings,
                  totalBytes: totalBytes,
                  showCacheBadge: showCacheBadge,
                ),
              ),
              const SizedBox(width: 8),
              if (runningCount > 0) ...[
                _buildActiveTransfersPill(
                  theme: theme,
                  scheme: scheme,
                  strings: strings,
                  runningCount: runningCount,
                ),
                const SizedBox(width: 8),
              ],
              _buildSpeedLimitControl(
                context: context,
                theme: theme,
                scheme: scheme,
                strings: strings,
                speedLabel: speedLabel,
                compactSpeed: compactSpeed,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSummaryRow({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required int totalBytes,
    required bool showCacheBadge,
  }) {
    return Row(
      children: [
        if (customSummary != null)
          Flexible(
            child: Text(
              customSummary!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          )
        else ...[
          Flexible(
            child: Text(
              state.total > state.entries.length
                  ? strings.loadedOf(state.entries.length, state.total)
                  : strings.items(state.entries.length),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (selected.isNotEmpty) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                strings.selectedItemsWithDetail(
                  selected.length,
                  totalBytes > 0 ? ' (${formatFileSize(totalBytes)})' : '',
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          if (showCacheBadge) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
                child: Text(
                  strings.swrCache,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildActiveTransfersPill({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required int runningCount,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      onTap: onOpenTransfers,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_vert_rounded, size: 14, color: scheme.secondary),
            const SizedBox(width: 4),
            Text(
              strings.active(runningCount),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.secondary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeedLimitControl({
    required BuildContext context,
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations strings,
    required String speedLabel,
    required bool compactSpeed,
  }) {
    return Builder(
      builder: (btnCtx) => Tooltip(
        message: speedLabel,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          onTap: () => _openSpeedLimitMenu(context, btnCtx, strings),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.speed_outlined,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                if (!compactSpeed) ...[
                  const SizedBox(width: 4),
                  Text(
                    speedLabel,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openSpeedLimitMenu(
    BuildContext context,
    BuildContext btnCtx,
    AppLocalizations strings,
  ) async {
    final box = btnCtx.findRenderObject() as RenderBox?;
    final anchor = box != null
        ? box.localToGlobal(Offset(box.size.width, 0))
        : const Offset(300, 300);
    final picked = await showOrbisFrostedMenu(
      context: context,
      anchorPosition: anchor,
      alignRight: true,
      minWidth: 176,
      maxWidth: 220,
      entries: <OrbisMenuEntry>[
        OrbisMenuHeader(strings.transferSpeedCap),
        OrbisMenuAction(
          OrbisMenuItem(
            id: '0',
            label: strings.unlimited,
            checked: speedLimitBps <= 0,
          ),
        ),
        for (final mb in const <int>[1, 5, 10, 50])
          OrbisMenuAction(
            OrbisMenuItem(
              id: '${mb * 1024 * 1024}',
              label: '$mb MB/s',
              checked: speedLimitBps == mb * 1024 * 1024,
            ),
          ),
        const OrbisMenuDivider(),
        OrbisMenuAction(
          OrbisMenuItem(
            id: '-1',
            label: strings.customSpeed,
            icon: Icons.tune_rounded,
          ),
        ),
      ],
    );
    if (picked == null) return;
    final parsed = int.tryParse(picked);
    if (parsed != null) onSelectSpeedLimit(parsed);
  }
}
