import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Compact storage capacity indicator (rounded progress bar + localized byte summary)
/// shared by Mobile Files Home (Local Storage + Sites) and Desktop All Locations Hub.
///
/// Renders [SizedBox.shrink] cleanly when [space] is null or has `totalBytes <= 0`
/// so unsupported protocols / guest servers never display fake numbers or layout jumps.
class StorageCapacityBar extends ConsumerWidget {
  /// Creates a storage capacity bar.
  const StorageCapacityBar({
    required this.space,
    this.compact = false,
    super.key,
  });

  /// Storage capacity snapshot (`null` when unsupported or still loading).
  final StorageSpaceInfo? space;

  /// Slightly tighter vertical rhythm for dense cards.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = space;
    if (info == null || info.totalBytes <= 0) {
      return const SizedBox.shrink();
    }
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ratio = (info.usedBytes / info.totalBytes).clamp(0.0, 1.0);
    final barColor = ratio >= 0.95
        ? scheme.error
        : ratio >= 0.85
        ? (theme.brightness == Brightness.dark
              ? const Color(0xFFF59E0B)
              : const Color(0xFFD97706))
        : scheme.primary;
    final usedText = formatFileSize(info.usedBytes);
    final totalText = formatFileSize(info.totalBytes);
    final freeText = formatFileSize(info.freeBytes);
    final summary = info.isAggregated && info.mountCount > 1
        ? strings.l10n.storageUsageAggregated(
            usedText,
            totalText,
            info.mountCount,
          )
        : strings.l10n.storageUsageSummary(usedText, totalText, freeText);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: ratio,
            minHeight: compact ? 3.5 : 4.5,
            backgroundColor: theme.brightness == Brightness.dark
                ? scheme.outlineVariant.withValues(alpha: 0.45)
                : const Color(0xFF7B8794),
            valueColor: AlwaysStoppedAnimation<Color>(barColor),
          ),
        ),
        SizedBox(height: compact ? 4 : 5),
        Text(
          summary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontSize: compact ? 11 : 11.5,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
