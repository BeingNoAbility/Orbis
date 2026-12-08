import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/src/rust/models.dart';

/// User choice for a single filename collision during Copy / Move / Paste / Upload.
enum ConflictAction {
  /// Replace the existing destination file or folder.
  overwrite,

  /// Leave the existing destination untouched and skip this item.
  skip,

  /// Keep both by saving the incoming item under `suggestedRename`.
  keepBoth,
}

/// Decision returned by [showOrbisConflictDialog].
class ConflictDecision {
  /// Creates a decision.
  const ConflictDecision({required this.action, required this.applyToAll});

  /// Chosen resolution strategy.
  final ConflictAction action;

  /// When true, apply [action] to all remaining conflicts in this batch.
  final bool applyToAll;
}

/// Interactive frosted-glass dialog for resolving destination filename conflicts
/// across Local Storage, WebDAV, OpenList, and cross-site transfers.
///
/// Returns `null` if the user cancels the entire operation.
Future<ConflictDecision?> showOrbisConflictDialog({
  required BuildContext context,
  required AppStrings strings,
  required TransferConflictInfo conflict,
  required int currentIndex,
  required int totalConflicts,
}) {
  return showDialog<ConflictDecision>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: 0.46),
    builder: (_) => _OrbisConflictDialog(
      strings: strings,
      conflict: conflict,
      currentIndex: currentIndex,
      totalConflicts: totalConflicts,
    ),
  );
}

class _OrbisConflictDialog extends StatefulWidget {
  const _OrbisConflictDialog({
    required this.strings,
    required this.conflict,
    required this.currentIndex,
    required this.totalConflicts,
  });

  final AppStrings strings;
  final TransferConflictInfo conflict;
  final int currentIndex;
  final int totalConflicts;

  @override
  State<_OrbisConflictDialog> createState() => _OrbisConflictDialogState();
}

class _OrbisConflictDialogState extends State<_OrbisConflictDialog> {
  bool _applyToAll = false;

  String _formatMeta(bool isDir, int size, int modifiedAt) {
    final l10n = widget.strings.l10n;
    final sizeText = isDir ? l10n.folder : formatFileSize(size);
    if (modifiedAt <= 0) return sizeText;
    return '$sizeText · ${formatModifiedAt(modifiedAt)}';
  }

  void _choose(ConflictAction action) {
    Navigator.of(context)
        .pop(ConflictDecision(action: action, applyToAll: _applyToAll));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = widget.strings.l10n;
    final c = widget.conflict;
    final remaining = widget.totalConflicts - widget.currentIndex;
    final canOverwrite = !c.isSameLocation;

    Widget buildMetaCard({
      required String heading,
      required bool isDir,
      required int size,
      required int modifiedAt,
      required IconData icon,
      required Color accent,
    }) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppTheme.panelSurface(context).withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            border: Border.all(color: AppTheme.hairline(context)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 15, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      heading,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _formatMeta(isDir, size, modifiedAt),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return OrbisFrostedDialog(
      maxWidth: 540,
      maxHeight: 520,
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
            decoration: BoxDecoration(
              color: AppTheme.chromeSurface(
                context,
                lightAlpha: 0.62,
                darkAlpha: 0.58,
              ),
              border: Border(
                bottom: BorderSide(color: AppTheme.hairline(context)),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.file_copy_rounded,
                    size: 19,
                    color: scheme.onErrorContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.conflictDialogTitle(
                          widget.currentIndex,
                          widget.totalConflicts,
                        ),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        l10n.conflictExistsSubtitle(c.name),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: widget.strings.cancel,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, size: 19),
                ),
              ],
            ),
          ),

          // Body
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      buildMetaCard(
                        heading: l10n.conflictSourceLabel,
                        isDir: c.srcIsDir,
                        size: c.srcSize,
                        modifiedAt: c.srcModifiedAt,
                        icon: c.srcIsDir
                            ? Icons.folder_rounded
                            : Icons.insert_drive_file_outlined,
                        accent: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      buildMetaCard(
                        heading: l10n.conflictExistingLabel,
                        isDir: c.dstIsDir,
                        size: c.dstSize,
                        modifiedAt: c.dstModifiedAt,
                        icon: c.dstIsDir
                            ? Icons.folder_rounded
                            : Icons.insert_drive_file_outlined,
                        accent: scheme.secondary,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.drive_file_rename_outline_rounded,
                          size: 16,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.conflictKeepBothPreview(c.suggestedRename),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (c.isSameLocation) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.55,
                        ),
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.conflictSameLocationHint,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ] else if (c.dstIsDir) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 16,
                            color: scheme.onErrorContainer,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.conflictFolderOverwriteWarn,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onErrorContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (remaining > 0) ...[
                    const SizedBox(height: 10),
                    MergeSemantics(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                        onTap: () => setState(() => _applyToAll = !_applyToAll),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              ExcludeFocus(
                                child: Checkbox(
                                  value: _applyToAll,
                                  onChanged: (v) =>
                                      setState(() => _applyToAll = v ?? false),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  l10n.conflictApplyToRemaining(remaining),
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // Footer actions
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: BoxDecoration(
              color: AppTheme.chromeSurface(
                context,
                lightAlpha: 0.54,
                darkAlpha: 0.54,
              ),
              border: Border(
                top: BorderSide(color: AppTheme.hairline(context)),
              ),
            ),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(widget.strings.cancel),
                ),
                OutlinedButton(
                  onPressed: () => _choose(ConflictAction.skip),
                  child: Text(l10n.conflictSkip),
                ),
                FilledButton.tonal(
                  onPressed: () => _choose(ConflictAction.keepBoth),
                  child: Text(l10n.conflictKeepBoth),
                ),
                FilledButton(
                  style: c.dstIsDir && canOverwrite
                      ? FilledButton.styleFrom(
                          backgroundColor: scheme.error,
                          foregroundColor: scheme.onError,
                        )
                      : null,
                  onPressed: canOverwrite
                      ? () => _choose(ConflictAction.overwrite)
                      : null,
                  child: Text(
                    c.dstIsDir
                        ? l10n.conflictReplaceFolder
                        : l10n.conflictOverwrite,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
