import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_chrome_widgets.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_controls.dart';
import 'package:orbis/features/browser/widgets/orbis_frosted_menu.dart';
import 'package:orbis/src/rust/models.dart';

/// Optional second file pane for Desktop Split View, allowing side-by-side
/// Local ↔ Cloud or Site A ↔ Site B browsing and one-click cross-pane transfers.
class DesktopSecondaryPane extends ConsumerStatefulWidget {
  /// Creates the secondary pane.
  const DesktopSecondaryPane({
    required this.primaryServerId,
    required this.primaryPath,
    required this.onLocationChanged,
    required this.onTransferToPrimary,
    required this.onClose,
    this.showHiddenFiles = false,
    super.key,
  });

  /// Primary (left) pane active server ID.
  final String? primaryServerId;

  /// Primary (left) pane active path.
  final String primaryPath;

  /// Mirrors the primary pane's dotfile visibility toggle for local folders.
  final bool showHiddenFiles;

  /// Notifies parent when the right pane changes `(serverId, path)`.
  final void Function(String serverId, String path) onLocationChanged;

  /// Initiates a Copy or Move from the right pane into the primary left pane.
  final Future<void> Function({
    required String srcServerId,
    required String srcDir,
    required List<String> names,
    required bool isMove,
  })
  onTransferToPrimary;

  /// Closes Split View.
  final VoidCallback onClose;

  @override
  ConsumerState<DesktopSecondaryPane> createState() =>
      _DesktopSecondaryPaneState();
}

class _DesktopSecondaryPaneState extends ConsumerState<DesktopSecondaryPane> {
  final ScrollController _scrollController = ScrollController();
  static const int _pageSize = 200;
  String _serverId = kLocalServerId;
  String _path = '/';
  List<FileEntry> _entries = const <FileEntry>[];
  final Set<String> _selectedNames = <String>{};
  SortField _sortField = SortField.name;
  bool _ascending = true;
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  int _loadGeneration = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    final visibleRoots = ref.read(visibleLocalRootsProvider);
    final roots = visibleRoots.isNotEmpty
        ? visibleRoots.map((e) => e.root).toList(growable: false)
        : ref.read(localRootsProvider);
    final servers =
        ref.read(serverListProvider).value ?? const <ServerConfig>[];
    if (widget.primaryServerId == kLocalServerId && servers.isNotEmpty) {
      _serverId = servers.first.id;
      _path = '/';
    } else {
      _serverId = kLocalServerId;
      _path = roots.isNotEmpty ? roots.first.path : '/';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onLocationChanged(_serverId, _path);
    });
    _load();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  String get _sortKey => switch (_sortField) {
    SortField.name => 'name',
    SortField.size => 'size',
    SortField.modifiedAt => 'modified_at',
  };

  Future<void> _load({bool refresh = false}) async {
    final gen = ++_loadGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _hasMore = false;
      _page = 1;
      _error = null;
      _selectedNames.clear();
    });
    try {
      final page = await ref
          .read(coreRepositoryProvider)
          .listDirectory(
            serverId: _serverId,
            path: _path,
            page: 1,
            perPage: _pageSize,
            refresh: refresh,
          );
      if (!mounted || gen != _loadGeneration) return;
      final sorted = await ref
          .read(coreRepositoryProvider)
          .sortFileEntriesAsync(
            entries: page.entries,
            sortBy: _sortKey,
            ascending: _ascending,
            locale: ref.read(sortLocaleProvider),
          );
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _entries = sorted;
        _path = page.path;
        _page = page.page;
        _hasMore = page.hasMore;
        _loading = false;
      });
      widget.onLocationChanged(_serverId, _path);
    } catch (err) {
      if (!mounted || gen != _loadGeneration) return;
      final strings = ref.read(appStringsProvider);
      setState(() {
        _error = formatCoreError(err, strings);
        _entries = const <FileEntry>[];
        _hasMore = false;
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final gen = _loadGeneration;
    final nextPage = _page + 1;
    setState(() => _loadingMore = true);
    try {
      final page = await ref
          .read(coreRepositoryProvider)
          .listDirectory(
            serverId: _serverId,
            path: _path,
            page: nextPage,
            perPage: _pageSize,
            refresh: false,
          );
      if (!mounted || gen != _loadGeneration) return;
      final seen = <String>{for (final e in _entries) e.path};
      final merged = <FileEntry>[
        ..._entries,
        for (final e in page.entries)
          if (seen.add(e.path)) e,
      ];
      final sorted = await ref
          .read(coreRepositoryProvider)
          .sortFileEntriesAsync(
            entries: merged,
            sortBy: _sortKey,
            ascending: _ascending,
            locale: ref.read(sortLocaleProvider),
          );
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _entries = sorted;
        _page = page.page;
        _hasMore = page.hasMore && page.entries.isNotEmpty;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || gen != _loadGeneration) return;
      setState(() => _loadingMore = false);
    }
  }

  Future<void> _applySort(SortField field) async {
    final nextAsc = _sortField == field ? !_ascending : true;
    final gen = _loadGeneration;
    setState(() {
      _sortField = field;
      _ascending = nextAsc;
    });
    final sorted = await ref
        .read(coreRepositoryProvider)
        .sortFileEntriesAsync(
          entries: _entries,
          sortBy: _sortKey,
          ascending: nextAsc,
          locale: ref.read(sortLocaleProvider),
        );
    if (!mounted || gen != _loadGeneration) return;
    setState(() => _entries = sorted);
  }

  void _goUp() {
    if (_path == '/') return;
    final parts = _path
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    _path = parts.length <= 1
        ? '/'
        : '/${parts.sublist(0, parts.length - 1).join('/')}';
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final visibleRoots = ref.watch(visibleLocalRootsProvider);
    final roots = visibleRoots.isNotEmpty
        ? visibleRoots.map((e) => e.root).toList(growable: false)
        : ref.watch(localRootsProvider);
    final secondaryPerms =
        ref
            .watch(pathPermissionsProvider((serverId: _serverId, path: _path)))
            .value ??
        defaultAccountPermissions;
    final primaryId = widget.primaryServerId;
    final primaryPerms = primaryId != null
        ? (ref
                  .watch(
                    pathPermissionsProvider((
                      serverId: primaryId,
                      path: widget.primaryPath,
                    )),
                  )
                  .value ??
              defaultAccountPermissions)
        : defaultAccountPermissions;
    final canCopyLeft =
        primaryId != null &&
        canAcceptTransferInto(
          srcServerId: _serverId,
          dstServerId: primaryId,
          isMove: false,
          dstPerms: primaryPerms,
        );
    final canMoveLeft =
        primaryId != null &&
        secondaryPerms.canMove &&
        canAcceptTransferInto(
          srcServerId: _serverId,
          dstServerId: primaryId,
          isMove: true,
          dstPerms: primaryPerms,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          color: AppTheme.chromeSurface(context),
          child: Row(
            children: [
              Expanded(
                child: OrbisStorageSelector(
                  activeServerId: _serverId,
                  isReadOnly: secondaryPerms.isReadOnly,
                  compact: true,
                  expand: true,
                  onSelectServer: (nextId) {
                    _serverId = nextId;
                    _path = nextId == kLocalServerId && roots.isNotEmpty
                        ? roots.first.path
                        : '/';
                    _load();
                  },
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: strings.l10n.closeSplitView2,
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                onPressed: widget.onClose,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          color: AppTheme.chromeSurface(context),
          child: Row(
            children: [
              IconButton(
                tooltip: strings.backToParent,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: _path == '/' ? null : _goUp,
                icon: const Icon(Icons.arrow_upward_rounded),
              ),
              Expanded(
                child: BreadcrumbBar(
                  path: _path,
                  rootLabel: _serverId == kLocalServerId
                      ? (strings.l10n.local)
                      : (strings.l10n.home),
                  compact: true,
                  allowEdit: false,
                  onNavigate: (nextPath) {
                    _path = nextPath;
                    _load();
                  },
                ),
              ),
              Builder(
                builder: (btnCtx) => IconButton(
                  tooltip: strings.l10n.sortOrderTooltip,
                  visualDensity: VisualDensity.compact,
                  iconSize: 17,
                  onPressed: () async {
                    final box = btnCtx.findRenderObject() as RenderBox?;
                    final anchor = box == null
                        ? const Offset(900, 92)
                        : box.localToGlobal(
                            Offset(box.size.width, box.size.height),
                          );
                    final picked = await showOrbisFrostedMenu(
                      context: context,
                      anchorPosition: anchor,
                      minWidth: 172,
                      maxWidth: 220,
                      alignRight: true,
                      entries: <OrbisMenuEntry>[
                        for (final (field, label, icon)
                            in <(SortField, String, IconData)>[
                              (
                                SortField.name,
                                strings.sortName,
                                Icons.sort_by_alpha_rounded,
                              ),
                              (
                                SortField.size,
                                strings.sortSize,
                                Icons.data_usage_rounded,
                              ),
                              (
                                SortField.modifiedAt,
                                strings.sortModified,
                                Icons.schedule_rounded,
                              ),
                            ])
                          OrbisMenuAction(
                            OrbisMenuItem(
                              id: field.name,
                              label: label,
                              icon: icon,
                              checked: _sortField == field,
                              trailingHint: _sortField == field
                                  ? (_ascending ? '↑' : '↓')
                                  : null,
                            ),
                          ),
                      ],
                    );
                    if (picked == null) return;
                    for (final field in SortField.values) {
                      if (field.name == picked) {
                        unawaited(_applySort(field));
                        break;
                      }
                    }
                  },
                  icon: const Icon(Icons.sort_rounded),
                ),
              ),
              IconButton(
                tooltip: strings.refresh,
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                onPressed: () => _load(refresh: true),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ),
                )
              : Builder(
                  builder: (context) {
                    final visible =
                        (_serverId == kLocalServerId && !widget.showHiddenFiles)
                        ? _entries
                              .where((e) => !e.name.startsWith('.'))
                              .toList(growable: false)
                        : _entries;
                    if (visible.isEmpty) {
                      return Center(child: Text(strings.emptyFolder));
                    }
                    return NotificationListener<ScrollNotification>(
                      onNotification: (notification) {
                        if (_hasMore &&
                            !_loadingMore &&
                            notification.metrics.extentAfter < 500) {
                          unawaited(_loadMore());
                        }
                        return false;
                      },
                      child: Scrollbar(
                        controller: _scrollController,
                        interactive: true,
                        child: ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: visible.length + (_hasMore ? 1 : 0),
                          itemExtent: AppTheme.desktopRowHeight + 4,
                          itemBuilder: (ctx, idx) {
                            if (idx >= visible.length) {
                              return DesktopLoadMoreRow(
                                isLoading: _loadingMore,
                                onLoadMore: () => unawaited(_loadMore()),
                              );
                            }
                            final entry = visible[idx];
                            final isSelected = _selectedNames.contains(
                              entry.name,
                            );
                            return FileListTile(
                              entry: entry,
                              strings: strings,
                              tabular: true,
                              sizeColumnWidth: 78,
                              modifiedColumnWidth: 118,
                              selected: isSelected,
                              onTap: () {
                                if (entry.isDir && _selectedNames.isEmpty) {
                                  _path = entry.path;
                                  _load();
                                } else {
                                  setState(() {
                                    if (isSelected) {
                                      _selectedNames.remove(entry.name);
                                    } else {
                                      _selectedNames.add(entry.name);
                                    }
                                  });
                                }
                              },
                              trailing: IconButton(
                                tooltip: isSelected
                                    ? (strings.l10n.unselect)
                                    : (strings.l10n.select),
                                visualDensity: VisualDensity.compact,
                                iconSize: 18,
                                onPressed: () => setState(() {
                                  if (isSelected) {
                                    _selectedNames.remove(entry.name);
                                  } else {
                                    _selectedNames.add(entry.name);
                                  }
                                }),
                                icon: Icon(
                                  isSelected
                                      ? Icons.check_box_rounded
                                      : Icons.check_box_outline_blank_rounded,
                                  color: isSelected
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (_selectedNames.isNotEmpty && widget.primaryServerId != null) ...[
          const Divider(height: 1),
          Container(
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            color: scheme.primary.withValues(alpha: 0.10),
            child: Row(
              children: [
                Text(
                  strings.l10n.selected(_selectedNames.length),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: canCopyLeft
                      ? () => unawaited(
                          widget
                              .onTransferToPrimary(
                                srcServerId: _serverId,
                                srcDir: _path,
                                names: _selectedNames.toList(growable: false),
                                isMove: false,
                              )
                              .then((_) {
                                if (mounted) setState(_selectedNames.clear);
                              }),
                        )
                      : null,
                  icon: const Icon(Icons.arrow_back_rounded, size: 15),
                  label: Text(strings.l10n.copyLeft),
                ),
                if (canMoveLeft)
                  TextButton.icon(
                    onPressed: () => unawaited(
                      widget
                          .onTransferToPrimary(
                            srcServerId: _serverId,
                            srcDir: _path,
                            names: _selectedNames.toList(growable: false),
                            isMove: true,
                          )
                          .then((_) {
                            if (mounted) {
                              setState(_selectedNames.clear);
                              _load(refresh: true);
                            }
                          }),
                    ),
                    icon: const Icon(Icons.drive_file_move_outlined, size: 15),
                    label: Text(strings.l10n.moveLeft),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
