import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/shells/tv/dialogs/tv_confirm_delete_site_dialog.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Outcome returned when closing [TvSiteManagerDialog].
enum TvSiteManagerResult {
  /// User dismissed the dialog without changing the active site.
  closed,

  /// User switched to or created an active site.
  switched,

  /// User requested the phone QR pairing dialog.
  scanToPair,
}

/// 10-foot Android TV Site Manager dialog with immediate autofocus on the active
/// site, deterministic row-level Switch / Edit / Delete D-pad controls, and
/// Scan QR / Manual Add actions.
class TvSiteManagerDialog extends ConsumerStatefulWidget {
  /// Creates the TV site manager dialog.
  const TvSiteManagerDialog({required this.strings, super.key});

  final AppLocalizations strings;

  @override
  ConsumerState<TvSiteManagerDialog> createState() =>
      _TvSiteManagerDialogState();
}

class _TvSiteManagerDialogState extends ConsumerState<TvSiteManagerDialog> {
  final ScrollController _listScrollController = ScrollController();
  final List<List<FocusNode>> _rowNodes = <List<FocusNode>>[];
  final FocusNode _scanBtnNode = FocusNode(debugLabel: 'tv-site-scan');
  final FocusNode _addBtnNode = FocusNode(debugLabel: 'tv-site-add');
  final FocusNode _closeBtnNode = FocusNode(debugLabel: 'tv-site-close');
  bool _initialFocused = false;

  List<FocusNode> get _footerNodes => <FocusNode>[
    _scanBtnNode,
    _addBtnNode,
    _closeBtnNode,
  ];

  void _syncRowNodes(int count) {
    while (_rowNodes.length < count) {
      final idx = _rowNodes.length;
      _rowNodes.add(<FocusNode>[
        FocusNode(debugLabel: 'tv-site-select-$idx'),
        FocusNode(debugLabel: 'tv-site-edit-$idx'),
        FocusNode(debugLabel: 'tv-site-delete-$idx'),
      ]);
    }
    while (_rowNodes.length > count) {
      final removed = _rowNodes.removeLast();
      for (final node in removed) {
        node.dispose();
      }
    }
  }

  @override
  void dispose() {
    _listScrollController.dispose();
    for (final row in _rowNodes) {
      for (final node in row) {
        node.dispose();
      }
    }
    _scanBtnNode.dispose();
    _addBtnNode.dispose();
    _closeBtnNode.dispose();
    super.dispose();
  }

  void _focusRowOrFooter(int rowIndex, int colIndex) {
    if (_rowNodes.isEmpty || rowIndex >= _rowNodes.length) {
      TvLinearFocusHelper.focusAndReveal(
        _footerNodes[colIndex.clamp(0, _footerNodes.length - 1)],
      );
      return;
    }
    if (rowIndex < 0) return;
    final safeCol = colIndex.clamp(0, _rowNodes[rowIndex].length - 1);
    final node = _rowNodes[rowIndex][safeCol];
    if (node.context != null) {
      TvLinearFocusHelper.focusAndReveal(node);
      return;
    }
    if (_listScrollController.hasClients) {
      final pos = _listScrollController.position;
      final avgExtent =
          (pos.maxScrollExtent + pos.viewportDimension) /
          math.max(1, _rowNodes.length);
      final desired = (rowIndex * avgExtent - pos.viewportDimension * 0.35)
          .clamp(0.0, pos.maxScrollExtent);
      _listScrollController.jumpTo(desired);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || rowIndex >= _rowNodes.length) return;
      TvLinearFocusHelper.focusAndReveal(_rowNodes[rowIndex][safeCol]);
    });
  }

  Future<void> _editSite(ServerConfig server, int rowIndex) async {
    final updated = await ServerFormDialog.show(context, existing: server);
    if (!mounted) return;
    if (updated != null &&
        updated.id == ref.read(activeServerIdProvider) &&
        (updated.baseUrl != server.baseUrl ||
            updated.rootPath != server.rootPath ||
            updated.username != server.username ||
            updated.serverType != server.serverType ||
            updated.allowInsecureTls != server.allowInsecureTls)) {
      unawaited(
        ref.read(browserProvider.notifier).load(path: '/', refresh: true),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      if (servers.isEmpty) {
        _scanBtnNode.requestFocus();
      } else {
        _focusRowOrFooter(rowIndex.clamp(0, servers.length - 1), 1);
      }
    });
  }

  Future<void> _deleteSite(ServerConfig server, int rowIndex) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => TvConfirmDeleteSiteDialog(
        serverName: server.name,
        strings: widget.strings,
      ),
    );
    if (!mounted) return;
    if (confirmed == true) {
      await ref.read(serverListProvider.notifier).remove(server.id);
    }
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final servers =
          ref.read(serverListProvider).value ?? const <ServerConfig>[];
      if (servers.isEmpty) {
        _scanBtnNode.requestFocus();
      } else {
        _focusRowOrFooter(rowIndex.clamp(0, servers.length - 1), 0);
      }
    });
  }

  Future<void> _addSiteManually() async {
    final created = await ServerFormDialog.show(context);
    if (!mounted) return;
    if (created != null) {
      Navigator.of(context).pop(TvSiteManagerResult.switched);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _addBtnNode.context != null) {
        _addBtnNode.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final servers =
        ref.watch(serverListProvider).value ?? const <ServerConfig>[];
    final activeId = ref.watch(activeServerIdProvider);
    _syncRowNodes(servers.length);

    final activeIdx = servers.indexWhere((s) => s.id == activeId);
    final initialRow = servers.isEmpty ? -1 : (activeIdx >= 0 ? activeIdx : 0);

    if (!_initialFocused) {
      _initialFocused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (initialRow >= 0 && initialRow < _rowNodes.length) {
          _focusRowOrFooter(initialRow, 0);
        } else {
          TvLinearFocusHelper.focusAndReveal(_scanBtnNode);
        }
      });
    }

    return Theme(
      data: AppTheme.dark(),
      child: Dialog(
        backgroundColor: TvPalette.dialogSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660, maxHeight: 460),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(strings),
                const SizedBox(height: 14),
                if (servers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Text(
                        strings.useScanToPairAbove,
                        style: const TextStyle(
                          color: TvPalette.textSecondary,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: _buildServerList(
                      context,
                      servers: servers,
                      activeId: activeId,
                      initialRow: initialRow,
                      strings: strings,
                    ),
                  ),
                const SizedBox(height: 16),
                _buildFooter(context, strings, servers.length),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(AppLocalizations strings) {
    return Row(
      children: [
        const Icon(Icons.dns_outlined, color: AppTheme.focusRing, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.switchMediaServer,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                strings.tvManageSitesSubtitle,
                style: const TextStyle(
                  color: TvPalette.textMuted,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildServerList(
    BuildContext context, {
    required List<ServerConfig> servers,
    required String? activeId,
    required int initialRow,
    required AppLocalizations strings,
  }) {
    return SingleChildScrollView(
      controller: _listScrollController,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var index = 0; index < servers.length; index++) ...[
            if (index > 0) const SizedBox(height: 8),
            _buildServerRow(
              context,
              server: servers[index],
              index: index,
              isActive: servers[index].id == activeId,
              isInitial: index == initialRow,
              strings: strings,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildServerRow(
    BuildContext context, {
    required ServerConfig server,
    required int index,
    required bool isActive,
    required bool isInitial,
    required AppLocalizations strings,
  }) {
    final row = _rowNodes[index];
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _buildSelectSiteTile(
              context,
              server: server,
              index: index,
              row: row,
              isActive: isActive,
              isInitial: isInitial,
            ),
          ),
          const SizedBox(width: 8),
          _buildEditSiteButton(server, index, row, strings),
          const SizedBox(width: 8),
          _buildDeleteSiteButton(server, index, row, strings),
        ],
      ),
    );
  }

  Widget _buildSelectSiteTile(
    BuildContext context, {
    required ServerConfig server,
    required int index,
    required List<FocusNode> row,
    required bool isActive,
    required bool isInitial,
  }) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 62),
      child: TvFocusableSurface(
        focusNode: row[0],
        autofocus: isInitial,
        borderRadius: 14,
        borderWidth: 2,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        backgroundColor: isActive
            ? AppTheme.focusRing.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.05),
        focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
        borderColor: isActive
            ? AppTheme.focusRing.withValues(alpha: 0.55)
            : Colors.white.withValues(alpha: 0.10),
        focusedBorderColor: Colors.white,
        onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
          e,
          current: row[0],
          nodes: row,
          onMoveUp: index > 0 ? () => _focusRowOrFooter(index - 1, 0) : null,
          onMoveDown: () => _focusRowOrFooter(index + 1, 0),
          clampHorizontal: true,
          clampUp: true,
          clampDown: true,
        ),
        onPressed: () {
          ref.read(activeServerIdProvider.notifier).select(server.id);
          Navigator.of(context).pop(TvSiteManagerResult.switched);
        },
        builder: (_, focused) => Row(
          children: [
            Icon(
              server.serverType == ServerType.openList
                  ? Icons.cloud_outlined
                  : Icons.storage_rounded,
              size: 20,
              color: focused || isActive
                  ? AppTheme.focusRing
                  : TvPalette.textSecondary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    server.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                  Text(
                    server.baseUrl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: TvPalette.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            if (isActive) ...[
              const SizedBox(width: 8),
              const Icon(
                Icons.check_circle_rounded,
                size: 20,
                color: AppTheme.focusRing,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEditSiteButton(
    ServerConfig server,
    int index,
    List<FocusNode> row,
    AppLocalizations strings,
  ) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 62),
      child: TvFocusableSurface(
        focusNode: row[1],
        tooltip: strings.editSite,
        width: 72,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        borderRadius: 14,
        borderWidth: 2,
        backgroundColor: Colors.white.withValues(alpha: 0.06),
        focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
        borderColor: Colors.white.withValues(alpha: 0.10),
        focusedBorderColor: Colors.white,
        onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
          e,
          current: row[1],
          nodes: row,
          onMoveUp: index > 0 ? () => _focusRowOrFooter(index - 1, 1) : null,
          onMoveDown: () => _focusRowOrFooter(index + 1, 1),
          clampHorizontal: true,
          clampUp: true,
          clampDown: true,
        ),
        onPressed: () => unawaited(_editSite(server, index)),
        builder: (_, focused) => Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.edit_outlined,
              size: 18,
              color: focused ? Colors.white : TvPalette.textSecondary,
            ),
            const SizedBox(height: 2),
            Text(
              strings.editAction,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: focused ? Colors.white : TvPalette.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeleteSiteButton(
    ServerConfig server,
    int index,
    List<FocusNode> row,
    AppLocalizations strings,
  ) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 62),
      child: TvFocusableSurface(
        focusNode: row[2],
        tooltip: strings.delete,
        width: 72,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        borderRadius: 14,
        borderWidth: 2,
        backgroundColor: OrbisPalettes.dangerDark.withValues(alpha: 0.16),
        focusedBackgroundColor: OrbisPalettes.dangerDark,
        borderColor: OrbisPalettes.dangerDark.withValues(alpha: 0.4),
        focusedBorderColor: Colors.white,
        onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
          e,
          current: row[2],
          nodes: row,
          onMoveUp: index > 0 ? () => _focusRowOrFooter(index - 1, 2) : null,
          onMoveDown: () => _focusRowOrFooter(index + 1, 2),
          clampHorizontal: true,
          clampUp: true,
          clampDown: true,
        ),
        onPressed: () => unawaited(_deleteSite(server, index)),
        builder: (_, focused) => Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.delete_outline_rounded,
              size: 18,
              color: focused ? TvPalette.canvas : OrbisPalettes.dangerDark,
            ),
            const SizedBox(height: 2),
            Text(
              strings.delete,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: focused ? TvPalette.canvas : OrbisPalettes.dangerDark,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context,
    AppLocalizations strings,
    int serverCount,
  ) {
    return Row(
      children: [
        Flexible(
          child: _buildFooterIconAction(
            focusNode: _scanBtnNode,
            autofocus: serverCount == 0,
            colIndex: 0,
            serverCount: serverCount,
            icon: Icons.qr_code_2_rounded,
            label: strings.scanQrToAddSite,
            highlighted: true,
            onPressed: () =>
                Navigator.of(context).pop(TvSiteManagerResult.scanToPair),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: _buildFooterIconAction(
            focusNode: _addBtnNode,
            autofocus: false,
            colIndex: 1,
            serverCount: serverCount,
            icon: Icons.add_rounded,
            label: strings.tvAddSiteManually,
            highlighted: false,
            onPressed: () => unawaited(_addSiteManually()),
          ),
        ),
        const SizedBox(width: 12),
        TvFocusableSurface(
          focusNode: _closeBtnNode,
          height: 42,
          borderRadius: 12,
          borderWidth: 2,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          backgroundColor: Colors.white.withValues(alpha: 0.06),
          focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
          borderColor: Colors.white.withValues(alpha: 0.14),
          focusedBorderColor: Colors.white,
          onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
            e,
            current: _closeBtnNode,
            nodes: _footerNodes,
            onMoveUp: serverCount > 0
                ? () => _focusRowOrFooter(serverCount - 1, 2)
                : null,
            clampHorizontal: true,
            clampUp: true,
            clampDown: true,
          ),
          onPressed: () =>
              Navigator.of(context).pop(TvSiteManagerResult.closed),
          builder: (_, focused) => Center(
            child: Text(
              strings.close,
              style: TextStyle(
                color: focused ? Colors.white : TvPalette.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFooterIconAction({
    required FocusNode focusNode,
    required bool autofocus,
    required int colIndex,
    required int serverCount,
    required IconData icon,
    required String label,
    required bool highlighted,
    required VoidCallback onPressed,
  }) {
    return TvFocusableSurface(
      focusNode: focusNode,
      autofocus: autofocus,
      height: 42,
      borderRadius: 12,
      borderWidth: 2,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      backgroundColor: highlighted
          ? AppTheme.seed.withValues(alpha: 0.24)
          : Colors.white.withValues(alpha: 0.06),
      focusedBackgroundColor: AppTheme.focusRing.withValues(
        alpha: highlighted ? 0.32 : 0.28,
      ),
      borderColor: highlighted
          ? AppTheme.focusRing.withValues(alpha: 0.45)
          : Colors.white.withValues(alpha: 0.14),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: focusNode,
        nodes: _footerNodes,
        onMoveUp: serverCount > 0
            ? () => _focusRowOrFooter(serverCount - 1, colIndex)
            : null,
        clampHorizontal: true,
        clampUp: true,
        clampDown: true,
      ),
      onPressed: onPressed,
      builder: (_, focused) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 18,
            color: focused
                ? Colors.white
                : (highlighted ? AppTheme.focusRing : TvPalette.textSecondary),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: focused ? Colors.white : TvPalette.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
