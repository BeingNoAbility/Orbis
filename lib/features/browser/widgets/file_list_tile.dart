import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// Icon shown for a given [FileType].
IconData iconForFileType(FileType type) {
  return switch (type) {
    FileType.directory => Icons.folder_rounded,
    FileType.video => Icons.movie_outlined,
    FileType.audio => Icons.audiotrack_outlined,
    FileType.image => Icons.image_outlined,
    FileType.pdf => Icons.picture_as_pdf_outlined,
    FileType.epub => Icons.menu_book_outlined,
    FileType.archive => Icons.archive_outlined,
    FileType.text => Icons.description_outlined,
    FileType.other => Icons.insert_drive_file_outlined,
  };
}

/// Colour tint applied to the icon of a given [FileType].
Color colorForFileType(FileType type, ColorScheme scheme) {
  return switch (type) {
    FileType.directory => OrbisPalettes.warningAccent,
    FileType.video => OrbisPalettes.brandSeed,
    FileType.audio => OrbisPalettes.violetAccent,
    FileType.image => OrbisPalettes.tealAccent,
    FileType.pdf => scheme.error,
    FileType.epub => scheme.tertiary,
    FileType.archive => MicaPalette.lightOutline,
    FileType.text => scheme.primary,
    FileType.other => scheme.onSurfaceVariant,
  };
}

/// Formats a byte count the way a desktop file manager does.
String formatFileSize(int bytes) {
  if (bytes < 0) return '—';
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB', 'PB'];
  var value = bytes / 1024;
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex += 1;
  }
  final digits = value >= 100 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[unitIndex]}';
}

/// Formats a Unix-seconds timestamp as `yyyy-MM-dd HH:mm` with zero `DateFormat`
/// object allocations so 120fps scrollbar dragging stays completely jank-free.
String formatModifiedAt(int seconds) {
  if (seconds <= 0) return '—';
  final d = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  final y = d.year.toString().padLeft(4, '0');
  final mo = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  final h = d.hour.toString().padLeft(2, '0');
  final mi = d.minute.toString().padLeft(2, '0');
  return '$y-$mo-$day $h:$mi';
}

/// Tinted squircle icon badge used across list rows and cards.
class FileTypeBadge extends StatelessWidget {
  /// Creates the badge.
  const FileTypeBadge({required this.fileType, this.size = 32, super.key});

  /// File type determining icon & colour.
  final FileType fileType;

  /// Outer square dimension.
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = colorForFileType(fileType, Theme.of(context).colorScheme);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(size * 0.28),
        border: Border.all(color: color.withValues(alpha: 0.22), width: 0.8),
      ),
      child: Icon(iconForFileType(fileType), size: size * 0.56, color: color),
    );
  }
}

/// One row of the unified file list (supports both mobile ListTile layout and
/// Windows Explorer-aligned desktop tabular columns with customizable widths).
///
/// Implemented as a pure [StatelessWidget] (no per-row Riverpod subscriptions)
/// so fast scrollbar dragging across thousands of entries stays 120fps smooth.
class FileListTile extends StatelessWidget {
  /// Creates the tile.
  const FileListTile({
    required this.entry,
    this.strings,
    this.onTap,
    this.onActivate,
    this.onMorePressed,
    this.trailing,
    this.selected = false,
    this.focused = false,
    this.canRequestFocus = true,
    this.tabular = false,
    this.touchFriendly = false,
    this.sizeColumnWidth = 108,
    this.modifiedColumnWidth = 172,
    super.key,
  });

  /// Entry to render.
  final FileEntry entry;

  /// Optional pre-resolved localized strings (passed by parent to avoid per-row watches).
  final AppLocalizations? strings;

  /// Invoked on tap (select or enter directory/preview).
  final VoidCallback? onTap;

  /// Invoked on keyboard Enter when the row body itself (not the trailing `⋮` button) is focused.
  final VoidCallback? onActivate;

  /// Invoked with anchor position when the trailing `⋮` button is pressed (opens Option A frosted menu).
  final ValueChanged<Offset>? onMorePressed;

  /// Replaces the default trailing menu.
  final Widget? trailing;

  /// Whether the row is highlighted.
  final bool selected;

  /// Whether this row holds the active virtual keyboard cursor inside a
  /// Composite Listbox viewport (renders a WCAG AA focus outline).
  final bool focused;

  /// When false (used inside Desktop Composite Listbox), excludes individual
  /// row controls from Tab traversal so Tab never gets trapped across 200+ rows.
  final bool canRequestFocus;

  /// When true, renders Name / Size / Modified aligned under desktop column headers.
  final bool tabular;

  /// Relaxes row height to 50dp for wide touch-primary Android/iOS tablets.
  final bool touchFriendly;

  /// Width (px) of the Size column in tabular Desktop mode.
  final double sizeColumnWidth;

  /// Width (px) of the Modified column in tabular Desktop mode.
  final double modifiedColumnWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final effectiveStrings = strings ?? l10nForLocale(const Locale('en'));
    final menu = _buildTrailing(context, effectiveStrings);
    if (tabular) {
      return _buildTabularRow(context, theme, scheme, menu);
    }
    return _buildMobileTile(context, theme, scheme, effectiveStrings, menu);
  }

  Widget _buildTabularRow(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    Widget? menu,
  ) {
    final rowBody = _buildTabularRowBody(theme, scheme);
    final trailingMenu = SizedBox(
      width: 40,
      child: Align(
        alignment: Alignment.centerRight,
        child: menu == null
            ? const SizedBox.shrink()
            : canRequestFocus
            ? menu
            : FocusTraversalGroup(
                descendantsAreTraversable: false,
                child: menu,
              ),
      ),
    );
    final activatable = onActivate == null
        ? rowBody
        : CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.enter): onActivate!,
              const SingleActivator(LogicalKeyboardKey.numpadEnter):
                  onActivate!,
            },
            child: rowBody,
          );
    return Semantics(
      selected: selected,
      focused: focused ? true : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : focused
              ? theme.focusColor
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: Container(
            height: touchFriendly ? 50 : AppTheme.desktopRowHeight,
            padding: const EdgeInsets.only(right: 10),
            decoration: focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    border: Border.all(
                      color: AppTheme.focusBorder(context),
                      width: 2,
                    ),
                  )
                : selected
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.32),
                    ),
                  )
                : null,
            child: Row(
              children: [
                Expanded(
                  child: canRequestFocus
                      ? activatable
                      : FocusTraversalGroup(
                          descendantsAreTraversable: false,
                          child: activatable,
                        ),
                ),
                trailingMenu,
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabularRowBody(ThemeData theme, ColorScheme scheme) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      hoverColor: scheme.primary.withValues(alpha: 0.06),
      child: Padding(
        padding: const EdgeInsets.only(left: 10),
        child: Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  FileTypeBadge(fileType: entry.fileType, size: 30),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: entry.isDir
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: sizeColumnWidth,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  entry.isDir ? '—' : formatFileSize(entry.size),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            SizedBox(
              width: modifiedColumnWidth,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  formatModifiedAt(entry.modifiedAt),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileTile(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations effectiveStrings,
    Widget? menu,
  ) {
    return Semantics(
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : AppTheme.panelSurface(context).withValues(alpha: 0.58),
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: ListTile(
            onTap: onTap,
            selected: selected,
            dense: false,
            minVerticalPadding: 10,
            contentPadding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              side: BorderSide(
                color: selected
                    ? scheme.primary.withValues(alpha: 0.38)
                    : scheme.outlineVariant.withValues(alpha: 0.25),
              ),
            ),
            leading: FileTypeBadge(fileType: entry.fileType, size: 42),
            title: Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: entry.isDir ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                entry.isDir
                    ? '${effectiveStrings.folder}  ·  ${formatModifiedAt(entry.modifiedAt)}'
                    : '${formatFileSize(entry.size)}  ·  ${formatModifiedAt(entry.modifiedAt)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            trailing: menu,
          ),
        ),
      ),
    );
  }

  Widget? _buildTrailing(
    BuildContext context,
    AppLocalizations effectiveStrings,
  ) {
    if (trailing != null) return trailing;
    if (onMorePressed != null) {
      return Builder(
        builder: (btnCtx) => IconButton(
          tooltip: effectiveStrings.actions,
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          onPressed: () {
            final renderObject = btnCtx.findRenderObject();
            final box = renderObject is RenderBox ? renderObject : null;
            final anchor = box != null
                ? box.localToGlobal(Offset(box.size.width, box.size.height))
                : Offset.zero;
            onMorePressed!(anchor);
          },
          icon: const Icon(Icons.more_vert_rounded),
        ),
      );
    }
    return null;
  }
}
