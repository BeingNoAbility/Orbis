import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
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
    super.key,
  });

  /// Primary (left) pane active server ID.
  final String? primaryServerId;

  /// Primary (left) pane active path.
  final String primaryPath;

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
  String _serverId = kLocalServerId;
  String _path = '/';
  List<FileEntry> _entries = const <FileEntry>[];
  final Set<String> _selectedNames = <String>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final roots = ref.read(localRootsProvider);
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

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = true;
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
            perPage: 200,
            refresh: refresh,
          );
      if (!mounted) return;
      final sorted = ref
          .read(coreRepositoryProvider)
          .sortFileEntries(
            entries: page.entries,
            sortBy: 'name',
            ascending: true,
          );
      setState(() {
        _entries = sorted;
        _path = page.path;
        _loading = false;
      });
      widget.onLocationChanged(_serverId, _path);
    } catch (err) {
      if (!mounted) return;
      final strings = ref.read(appStringsProvider);
      setState(() {
        _error = formatCoreError(err, strings);
        _entries = const <FileEntry>[];
        _loading = false;
      });
    }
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
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final roots = ref.watch(localRootsProvider);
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
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          color: AppTheme.chromeSurface(context),
          child: Row(
            children: [
              Icon(
                _serverId == kLocalServerId
                    ? Icons.storage_rounded
                    : Icons.cloud_outlined,
                size: 15,
                color: scheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isDense: true,
                    isExpanded: true,
                    value:
                        (_serverId == kLocalServerId ||
                            servers.any((s) => s.id == _serverId))
                        ? _serverId
                        : kLocalServerId,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    items: [
                      DropdownMenuItem<String>(
                        value: kLocalServerId,
                        child: Text(
                          strings.isZh ? '本机存储' : 'Local Storage',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      for (final s in servers)
                        DropdownMenuItem<String>(
                          value: s.id,
                          child: Text(s.name, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (nextId) {
                      if (nextId == null) return;
                      _serverId = nextId;
                      _path = nextId == kLocalServerId && roots.isNotEmpty
                          ? roots.first.path
                          : '/';
                      _load();
                    },
                  ),
                ),
              ),
              if (secondaryPerms.isReadOnly) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer.withValues(alpha: 0.78),
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  ),
                  child: Text(
                    strings.isZh ? '只读' : 'Read-only',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              IconButton(
                tooltip: strings.isZh ? '关闭分栏' : 'Close Split View',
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
          height: 44,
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
                child: Text(
                  _path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium,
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
              : _entries.isEmpty
              ? Center(child: Text(strings.emptyFolder))
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: _entries.length,
                  itemBuilder: (ctx, idx) {
                    final entry = _entries[idx];
                    final isSelected = _selectedNames.contains(entry.name);
                    return FileListTile(
                      entry: entry,
                      tabular: true,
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
                            ? (strings.isZh ? '取消勾选' : 'Unselect')
                            : (strings.isZh ? '勾选用于跨栏传输' : 'Select'),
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
        if (_selectedNames.isNotEmpty && widget.primaryServerId != null) ...[
          const Divider(height: 1),
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            color: scheme.primary.withValues(alpha: 0.10),
            child: Row(
              children: [
                Text(
                  strings.isZh
                      ? '已选 ${_selectedNames.length} 项'
                      : '${_selectedNames.length} selected',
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
                  label: Text(strings.isZh ? '复制到左栏' : 'Copy Left'),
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
                    label: Text(strings.isZh ? '移动到左栏' : 'Move Left'),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
