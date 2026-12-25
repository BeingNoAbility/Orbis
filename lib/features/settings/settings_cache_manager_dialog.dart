import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/media/tv_poster_cache.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Shared unified cache directory selector & granular cache manager (Desktop + Mobile).
class TempCacheDirSettingsTile extends ConsumerWidget {
  /// Creates the tile.
  const TempCacheDirSettingsTile({super.key});

  Future<void> _pickCacheDir(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations strings,
    String currentPath,
  ) async {
    final outcome = await NativeFileBridge.pickDirectoryOutcome(
      title: strings.chooseAppCacheDirectory,
      initialDirectory: currentPath,
    );
    if (!context.mounted || outcome.status == NativePickerStatus.cancelled) {
      return;
    }
    var picked = outcome.singlePath;
    if (outcome.status == NativePickerStatus.unavailable) {
      picked = await showOrbisTextDialog(
        context: context,
        strings: strings,
        title: strings.setAppCacheDirectory,
        label: strings.localFolderPath,
        initial: currentPath,
      );
    }
    if (!context.mounted || picked == null || picked.trim().isEmpty) return;
    ref.read(appSettingsProvider.notifier).setTempCacheDir(picked);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tempCacheDir = ref.watch(
      appSettingsProvider.select((s) => s.tempCacheDir),
    );
    final strings = ref.watch(appLocalizationsProvider);
    final currentPath = NativeFileBridge.effectiveCacheDirPath(tempCacheDir);
    final platform = Theme.of(context).platform;
    final isMobileOs =
        !kIsWeb &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);

    List<Widget> buildActionButtons() => <Widget>[
      if (!isMobileOs) ...[
        TextButton(
          onPressed: () =>
              unawaited(_pickCacheDir(context, ref, strings, currentPath)),
          child: Text(strings.change),
        ),
        if (tempCacheDir.isNotEmpty)
          IconButton(
            tooltip: strings.resetToDefault,
            icon: const Icon(Icons.restore_rounded, size: 18),
            onPressed: () =>
                ref.read(appSettingsProvider.notifier).setTempCacheDir(''),
          ),
      ],
      FilledButton.tonalIcon(
        onPressed: () =>
            unawaited(showGranularCacheManagerDialog(context, ref)),
        icon: const Icon(Icons.cleaning_services_outlined, size: 16),
        label: Text(strings.manageCache),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 520;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              leading: const Icon(Icons.folder_special_outlined),
              title: Text(
                isMobileOs ? strings.appCacheTitle : strings.appCacheDirectory,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                isMobileOs
                    ? strings.appCacheMobileSubtitle
                    : strings.unifiedCacheForExternalApp(currentPath),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: isCompact
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: buildActionButtons(),
                    ),
            ),
            if (isCompact)
              Padding(
                padding: const EdgeInsets.fromLTRB(56, 0, 16, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: buildActionButtons(),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Opens a frosted granular Cache Manager dialog shared by Desktop, Mobile, and TV.
///
/// Allows inspecting live occupancy and selectively clearing:
/// - External-open & preview temp files
/// - SQLite directory listing cache (`dir_cache`)
/// - Image & cover thumbnail cache (RAM + disk `thumbnails/`)
/// - Remote archive & index cache (Rust `archive_cache`)
Future<void> showGranularCacheManagerDialog(
  BuildContext context, [
  WidgetRef? ref,
]) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => const _GranularCacheManagerDialog(),
  );
}

class _GranularCacheManagerDialog extends ConsumerStatefulWidget {
  const _GranularCacheManagerDialog();

  @override
  ConsumerState<_GranularCacheManagerDialog> createState() =>
      _GranularCacheManagerDialogState();
}

typedef _TvCacheRowSpec = (IconData, String, String, bool, VoidCallback);

class _GranularCacheManagerDialogState
    extends ConsumerState<_GranularCacheManagerDialog> {
  bool _loading = true;
  bool _clearing = false;
  CacheDiskUsage _disk = const CacheDiskUsage();
  CacheStats _coreStats = const CacheStats(
    dirCacheEntries: 0,
    dirCacheBytes: 0,
    archiveCacheEntries: 0,
  );
  int _ramImages = 0;
  int _ramCovers = 0;

  bool _selExternal = true;
  bool _selDirCache = true;
  bool _selArtwork = true;
  bool _selArchive = true;

  // Deterministic 10-foot TV focus graph (rows 0..3 + footer buttons).
  late final List<FocusNode> _tvRowNodes = List<FocusNode>.generate(
    4,
    (i) => FocusNode(debugLabel: 'tv-cache-row-$i'),
    growable: false,
  );
  final FocusNode _tvClearAllNode = FocusNode(debugLabel: 'tv-cache-clear-all');
  final FocusNode _tvCancelNode = FocusNode(debugLabel: 'tv-cache-cancel');
  final FocusNode _tvClearSelNode = FocusNode(debugLabel: 'tv-cache-clear-sel');
  bool _tvInitialFocused = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshStats());
  }

  @override
  void dispose() {
    for (final node in _tvRowNodes) {
      node.dispose();
    }
    _tvClearAllNode.dispose();
    _tvCancelNode.dispose();
    _tvClearSelNode.dispose();
    super.dispose();
  }

  Future<void> _refreshStats() async {
    setState(() => _loading = true);
    final customDir = ref.read(appSettingsProvider).tempCacheDir;
    final repo = ref.read(coreRepositoryProvider);
    var disk = const CacheDiskUsage();
    var stats = const CacheStats(
      dirCacheEntries: 0,
      dirCacheBytes: 0,
      archiveCacheEntries: 0,
    );
    try {
      disk = await ref
          .read(cacheDirectoryOpsProvider)
          .measureDiskUsage(customDir);
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('Cache disk usage measurement failed: $error');
      }
    }
    try {
      stats = await repo.getCacheStats();
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('Core cache stats query failed: $error');
      }
    }
    final imgCache = PaintingBinding.instance.imageCache;
    if (!mounted) return;
    setState(() {
      _disk = disk;
      _coreStats = stats;
      _ramImages = imgCache.currentSize;
      _ramCovers = folderCoverCacheCount;
      _loading = false;
    });
    if (!_tvInitialFocused) {
      _tvInitialFocused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tvRowNodes.first.context != null) {
          TvLinearFocusHelper.focusAndReveal(_tvRowNodes.first);
        }
      });
    }
  }

  Future<void> _runClear({
    required bool clearExternal,
    required bool clearDir,
    required bool clearArtwork,
    required bool clearArchive,
  }) async {
    if (_clearing) return;
    setState(() => _clearing = true);
    final customDir = ref.read(appSettingsProvider).tempCacheDir;
    final repo = ref.read(coreRepositoryProvider);
    final strings = ref.read(appLocalizationsProvider);
    final clearedParts = <String>[];

    if (clearExternal) {
      final count = await ref
          .read(cacheDirectoryOpsProvider)
          .clearExternalOpen(customDir);
      clearedParts.add(strings.stagedFiles(count));
    }
    if (clearDir) {
      try {
        final count = await repo.clearDirCache();
        clearedParts.add(strings.dirCaches(count));
      } on Object catch (error) {
        if (kDebugMode) {
          debugPrint('Clear directory cache failed: $error');
        }
      }
    }
    if (clearArtwork) {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      ref.read(artworkCacheEpochProvider.notifier).invalidate();
      await ref.read(cacheDirectoryOpsProvider).clearThumbnails(customDir);
      ref.read(tvPosterCacheEpochProvider.notifier).bump();
      clearedParts.add(strings.artworkCache);
    }
    if (clearArchive) {
      try {
        final count = await repo.clearArchiveCache();
        clearedParts.add(strings.archiveIndexes(count));
      } on Object catch (error) {
        if (kDebugMode) {
          debugPrint('Clear archive cache failed: $error');
        }
      }
    }

    await _refreshStats();
    if (!mounted) return;
    setState(() => _clearing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(strings.cleared(clearedParts.join(' · ')))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appLocalizationsProvider);
    final isTv =
        const bool.fromEnvironment('ORBIS_FORCE_TV') ||
        ref.watch(nativeAndroidTvProvider);
    final imgCacheBytes = PaintingBinding.instance.imageCache.currentSizeBytes;
    final hasAnySelected =
        _selExternal || _selDirCache || _selArtwork || _selArchive;

    if (isTv) {
      return _buildTvDialog(
        context,
        strings: strings,
        imgCacheBytes: imgCacheBytes,
        hasAnySelected: hasAnySelected,
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return OrbisFrostedDialog(
      maxWidth: 520,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildDesktopHeader(context, theme, scheme, strings),
          const SizedBox(height: 14),
          Flexible(child: _buildCategoryList(strings, imgCacheBytes)),
          const SizedBox(height: 16),
          _buildDesktopFooter(context, strings, hasAnySelected),
        ],
      ),
    );
  }

  Widget _buildDesktopHeader(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations strings,
  ) {
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          ),
          child: Icon(
            Icons.cleaning_services_outlined,
            size: 19,
            color: scheme.primary,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.manageAppCache,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                strings.chooseCacheTypesToClear,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: strings.close,
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded, size: 18),
        ),
      ],
    );
  }

  Widget _buildCategoryList(AppLocalizations strings, int imgCacheBytes) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CacheCategoryCheckTile(
            icon: Icons.open_in_new_rounded,
            title: strings.externalOpenPreviewStaging,
            subtitle: strings.filesSummaryCount(
              _disk.externalFiles,
              formatFileSize(_disk.externalBytes),
            ),
            value: _selExternal,
            onChanged: (v) => setState(() => _selExternal = v),
          ),
          const SizedBox(height: 6),
          _CacheCategoryCheckTile(
            icon: Icons.folder_copy_outlined,
            title: strings.directoryListingCache,
            subtitle: strings.cachedDirs(
              _coreStats.dirCacheEntries,
              formatFileSize(_coreStats.dirCacheBytes),
            ),
            value: _selDirCache,
            onChanged: (v) => setState(() => _selDirCache = v),
          ),
          const SizedBox(height: 6),
          _CacheCategoryCheckTile(
            icon: Icons.image_outlined,
            title: strings.imageCoverThumbnailCache,
            subtitle: strings.ramImgsCoversDisk(
              _ramImages,
              formatFileSize(imgCacheBytes),
              _ramCovers,
              formatFileSize(_disk.thumbnailBytes),
            ),
            value: _selArtwork,
            onChanged: (v) => setState(() => _selArtwork = v),
          ),
          const SizedBox(height: 6),
          _CacheCategoryCheckTile(
            icon: Icons.archive_outlined,
            title: strings.archiveIndexCache,
            subtitle: strings.parsedArchiveCentralDirectories(
              _coreStats.archiveCacheEntries,
            ),
            value: _selArchive,
            onChanged: (v) => setState(() => _selArchive = v),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopFooter(
    BuildContext context,
    AppLocalizations strings,
    bool hasAnySelected,
  ) {
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        TextButton(
          onPressed: (_clearing || _loading)
              ? null
              : () => unawaited(
                  _runClear(
                    clearExternal: true,
                    clearDir: true,
                    clearArtwork: true,
                    clearArchive: true,
                  ),
                ),
          child: Text(strings.clearAll),
        ),
        TextButton(
          onPressed: _clearing ? null : () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: (_clearing || _loading || !hasAnySelected)
              ? null
              : () => unawaited(
                  _runClear(
                    clearExternal: _selExternal,
                    clearDir: _selDirCache,
                    clearArtwork: _selArtwork,
                    clearArchive: _selArchive,
                  ),
                ),
          child: Text(_clearing ? strings.clearing : strings.clearSelected),
        ),
      ],
    );
  }

  List<_TvCacheRowSpec> _buildTvRowSpecs(
    AppLocalizations strings,
    int imgCacheBytes,
  ) {
    return <_TvCacheRowSpec>[
      (
        Icons.open_in_new_rounded,
        strings.externalOpenPreviewStaging,
        strings.filesSummaryCount(
          _disk.externalFiles,
          formatFileSize(_disk.externalBytes),
        ),
        _selExternal,
        () => setState(() => _selExternal = !_selExternal),
      ),
      (
        Icons.folder_copy_outlined,
        strings.directoryListingCache,
        strings.cachedDirs(
          _coreStats.dirCacheEntries,
          formatFileSize(_coreStats.dirCacheBytes),
        ),
        _selDirCache,
        () => setState(() => _selDirCache = !_selDirCache),
      ),
      (
        Icons.image_outlined,
        strings.imageCoverThumbnailCache,
        strings.ramImgsCoversDisk(
          _ramImages,
          formatFileSize(imgCacheBytes),
          _ramCovers,
          formatFileSize(_disk.thumbnailBytes),
        ),
        _selArtwork,
        () => setState(() => _selArtwork = !_selArtwork),
      ),
      (
        Icons.archive_outlined,
        strings.archiveIndexCache,
        strings.parsedArchiveCentralDirectories(_coreStats.archiveCacheEntries),
        _selArchive,
        () => setState(() => _selArchive = !_selArchive),
      ),
    ];
  }

  Widget _buildTvDialog(
    BuildContext context, {
    required AppLocalizations strings,
    required int imgCacheBytes,
    required bool hasAnySelected,
  }) {
    final darkTheme = AppTheme.dark();
    final rows = _buildTvRowSpecs(strings, imgCacheBytes);
    final canClearSelected = !_clearing && !_loading && hasAnySelected;
    final footerNodes = <FocusNode>[
      if (!_clearing && !_loading) _tvClearAllNode,
      if (!_clearing) _tvCancelNode,
      if (canClearSelected) _tvClearSelNode,
    ];

    void focusFooter(int preferredIndex) {
      if (footerNodes.isEmpty) return;
      final idx = preferredIndex.clamp(0, footerNodes.length - 1);
      TvLinearFocusHelper.focusAndReveal(footerNodes[idx]);
    }

    return Theme(
      data: darkTheme,
      child: Dialog(
        backgroundColor: TvPalette.dialogSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 500),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildTvHeader(strings),
                const SizedBox(height: 14),
                Flexible(
                  child: _loading
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 32),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < rows.length; i++) ...[
                                if (i > 0) const SizedBox(height: 8),
                                _buildTvRow(
                                  index: i,
                                  spec: rows[i],
                                  totalCount: rows.length,
                                  onMoveToFooter: () =>
                                      focusFooter(footerNodes.length - 1),
                                ),
                              ],
                            ],
                          ),
                        ),
                ),
                const SizedBox(height: 14),
                Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
                const SizedBox(height: 12),
                _buildTvFooter(
                  context,
                  strings: strings,
                  darkScheme: darkTheme.colorScheme,
                  footerNodes: footerNodes,
                  canClearSelected: canClearSelected,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTvHeader(AppLocalizations strings) {
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: AppTheme.focusRing.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.cleaning_services_outlined,
            size: 20,
            color: AppTheme.focusRing,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.manageAppCache,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                strings.chooseCacheTypesToClear,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: CinemaPalette.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTvRow({
    required int index,
    required _TvCacheRowSpec spec,
    required int totalCount,
    required VoidCallback onMoveToFooter,
  }) {
    return TvFocusableSurface(
      focusNode: _tvRowNodes[index],
      autofocus: index == 0,
      checked: spec.$4,
      borderRadius: 14,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      backgroundColor: TvPalette.fieldSurface,
      focusedBackgroundColor: TvPalette.fieldFocusedSurface,
      borderColor: spec.$4
          ? AppTheme.focusRing.withValues(alpha: 0.35)
          : Colors.white.withValues(alpha: 0.14),
      focusedBorderColor: Colors.white,
      focusedGlow: true,
      clampLeft: true,
      clampRight: true,
      clampUp: index == 0,
      onMoveUp: index > 0
          ? () => TvLinearFocusHelper.focusAndReveal(_tvRowNodes[index - 1])
          : null,
      onMoveDown: () {
        if (index < totalCount - 1) {
          TvLinearFocusHelper.focusAndReveal(_tvRowNodes[index + 1]);
        } else {
          onMoveToFooter();
        }
      },
      onPressed: spec.$5,
      builder: (context, focused) => Row(
        children: [
          Icon(
            spec.$1,
            size: 20,
            color: focused ? Colors.white : AppTheme.focusRing,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  spec.$2,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  spec.$3,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: focused
                        ? TvPalette.textSecondary
                        : TvPalette.textMuted,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Icon(
            spec.$4
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded,
            size: 24,
            color: spec.$4
                ? AppTheme.focusRing
                : Colors.white.withValues(alpha: 0.38),
          ),
        ],
      ),
    );
  }

  Widget _buildTvFooter(
    BuildContext context, {
    required AppLocalizations strings,
    required ColorScheme darkScheme,
    required List<FocusNode> footerNodes,
    required bool canClearSelected,
  }) {
    return Row(
      children: [
        Flexible(
          child: _buildTvClearAllButton(
            strings: strings,
            darkScheme: darkScheme,
            footerNodes: footerNodes,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 2,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Flexible(
                child: _buildTvCancelButton(
                  context,
                  strings: strings,
                  footerNodes: footerNodes,
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                flex: 2,
                child: _buildTvClearSelectedButton(
                  strings: strings,
                  footerNodes: footerNodes,
                  canClearSelected: canClearSelected,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTvClearAllButton({
    required AppLocalizations strings,
    required ColorScheme darkScheme,
    required List<FocusNode> footerNodes,
  }) {
    return TvFocusableSurface(
      focusNode: _tvClearAllNode,
      enabled: !_clearing && !_loading,
      height: 44,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: darkScheme.error.withValues(alpha: 0.25),
      focusedBackgroundColor: darkScheme.error,
      borderColor: OrbisPalettes.dangerDark.withValues(alpha: 0.45),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: _tvClearAllNode,
        nodes: footerNodes,
        onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_tvRowNodes.last),
        clampHorizontal: true,
        clampUp: true,
        clampDown: true,
      ),
      onPressed: (_clearing || _loading)
          ? null
          : () => unawaited(
              _runClear(
                clearExternal: true,
                clearDir: true,
                clearArtwork: true,
                clearArchive: true,
              ),
            ),
      builder: (context, focused) => Center(
        widthFactor: 1.0,
        child: Text(
          strings.clearAll,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: focused ? Colors.white : OrbisPalettes.dangerDark,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildTvCancelButton(
    BuildContext context, {
    required AppLocalizations strings,
    required List<FocusNode> footerNodes,
  }) {
    return TvFocusableSurface(
      focusNode: _tvCancelNode,
      enabled: !_clearing,
      height: 44,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      backgroundColor: Colors.white.withValues(alpha: 0.08),
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
      borderColor: Colors.white.withValues(alpha: 0.16),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: _tvCancelNode,
        nodes: footerNodes,
        onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_tvRowNodes.last),
        clampHorizontal: true,
        clampUp: true,
        clampDown: true,
      ),
      onPressed: _clearing ? null : () => Navigator.of(context).pop(),
      builder: (context, focused) => Center(
        widthFactor: 1.0,
        child: Text(
          strings.cancel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildTvClearSelectedButton({
    required AppLocalizations strings,
    required List<FocusNode> footerNodes,
    required bool canClearSelected,
  }) {
    return TvFocusableSurface(
      focusNode: _tvClearSelNode,
      enabled: canClearSelected,
      height: 44,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      backgroundColor: AppTheme.focusRing.withValues(alpha: 0.22),
      focusedBackgroundColor: AppTheme.focusRing,
      borderColor: AppTheme.focusRing.withValues(alpha: 0.55),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: _tvClearSelNode,
        nodes: footerNodes,
        onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_tvRowNodes.last),
        clampHorizontal: true,
        clampUp: true,
        clampDown: true,
      ),
      onPressed: canClearSelected
          ? () => unawaited(
              _runClear(
                clearExternal: _selExternal,
                clearDir: _selDirCache,
                clearArtwork: _selArtwork,
                clearArchive: _selArchive,
              ),
            )
          : null,
      builder: (context, focused) => Center(
        widthFactor: 1.0,
        child: Text(
          _clearing ? strings.clearing : strings.clearSelected,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: !canClearSelected
                ? Colors.white.withValues(alpha: 0.38)
                : focused
                ? TvPalette.canvas
                : Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _CacheCategoryCheckTile extends StatelessWidget {
  const _CacheCategoryCheckTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MergeSemantics(
      child: Semantics(
        checked: value,
        button: true,
        child: Material(
          color: AppTheme.panelSurface(context).withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(AppTheme.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusMd),
            onTap: () => onChanged(!value),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                border: Border.all(
                  color: value
                      ? scheme.primary.withValues(alpha: 0.35)
                      : AppTheme.hairline(context),
                ),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 18, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ExcludeFocus(
                    child: ExcludeSemantics(
                      child: Checkbox(
                        value: value,
                        onChanged: (v) => onChanged(v ?? false),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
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
