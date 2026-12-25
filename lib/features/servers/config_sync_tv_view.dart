import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/features/browser/widgets/scannable_qr_code.dart';
import 'package:orbis/features/servers/config_sync_service.dart';
import 'package:orbis/l10n/app_localizations.dart';

/// 10-foot Android TV dark-cinema modal view for [ConfigSyncDialog].
///
/// Owns all D-pad focus nodes and two-stage text edit exit handling cleanly
/// inside its own [State].
class ConfigSyncTvView extends StatefulWidget {
  /// Creates the 10-foot TV config sync view.
  const ConfigSyncTvView({
    required this.l10n,
    required this.tabIndex,
    required this.includePasswords,
    required this.includeSettings,
    required this.exportJson,
    required this.exportBytes,
    required this.buildingExport,
    required this.exportNotice,
    required this.importController,
    required this.applySettings,
    required this.importing,
    required this.importFeedback,
    required this.importIsError,
    required this.onTabChanged,
    required this.onToggleIncludePasswords,
    required this.onToggleIncludeSettings,
    required this.onCopyExport,
    required this.onToggleApplySettings,
    required this.onPasteClipboard,
    required this.onRunImport,
    required this.onClose,
    super.key,
  });

  final AppLocalizations l10n;
  final int tabIndex;
  final bool includePasswords;
  final bool includeSettings;
  final String exportJson;
  final int exportBytes;
  final bool buildingExport;
  final String? exportNotice;
  final TextEditingController importController;
  final bool applySettings;
  final bool importing;
  final String? importFeedback;
  final bool importIsError;
  final ValueChanged<int> onTabChanged;
  final VoidCallback onToggleIncludePasswords;
  final VoidCallback onToggleIncludeSettings;
  final VoidCallback onCopyExport;
  final VoidCallback onToggleApplySettings;
  final VoidCallback onPasteClipboard;
  final VoidCallback onRunImport;
  final VoidCallback onClose;

  @override
  State<ConfigSyncTvView> createState() => _ConfigSyncTvViewState();
}

class _ConfigSyncTvViewState extends State<ConfigSyncTvView> {
  final FocusNode _tvTabExportNode = FocusNode(debugLabel: 'tv-sync-tab-exp');
  final FocusNode _tvTabImportNode = FocusNode(debugLabel: 'tv-sync-tab-imp');
  final FocusNode _tvIncPassNode = FocusNode(debugLabel: 'tv-sync-inc-pass');
  final FocusNode _tvIncSetNode = FocusNode(debugLabel: 'tv-sync-inc-set');
  final FocusNode _tvCopyNode = FocusNode(debugLabel: 'tv-sync-copy');
  final FocusNode _tvImportFieldNode = FocusNode(
    debugLabel: 'tv-sync-imp-field',
  );
  final FocusNode _tvApplySetNode = FocusNode(debugLabel: 'tv-sync-apply-set');
  final FocusNode _tvPasteNode = FocusNode(debugLabel: 'tv-sync-paste');
  final FocusNode _tvRunImportNode = FocusNode(debugLabel: 'tv-sync-run');
  final FocusNode _tvCloseNode = FocusNode(debugLabel: 'tv-sync-close');
  final ValueNotifier<int> _exitEditSignal = ValueNotifier<int>(0);
  bool _tvEditing = false;
  DateTime? _lastEditExitAt;

  @override
  void dispose() {
    _tvTabExportNode.dispose();
    _tvTabImportNode.dispose();
    _tvIncPassNode.dispose();
    _tvIncSetNode.dispose();
    _tvCopyNode.dispose();
    _tvImportFieldNode.dispose();
    _tvApplySetNode.dispose();
    _tvPasteNode.dispose();
    _tvRunImportNode.dispose();
    _tvCloseNode.dispose();
    _exitEditSignal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final tabNodes = <FocusNode>[_tvTabExportNode, _tvTabImportNode];
    final canQr =
        !widget.buildingExport &&
        widget.exportJson.isNotEmpty &&
        widget.exportBytes <= kOrbisSyncQrMaxBytes;
    final exportActions = <FocusNode>[
      if (!widget.buildingExport && widget.exportJson.isNotEmpty) _tvCopyNode,
      _tvCloseNode,
    ];
    final importActions = <FocusNode>[
      _tvPasteNode,
      if (!widget.importing) _tvRunImportNode,
      _tvCloseNode,
    ];

    return Theme(
      data: AppTheme.dark(),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          final now = DateTime.now();
          if (_tvEditing) {
            _lastEditExitAt = now;
            _exitEditSignal.value++;
            return;
          }
          if (_lastEditExitAt != null &&
              now.difference(_lastEditExitAt!) <
                  const Duration(milliseconds: 300)) {
            return;
          }
          widget.onClose();
        },
        child: Dialog(
          backgroundColor: TvPalette.dialogSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640, maxHeight: 510),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(l10n),
                  const SizedBox(height: 12),
                  _buildTabs(l10n, tabNodes),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: widget.tabIndex == 0
                          ? _buildExportBody(
                              l10n,
                              canQr: canQr,
                              exportActions: exportActions,
                            )
                          : _buildImportBody(
                              l10n,
                              importActions: importActions,
                            ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Divider(
                    height: 1,
                    color: Colors.white.withValues(alpha: 0.10),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: widget.tabIndex == 0
                        ? _buildExportActions(l10n, exportActions)
                        : _buildImportActions(l10n, importActions),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(AppLocalizations l10n) {
    return Row(
      children: [
        const Icon(Icons.sync_alt_rounded, color: AppTheme.focusRing, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            l10n.crossDeviceConfigSync,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 19,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTabs(AppLocalizations l10n, List<FocusNode> tabNodes) {
    return Row(
      children: [
        Expanded(
          child: _buildTabButton(
            focusNode: _tvTabExportNode,
            autofocus: true,
            selected: widget.tabIndex == 0,
            icon: Icons.qr_code_2_rounded,
            label: l10n.l10nExport,
            tabNodes: tabNodes,
            onPressed: () => widget.onTabChanged(0),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _buildTabButton(
            focusNode: _tvTabImportNode,
            autofocus: false,
            selected: widget.tabIndex == 1,
            icon: Icons.download_rounded,
            label: l10n.l10nImport,
            tabNodes: tabNodes,
            onPressed: () => widget.onTabChanged(1),
          ),
        ),
      ],
    );
  }

  Widget _buildTabButton({
    required FocusNode focusNode,
    required bool autofocus,
    required bool selected,
    required IconData icon,
    required String label,
    required List<FocusNode> tabNodes,
    required VoidCallback onPressed,
  }) {
    return TvFocusableSurface(
      focusNode: focusNode,
      autofocus: autofocus,
      selected: selected,
      height: 42,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      backgroundColor: selected
          ? AppTheme.seed.withValues(alpha: 0.28)
          : TvPalette.fieldSurface,
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
      borderColor: selected
          ? AppTheme.focusRing.withValues(alpha: 0.6)
          : Colors.white.withValues(alpha: 0.16),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: focusNode,
        nodes: tabNodes,
        onMoveDown: () => TvLinearFocusHelper.focusAndReveal(
          widget.tabIndex == 0 ? _tvIncPassNode : _tvImportFieldNode,
        ),
        clampHorizontal: true,
        clampUp: true,
        clampDown: true,
      ),
      onPressed: onPressed,
      builder: (_, focused) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 18,
            color: focused || selected
                ? AppTheme.focusRing
                : TvPalette.textSecondary,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleRow({
    required FocusNode focusNode,
    required String title,
    String? subtitle,
    required bool value,
    required VoidCallback onToggle,
    required VoidCallback onMoveUp,
    required VoidCallback onMoveDown,
  }) {
    return TvFocusableSurface(
      focusNode: focusNode,
      toggled: value,
      borderRadius: 14,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      backgroundColor: TvPalette.fieldSurface,
      focusedBackgroundColor: TvPalette.fieldFocusedSurface,
      borderColor: Colors.white.withValues(alpha: 0.14),
      focusedBorderColor: Colors.white,
      clampLeft: true,
      clampRight: true,
      onMoveUp: onMoveUp,
      onMoveDown: onMoveDown,
      onPressed: onToggle,
      builder: (context, focused) => Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: focused
                          ? TvPalette.textSecondary
                          : TvPalette.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Icon(
            value ? Icons.toggle_on_rounded : Icons.toggle_off_outlined,
            size: 34,
            color: value
                ? AppTheme.focusRing
                : Colors.white.withValues(alpha: 0.38),
          ),
        ],
      ),
    );
  }

  Widget _buildExportBody(
    AppLocalizations l10n, {
    required bool canQr,
    required List<FocusNode> exportActions,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (widget.buildingExport)
          const SizedBox(
            width: 176,
            height: 176,
            child: Center(child: CircularProgressIndicator()),
          )
        else if (canQr)
          ScannableQrCode(data: widget.exportJson, size: 160)
        else
          Container(
            width: 176,
            height: 176,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: TvPalette.fieldSurface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: Center(
              child: Text(
                l10n.payloadSizeBytesOverLimit(widget.exportBytes),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: TvPalette.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildToggleRow(
                focusNode: _tvIncPassNode,
                title: l10n.includeSitePasswordsOffBy,
                subtitle: l10n.enableOnlyBetweenYourOwn,
                value: widget.includePasswords,
                onToggle: widget.onToggleIncludePasswords,
                onMoveUp: () =>
                    TvLinearFocusHelper.focusAndReveal(_tvTabExportNode),
                onMoveDown: () =>
                    TvLinearFocusHelper.focusAndReveal(_tvIncSetNode),
              ),
              const SizedBox(height: 8),
              _buildToggleRow(
                focusNode: _tvIncSetNode,
                title: l10n.includeAppearancePlaybackSettings,
                value: widget.includeSettings,
                onToggle: widget.onToggleIncludeSettings,
                onMoveUp: () =>
                    TvLinearFocusHelper.focusAndReveal(_tvIncPassNode),
                onMoveDown: () =>
                    TvLinearFocusHelper.focusAndReveal(exportActions.first),
              ),
              const SizedBox(height: 8),
              Text(
                canQr
                    ? l10n.payloadSizeBytesQrScan(widget.exportBytes)
                    : l10n.payloadSizeBytesOverLimit(widget.exportBytes),
                style: const TextStyle(
                  color: TvPalette.textMuted,
                  fontSize: 12,
                ),
              ),
              if (widget.exportNotice != null) ...[
                const SizedBox(height: 6),
                Text(
                  widget.exportNotice!,
                  style: const TextStyle(
                    color: AppTheme.focusRing,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildImportBody(
    AppLocalizations l10n, {
    required List<FocusNode> importActions,
  }) {
    final feedbackAccent = widget.importIsError
        ? OrbisPalettes.dangerDark
        : OrbisPalettes.successDark;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvEditableField(
          controller: widget.importController,
          focusNode: _tvImportFieldNode,
          label: l10n.pasteOrbisSyncV1Json,
          hintText: '{"format":"orbis_sync_v1","version":1,...}',
          icon: Icons.data_object_rounded,
          editHint: l10n.tvPressOkToEdit,
          editingHint: l10n.tvPressBackWhenDone,
          exitEditSignal: _exitEditSignal,
          onEditingChanged: (editing) {
            if (!editing) {
              _lastEditExitAt = DateTime.now();
            }
            if (mounted && _tvEditing != editing) {
              setState(() => _tvEditing = editing);
            }
          },
          clampLeft: true,
          clampRight: true,
          onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_tvTabImportNode),
          onMoveDown: () => TvLinearFocusHelper.focusAndReveal(_tvApplySetNode),
        ),
        const SizedBox(height: 10),
        _buildToggleRow(
          focusNode: _tvApplySetNode,
          title: l10n.applyAppearancePlaybackSettings,
          value: widget.applySettings,
          onToggle: widget.onToggleApplySettings,
          onMoveUp: () =>
              TvLinearFocusHelper.focusAndReveal(_tvImportFieldNode),
          onMoveDown: () =>
              TvLinearFocusHelper.focusAndReveal(importActions.first),
        ),
        if (widget.importFeedback != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: feedbackAccent.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: feedbackAccent.withValues(alpha: 0.55)),
            ),
            child: Text(
              widget.importFeedback!,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildExportActions(
    AppLocalizations l10n,
    List<FocusNode> exportActions,
  ) {
    return <Widget>[
      Flexible(
        child: TvFocusableSurface(
          focusNode: _tvCopyNode,
          enabled: !widget.buildingExport,
          height: 42,
          borderRadius: 12,
          borderWidth: 2.2,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          backgroundColor: AppTheme.focusRing.withValues(alpha: 0.22),
          focusedBackgroundColor: AppTheme.focusRing,
          borderColor: AppTheme.focusRing.withValues(alpha: 0.55),
          focusedBorderColor: Colors.white,
          onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
            e,
            current: _tvCopyNode,
            nodes: exportActions,
            onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_tvIncSetNode),
            clampHorizontal: true,
            clampUp: true,
            clampDown: true,
          ),
          onPressed: widget.buildingExport ? null : widget.onCopyExport,
          builder: (_, focused) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.copy_rounded,
                size: 16,
                color: focused ? TvPalette.canvas : AppTheme.focusRing,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  l10n.copyJson,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: focused ? TvPalette.canvas : Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(width: 10),
      _buildCloseButton(
        l10n: l10n,
        rowNodes: exportActions,
        upTarget: _tvIncSetNode,
        horizontalPadding: 18,
      ),
    ];
  }

  List<Widget> _buildImportActions(
    AppLocalizations l10n,
    List<FocusNode> importActions,
  ) {
    return <Widget>[
      Flexible(
        child: TvFocusableSurface(
          focusNode: _tvPasteNode,
          height: 42,
          borderRadius: 12,
          borderWidth: 2.2,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          backgroundColor: Colors.white.withValues(alpha: 0.08),
          focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
          borderColor: Colors.white.withValues(alpha: 0.16),
          focusedBorderColor: Colors.white,
          onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
            e,
            current: _tvPasteNode,
            nodes: importActions,
            onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_tvApplySetNode),
            clampHorizontal: true,
            clampUp: true,
            clampDown: true,
          ),
          onPressed: widget.onPasteClipboard,
          builder: (_, _) => Center(
            widthFactor: 1.0,
            child: Text(
              l10n.pasteClipboard,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(width: 10),
      Flexible(
        child: TvFocusableSurface(
          focusNode: _tvRunImportNode,
          enabled: !widget.importing,
          height: 42,
          borderRadius: 12,
          borderWidth: 2.2,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          backgroundColor: AppTheme.focusRing.withValues(alpha: 0.22),
          focusedBackgroundColor: AppTheme.focusRing,
          borderColor: AppTheme.focusRing.withValues(alpha: 0.55),
          focusedBorderColor: Colors.white,
          onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
            e,
            current: _tvRunImportNode,
            nodes: importActions,
            onMoveUp: () => TvLinearFocusHelper.focusAndReveal(_tvApplySetNode),
            clampHorizontal: true,
            clampUp: true,
            clampDown: true,
          ),
          onPressed: widget.importing ? null : widget.onRunImport,
          builder: (_, focused) => Center(
            widthFactor: 1.0,
            child: Text(
              l10n.parseImport,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: focused ? TvPalette.canvas : Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(width: 10),
      _buildCloseButton(
        l10n: l10n,
        rowNodes: importActions,
        upTarget: _tvApplySetNode,
        horizontalPadding: 16,
      ),
    ];
  }

  Widget _buildCloseButton({
    required AppLocalizations l10n,
    required List<FocusNode> rowNodes,
    required FocusNode upTarget,
    required double horizontalPadding,
  }) {
    return Flexible(
      child: TvFocusableSurface(
        focusNode: _tvCloseNode,
        height: 42,
        borderRadius: 12,
        borderWidth: 2.2,
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        backgroundColor: Colors.white.withValues(alpha: 0.08),
        focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
        borderColor: Colors.white.withValues(alpha: 0.16),
        focusedBorderColor: Colors.white,
        onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
          e,
          current: _tvCloseNode,
          nodes: rowNodes,
          onMoveUp: () => TvLinearFocusHelper.focusAndReveal(upTarget),
          clampHorizontal: true,
          clampUp: true,
          clampDown: true,
        ),
        onPressed: widget.onClose,
        builder: (_, _) => Center(
          widthFactor: 1.0,
          child: Text(
            l10n.close,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}
