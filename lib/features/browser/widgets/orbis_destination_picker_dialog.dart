import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/orbis_dialogs.dart';
import 'package:orbis/src/rust/models.dart';

/// Selected target storage and directory returned by [showOrbisDestinationPickerDialog].
class OrbisDestinationChoice {
  /// Creates a choice.
  const OrbisDestinationChoice({
    required this.serverId,
    required this.serverName,
    required this.dirPath,
  });

  /// Target server ID (`kLocalServerId` for local storage, or configured remote ID).
  final String serverId;

  /// Friendly display name of the target storage.
  final String serverName;

  /// Normalized target virtual directory path.
  final String dirPath;
}

/// Unified 3-tab frosted folder-tree picker for Copy to… / Move to… across:
/// **Local Storage** | **Current Site** | **Other Configured Sites**.
///
/// Completely replaces manual `/Movies` text path entry across Desktop & Mobile.
Future<OrbisDestinationChoice?> showOrbisDestinationPickerDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String currentServerId,
  required String currentPath,
  required bool isMove,
}) {
  return showDialog<OrbisDestinationChoice>(
    context: context,
    builder: (_) => _OrbisDestinationPickerDialog(
      currentServerId: currentServerId,
      currentPath: currentPath,
      isMove: isMove,
    ),
  );
}

class _OrbisDestinationPickerDialog extends ConsumerStatefulWidget {
  const _OrbisDestinationPickerDialog({
    required this.currentServerId,
    required this.currentPath,
    required this.isMove,
  });

  final String currentServerId;
  final String currentPath;
  final bool isMove;

  @override
  ConsumerState<_OrbisDestinationPickerDialog> createState() =>
      _OrbisDestinationPickerDialogState();
}

class _OrbisDestinationPickerDialogState
    extends ConsumerState<_OrbisDestinationPickerDialog> {
  // 0 = Local, 1 = Current Site, 2 = Cross-Site
  late int _scopeTab;
  late String _targetServerId;
  late String _targetPath;
  List<FileEntry> _folders = const <FileEntry>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final isCurrentLocal = widget.currentServerId == kLocalServerId;
    final currentPerms = isCurrentLocal
        ? (ref
                  .read(
                    pathPermissionsProvider((
                      serverId: kLocalServerId,
                      path: widget.currentPath,
                    )),
                  )
                  .value ??
              defaultAccountPermissions)
        : (ref.read(serverPermissionsProvider(widget.currentServerId)).value ??
              defaultAccountPermissions);
    final canUseCurrent = canAcceptTransferInto(
      srcServerId: widget.currentServerId,
      dstServerId: widget.currentServerId,
      isMove: widget.isMove,
      dstPerms: currentPerms,
    );
    if (isCurrentLocal) {
      _scopeTab = 0;
      _targetServerId = kLocalServerId;
      _targetPath = widget.currentPath;
    } else if (canUseCurrent) {
      _scopeTab = 1;
      _targetServerId = widget.currentServerId;
      _targetPath = widget.currentPath;
    } else {
      // Read-only source site (or no same-site copy/move permission): land
      // directly on Local Storage so the user can copy out without friction.
      final roots = ref.read(localRootsProvider);
      _scopeTab = 0;
      _targetServerId = kLocalServerId;
      _targetPath = roots.isNotEmpty ? roots.first.path : '/';
    }
    _loadFolders();
  }

  List<ServerConfig> _otherRemoteSites(List<ServerConfig> all) {
    return all
        .where((s) => s.id != widget.currentServerId)
        .toList(growable: false);
  }

  String _serverLabel(List<ServerConfig> servers, bool isZh) {
    if (_targetServerId == kLocalServerId) {
      return isZh ? '本机存储' : 'Local Storage';
    }
    for (final s in servers) {
      if (s.id == _targetServerId) return s.name;
    }
    return _targetServerId;
  }

  Future<void> _loadFolders() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await ref
          .read(coreRepositoryProvider)
          .listDirectory(
            serverId: _targetServerId,
            path: _targetPath,
            page: 1,
            perPage: 200,
            refresh: false,
          );
      if (!mounted) return;
      final dirs = page.entries.where((e) => e.isDir).toList(growable: false);
      setState(() {
        _folders = dirs;
        _targetPath = page.path;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      final strings = ref.read(appStringsProvider);
      setState(() {
        _error = formatCoreError(err, strings);
        _folders = const <FileEntry>[];
        _loading = false;
      });
    }
  }

  void _switchTab(
    int tab,
    List<ServerConfig> servers,
    List<LocalRootEntry> roots,
  ) {
    if (tab == _scopeTab) return;
    setState(() => _scopeTab = tab);
    if (tab == 0) {
      _targetServerId = kLocalServerId;
      _targetPath = roots.isNotEmpty ? roots.first.path : '/';
    } else if (tab == 1) {
      _targetServerId = widget.currentServerId;
      _targetPath = widget.currentPath;
    } else {
      final others = _otherRemoteSites(servers);
      if (others.isEmpty) return;
      final preferred = others.firstWhere(
        (s) =>
            (ref.read(serverPermissionsProvider(s.id)).value ??
                    defaultAccountPermissions)
                .canWrite,
        orElse: () => others.first,
      );
      _targetServerId = preferred.id;
      _targetPath = '/';
    }
    _loadFolders();
  }

  void _goUp() {
    if (_targetPath == '/') return;
    final parts = _targetPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (parts.length <= 1) {
      _targetPath = '/';
    } else {
      _targetPath = '/${parts.sublist(0, parts.length - 1).join('/')}';
    }
    _loadFolders();
  }

  Future<void> _createSubfolder() async {
    final strings = ref.read(appStringsProvider);
    final name = await showOrbisTextDialog(
      context: context,
      strings: strings,
      title: strings.newFolder,
      label: strings.isZh ? '新建文件夹名称' : 'New folder name',
    );
    if (name == null || name.isEmpty || !mounted) return;
    final fullPath = _targetPath == '/' ? '/$name' : '$_targetPath/$name';
    try {
      await ref
          .read(coreRepositoryProvider)
          .createFolder(serverId: _targetServerId, path: fullPath);
      _targetPath = fullPath;
      await _loadFolders();
    } catch (err) {
      if (!mounted) return;
      setState(() => _error = formatCoreError(err, strings));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final strings = ref.watch(appStringsProvider);
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final roots = ref.watch(localRootsProvider);
    final others = _otherRemoteSites(servers);
    final isCurrentLocal = widget.currentServerId == kLocalServerId;
    final serverName = _serverLabel(servers, strings.isZh);
    final targetPerms =
        ref
            .watch(
              pathPermissionsProvider((
                serverId: _targetServerId,
                path: _targetPath,
              )),
            )
            .value ??
        defaultAccountPermissions;
    final canConfirm = canAcceptTransferInto(
      srcServerId: widget.currentServerId,
      dstServerId: _targetServerId,
      isMove: widget.isMove,
      dstPerms: targetPerms,
    );
    final sameSite = widget.currentServerId == _targetServerId;

    final segments = <ButtonSegment<int>>[
      ButtonSegment<int>(
        value: 0,
        icon: const Icon(Icons.storage_rounded, size: 15),
        label: Text(strings.isZh ? '本机' : 'Local'),
      ),
      if (!isCurrentLocal)
        ButtonSegment<int>(
          value: 1,
          icon: const Icon(Icons.cloud_outlined, size: 15),
          label: Text(strings.isZh ? '当前站' : 'Current'),
        ),
      if (others.isNotEmpty)
        ButtonSegment<int>(
          value: 2,
          icon: const Icon(Icons.swap_horiz_rounded, size: 15),
          label: Text(strings.isZh ? '跨站' : 'Cross-Site'),
        ),
    ];

    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusXl),
      ),
      title: Text(
        widget.isMove
            ? (strings.isZh ? '移动到目标位置' : 'Move to Destination')
            : (strings.isZh ? '复制到目标位置' : 'Copy to Destination'),
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      content: SizedBox(
        width: 440,
        height: 400,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (segments.length > 1)
              SegmentedButton<int>(
                showSelectedIcon: false,
                segments: segments,
                selected: <int>{_scopeTab},
                onSelectionChanged: (set) {
                  if (set.isNotEmpty) {
                    _switchTab(set.first, servers, roots);
                  }
                },
              ),
            if (_scopeTab == 0 && roots.isNotEmpty) ...[
              const SizedBox(height: 8),
              SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: roots.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 6),
                  itemBuilder: (_, idx) {
                    final r = roots[idx];
                    final active = _targetPath == r.path;
                    return ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      selected: active,
                      label: Text(r.name),
                      onSelected: (_) {
                        _targetServerId = kLocalServerId;
                        _targetPath = r.path;
                        _loadFolders();
                      },
                    );
                  },
                ),
              ),
            ],
            if (_scopeTab == 2 && others.isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: others.any((s) => s.id == _targetServerId)
                    ? _targetServerId
                    : others.first.id,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: strings.isZh ? '选择目标站点' : 'Target Site',
                ),
                items: [
                  for (final s in others)
                    DropdownMenuItem<String>(
                      value: s.id,
                      child: Builder(
                        builder: (_) {
                          final p =
                              ref
                                  .watch(serverPermissionsProvider(s.id))
                                  .value ??
                              defaultAccountPermissions;
                          final proto = s.serverType == ServerType.openList
                              ? 'OpenList'
                              : 'WebDAV';
                          final roSuffix = !p.canWrite
                              ? (strings.isZh ? ' · 只读' : ' · Read-only')
                              : '';
                          return Text(
                            '${s.name} ($proto$roSuffix)',
                            overflow: TextOverflow.ellipsis,
                          );
                        },
                      ),
                    ),
                ],
                onChanged: (id) {
                  if (id == null) return;
                  _targetServerId = id;
                  _targetPath = '/';
                  _loadFolders();
                },
              ),
            ],
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(AppTheme.radiusMd),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: strings.backToParent,
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: _targetPath == '/' ? null : _goUp,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                  Expanded(
                    child: Text(
                      '$serverName · $_targetPath',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: targetPerms.canWrite
                        ? strings.newFolder
                        : (strings.isZh
                              ? '目标位置为只读，无法新建'
                              : 'Read-only destination'),
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    onPressed: targetPerms.canWrite ? _createSubfolder : null,
                    icon: const Icon(Icons.create_new_folder_outlined),
                  ),
                ],
              ),
            ),
            if (!canConfirm) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: scheme.errorContainer.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.lock_outline_rounded,
                      size: 15,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        sameSite && !widget.isMove && !targetPerms.canCopy
                            ? (strings.isZh
                                  ? '当前账号无站内复制权限，请切换到「本机」或其他可写站点'
                                  : 'No same-site copy permission; pick Local or another writable site')
                            : (strings.isZh
                                  ? '当前目标位置为只读，无法写入；请切换到其他可写位置'
                                  : 'Destination is read-only; choose a writable location'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 6),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                      ),
                    )
                  : _folders.isEmpty
                  ? Center(
                      child: Text(
                        strings.isZh ? '当前目录无子文件夹，可直接选定此位置' : 'No subfolders here — you can place items directly in this folder',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _folders.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (ctx, index) {
                        final dir = _folders[index];
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            Icons.folder_rounded,
                            size: 20,
                            color: scheme.primary,
                          ),
                          title: Text(
                            dir.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                          ),
                          onTap: () {
                            _targetPath = dir.path;
                            _loadFolders();
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton.icon(
          onPressed: canConfirm
              ? () => Navigator.of(context).pop(
                  OrbisDestinationChoice(
                    serverId: _targetServerId,
                    serverName: serverName,
                    dirPath: _targetPath,
                  ),
                )
              : null,
          icon: Icon(
            widget.isMove
                ? Icons.drive_file_move_rounded
                : Icons.file_copy_rounded,
            size: 16,
          ),
          label: Text(
            widget.isMove
                ? (strings.isZh ? '移动到此处' : 'Move Here')
                : (strings.isZh ? '复制到此处' : 'Copy Here'),
          ),
        ),
      ],
    );
  }
}
