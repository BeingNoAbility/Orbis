import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/core/tv/tv_focus_kit.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// 10-foot Android TV dark-cinema presentation view for [SiteConnectionForm].
///
/// Owns all D-pad focus nodes and two-stage text edit tracking cleanly inside
/// its own [State] so Desktop and Mobile never allocate TV focus resources.
class SiteFormTvView extends StatefulWidget {
  /// Creates the 10-foot TV site connection form view.
  const SiteFormTvView({
    required this.strings,
    required this.nameController,
    required this.baseUrlController,
    required this.usernameController,
    required this.passwordController,
    required this.rootPathController,
    required this.otpCodeController,
    required this.totpSecretController,
    required this.otpFocusNode,
    required this.serverType,
    required this.allowInsecureTls,
    required this.obscurePassword,
    required this.obscureTotpSecret,
    required this.showAdvanced,
    required this.showOtpField,
    required this.looksLikeWebDavUrl,
    required this.busy,
    required this.testSucceeded,
    required this.testMessage,
    required this.saveLabel,
    required this.exitEditSignal,
    required this.onFieldEditingChanged,
    required this.onServerTypeChanged,
    required this.onSwitchToWebDav,
    required this.onBaseUrlChanged,
    required this.onUsernameChanged,
    required this.onPasswordChanged,
    required this.onTogglePasswordVisibility,
    required this.onToggleAllowInsecureTls,
    required this.onToggleAdvanced,
    required this.onTotpChanged,
    required this.onToggleTotpVisibility,
    required this.onCancel,
    required this.onTestConnection,
    required this.onSave,
    super.key,
  });

  final AppLocalizations strings;
  final TextEditingController nameController;
  final TextEditingController baseUrlController;
  final TextEditingController usernameController;
  final TextEditingController passwordController;
  final TextEditingController rootPathController;
  final TextEditingController otpCodeController;
  final TextEditingController totpSecretController;
  final FocusNode otpFocusNode;
  final ServerType serverType;
  final bool allowInsecureTls;
  final bool obscurePassword;
  final bool obscureTotpSecret;
  final bool showAdvanced;
  final bool showOtpField;
  final bool looksLikeWebDavUrl;
  final bool busy;
  final bool? testSucceeded;
  final String? testMessage;
  final String? saveLabel;
  final Listenable? exitEditSignal;
  final ValueChanged<bool>? onFieldEditingChanged;
  final ValueChanged<ServerType> onServerTypeChanged;
  final VoidCallback onSwitchToWebDav;
  final VoidCallback onBaseUrlChanged;
  final VoidCallback onUsernameChanged;
  final VoidCallback onPasswordChanged;
  final VoidCallback onTogglePasswordVisibility;
  final VoidCallback onToggleAllowInsecureTls;
  final VoidCallback onToggleAdvanced;
  final VoidCallback onTotpChanged;
  final VoidCallback onToggleTotpVisibility;
  final VoidCallback? onCancel;
  final VoidCallback onTestConnection;
  final VoidCallback onSave;

  @override
  State<SiteFormTvView> createState() => _SiteFormTvViewState();
}

class _SiteFormTvViewState extends State<SiteFormTvView> {
  final FocusNode _tvNameNode = FocusNode(debugLabel: 'tv-form-name');
  final FocusNode _tvProtoOpenListNode = FocusNode(
    debugLabel: 'tv-form-proto-openlist',
  );
  final FocusNode _tvProtoWebDavNode = FocusNode(
    debugLabel: 'tv-form-proto-webdav',
  );
  final FocusNode _tvUrlNode = FocusNode(debugLabel: 'tv-form-url');
  final FocusNode _tvDavHintNode = FocusNode(debugLabel: 'tv-form-dav-hint');
  final FocusNode _tvUserNode = FocusNode(debugLabel: 'tv-form-user');
  final FocusNode _tvPassNode = FocusNode(debugLabel: 'tv-form-pass');
  final FocusNode _tvPassVisNode = FocusNode(debugLabel: 'tv-form-pass-vis');
  final FocusNode _tvTlsNode = FocusNode(debugLabel: 'tv-form-tls');
  final FocusNode _tvAdvNode = FocusNode(debugLabel: 'tv-form-adv');
  final FocusNode _tvRootNode = FocusNode(debugLabel: 'tv-form-root');
  final FocusNode _tvTotpNode = FocusNode(debugLabel: 'tv-form-totp');
  final FocusNode _tvTotpVisNode = FocusNode(debugLabel: 'tv-form-totp-vis');
  final FocusNode _tvCancelNode = FocusNode(debugLabel: 'tv-form-cancel');
  final FocusNode _tvTestNode = FocusNode(debugLabel: 'tv-form-test');
  final FocusNode _tvSaveNode = FocusNode(debugLabel: 'tv-form-save');
  int _tvEditingFieldCount = 0;

  @override
  void dispose() {
    _tvNameNode.dispose();
    _tvProtoOpenListNode.dispose();
    _tvProtoWebDavNode.dispose();
    _tvUrlNode.dispose();
    _tvDavHintNode.dispose();
    _tvUserNode.dispose();
    _tvPassNode.dispose();
    _tvPassVisNode.dispose();
    _tvTlsNode.dispose();
    _tvAdvNode.dispose();
    _tvRootNode.dispose();
    _tvTotpNode.dispose();
    _tvTotpVisNode.dispose();
    _tvCancelNode.dispose();
    _tvTestNode.dispose();
    _tvSaveNode.dispose();
    super.dispose();
  }

  void _handleTvFieldEditingChanged(bool editing) {
    final next = editing
        ? _tvEditingFieldCount + 1
        : (_tvEditingFieldCount - 1).clamp(0, 99);
    if (next == _tvEditingFieldCount) return;
    _tvEditingFieldCount = next;
    widget.onFieldEditingChanged?.call(_tvEditingFieldCount > 0);
  }

  void _moveTvGridRow(
    List<List<FocusNode>> rows,
    int rowIndex,
    int colIndex,
    int deltaRow,
  ) {
    final nextRow = rowIndex + deltaRow;
    if (nextRow < 0 || nextRow >= rows.length) return;
    final targetRow = rows[nextRow];
    if (targetRow.isEmpty) return;
    final targetCol = colIndex.clamp(0, targetRow.length - 1);
    final target = targetRow[targetCol];
    if (target.context != null) {
      TvLinearFocusHelper.focusAndReveal(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final editHint = strings.tvPressOkToEdit;
    final editingHint = strings.tvPressBackWhenDone;
    final showDavHint =
        widget.serverType == ServerType.openList && widget.looksLikeWebDavUrl;
    final showOtp =
        widget.serverType == ServerType.openList && widget.showOtpField;
    final showTotp =
        widget.showAdvanced && widget.serverType == ServerType.openList;

    final rows = <List<FocusNode>>[
      <FocusNode>[_tvNameNode],
      <FocusNode>[_tvProtoOpenListNode, _tvProtoWebDavNode],
      <FocusNode>[_tvUrlNode],
      if (showDavHint) <FocusNode>[_tvDavHintNode],
      <FocusNode>[_tvUserNode],
      <FocusNode>[_tvPassNode, _tvPassVisNode],
      if (showOtp) <FocusNode>[widget.otpFocusNode],
      <FocusNode>[_tvTlsNode],
      <FocusNode>[_tvAdvNode],
      if (widget.showAdvanced) <FocusNode>[_tvRootNode],
      if (showTotp) <FocusNode>[_tvTotpNode, _tvTotpVisNode],
      <FocusNode>[
        if (widget.onCancel != null) _tvCancelNode,
        _tvTestNode,
        _tvSaveNode,
      ],
    ];

    int rowOf(FocusNode node) => rows.indexWhere((r) => r.contains(node));
    final actionsRow = rowOf(_tvSaveNode);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TvEditableField(
                  controller: widget.nameController,
                  focusNode: _tvNameNode,
                  autofocus: true,
                  label: strings.displayName,
                  hintText: strings.autoFilledFromHostIf,
                  icon: Icons.label_outline_rounded,
                  editHint: editHint,
                  editingHint: editingHint,
                  exitEditSignal: widget.exitEditSignal,
                  onEditingChanged: _handleTvFieldEditingChanged,
                  clampUp: true,
                  clampLeft: true,
                  clampRight: true,
                  onMoveDown: () =>
                      _moveTvGridRow(rows, rowOf(_tvNameNode), 0, 1),
                ),
                const SizedBox(height: 10),
                _buildProtocolRow(rows, rowOf(_tvProtoOpenListNode)),
                const SizedBox(height: 10),
                _buildUrlAndDavSection(
                  rows: rows,
                  urlRow: rowOf(_tvUrlNode),
                  davHintRow: showDavHint ? rowOf(_tvDavHintNode) : -1,
                  showDavHint: showDavHint,
                  editHint: editHint,
                  editingHint: editingHint,
                ),
                const SizedBox(height: 10),
                _buildCredentialsSection(
                  rows: rows,
                  userRow: rowOf(_tvUserNode),
                  passRow: rowOf(_tvPassNode),
                  otpRow: showOtp ? rowOf(widget.otpFocusNode) : -1,
                  showOtp: showOtp,
                  editHint: editHint,
                  editingHint: editingHint,
                ),
                const SizedBox(height: 10),
                _buildTlsAndAdvancedSection(
                  rows: rows,
                  tlsRow: rowOf(_tvTlsNode),
                  advRow: rowOf(_tvAdvNode),
                  rootRow: widget.showAdvanced ? rowOf(_tvRootNode) : -1,
                  totpRow: showTotp ? rowOf(_tvTotpNode) : -1,
                  showTotp: showTotp,
                  editHint: editHint,
                  editingHint: editingHint,
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
        Divider(height: 1, color: Colors.white.withValues(alpha: 0.10)),
        if (widget.testMessage != null) ...[
          const SizedBox(height: 10),
          _buildTestBanner(),
        ],
        const SizedBox(height: 12),
        _buildActionButtons(
          rows: rows,
          actionsRow: actionsRow,
          actionNodes: rows[actionsRow],
        ),
      ],
    );
  }

  Widget _buildProtocolRow(List<List<FocusNode>> rows, int protoRow) {
    final strings = widget.strings;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _buildProtocolChip(
                focusNode: _tvProtoOpenListNode,
                icon: Icons.cloud_outlined,
                label: 'OpenList',
                selected: widget.serverType == ServerType.openList,
                onMoveUp: () => _moveTvGridRow(rows, protoRow, 0, -1),
                onMoveDown: () => _moveTvGridRow(rows, protoRow, 0, 1),
                onMoveRight: () =>
                    TvLinearFocusHelper.focusAndReveal(_tvProtoWebDavNode),
                clampLeft: true,
                onPressed: () =>
                    widget.onServerTypeChanged(ServerType.openList),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildProtocolChip(
                focusNode: _tvProtoWebDavNode,
                icon: Icons.dns_outlined,
                label: 'WebDAV',
                selected: widget.serverType == ServerType.webDav,
                onMoveUp: () => _moveTvGridRow(rows, protoRow, 1, -1),
                onMoveDown: () => _moveTvGridRow(rows, protoRow, 1, 1),
                onMoveLeft: () =>
                    TvLinearFocusHelper.focusAndReveal(_tvProtoOpenListNode),
                clampRight: true,
                onPressed: () => widget.onServerTypeChanged(ServerType.webDav),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            widget.serverType == ServerType.openList
                ? strings.recommendedNativeServerSearchPagination
                : strings.universalCompatibleWithOpenlistDav,
            style: const TextStyle(
              color: CinemaPalette.textSecondary,
              fontSize: 13,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProtocolChip({
    required FocusNode focusNode,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onMoveUp,
    required VoidCallback onMoveDown,
    required VoidCallback onPressed,
    VoidCallback? onMoveLeft,
    VoidCallback? onMoveRight,
    bool clampLeft = false,
    bool clampRight = false,
  }) {
    return TvFocusableSurface(
      focusNode: focusNode,
      height: 44,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: selected
          ? AppTheme.seed.withValues(alpha: 0.28)
          : TvPalette.fieldSurface,
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
      borderColor: selected
          ? AppTheme.focusRing.withValues(alpha: 0.65)
          : Colors.white.withValues(alpha: 0.16),
      focusedBorderColor: Colors.white,
      focusedGlow: true,
      selected: selected,
      onMoveUp: onMoveUp,
      onMoveDown: onMoveDown,
      onMoveLeft: onMoveLeft,
      onMoveRight: onMoveRight,
      clampLeft: clampLeft,
      clampRight: clampRight,
      onPressed: onPressed,
      builder: (context, focused) => Row(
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
          Text(
            label,
            style: TextStyle(
              color: focused || selected
                  ? Colors.white
                  : CinemaPalette.textSecondary,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUrlAndDavSection({
    required List<List<FocusNode>> rows,
    required int urlRow,
    required int davHintRow,
    required bool showDavHint,
    required String editHint,
    required String editingHint,
  }) {
    final strings = widget.strings;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvEditableField(
          controller: widget.baseUrlController,
          focusNode: _tvUrlNode,
          label: strings.baseUrl,
          hintText: widget.serverType == ServerType.openList
              ? 'https://nas.example.com/openlist'
              : 'https://nas.example.com/dav',
          icon: Icons.link_rounded,
          keyboardType: TextInputType.url,
          editHint: editHint,
          editingHint: editingHint,
          exitEditSignal: widget.exitEditSignal,
          onEditingChanged: _handleTvFieldEditingChanged,
          onChanged: (_) => widget.onBaseUrlChanged(),
          clampLeft: true,
          clampRight: true,
          onMoveUp: () => _moveTvGridRow(rows, urlRow, 0, -1),
          onMoveDown: () => _moveTvGridRow(rows, urlRow, 0, 1),
        ),
        if (showDavHint) ...[
          const SizedBox(height: 8),
          TvFocusableSurface(
            focusNode: _tvDavHintNode,
            height: 40,
            borderRadius: 10,
            borderWidth: 2,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            backgroundColor: AppTheme.focusRing.withValues(alpha: 0.14),
            focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.30),
            borderColor: AppTheme.focusRing.withValues(alpha: 0.45),
            focusedBorderColor: Colors.white,
            onMoveUp: () => _moveTvGridRow(rows, davHintRow, 0, -1),
            onMoveDown: () => _moveTvGridRow(rows, davHintRow, 0, 1),
            clampLeft: true,
            clampRight: true,
            onPressed: () {
              widget.onSwitchToWebDav();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _tvUrlNode.context != null) {
                  TvLinearFocusHelper.focusAndReveal(_tvUrlNode);
                }
              });
            },
            builder: (context, focused) => Row(
              children: [
                const Icon(
                  Icons.auto_fix_high_rounded,
                  size: 16,
                  color: AppTheme.focusRing,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    strings.detectedDavPathSwitchTo,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCredentialsSection({
    required List<List<FocusNode>> rows,
    required int userRow,
    required int passRow,
    required int otpRow,
    required bool showOtp,
    required String editHint,
    required String editingHint,
  }) {
    final strings = widget.strings;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvEditableField(
          controller: widget.usernameController,
          focusNode: _tvUserNode,
          label: strings.username,
          hintText: strings.optionalForPublicSites,
          icon: Icons.person_outline_rounded,
          editHint: editHint,
          editingHint: editingHint,
          exitEditSignal: widget.exitEditSignal,
          onEditingChanged: _handleTvFieldEditingChanged,
          onChanged: (_) => widget.onUsernameChanged(),
          clampLeft: true,
          clampRight: true,
          onMoveUp: () => _moveTvGridRow(rows, userRow, 0, -1),
          onMoveDown: () => _moveTvGridRow(rows, userRow, 0, 1),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: TvEditableField(
                controller: widget.passwordController,
                focusNode: _tvPassNode,
                label: strings.password,
                hintText: strings.password,
                icon: Icons.lock_outline_rounded,
                obscureText: widget.obscurePassword,
                editHint: editHint,
                editingHint: editingHint,
                exitEditSignal: widget.exitEditSignal,
                onEditingChanged: _handleTvFieldEditingChanged,
                onChanged: (_) => widget.onPasswordChanged(),
                clampLeft: true,
                onMoveUp: () => _moveTvGridRow(rows, passRow, 0, -1),
                onMoveDown: () => _moveTvGridRow(rows, passRow, 0, 1),
                onMoveRight: () =>
                    TvLinearFocusHelper.focusAndReveal(_tvPassVisNode),
              ),
            ),
            const SizedBox(width: 8),
            _buildVisibilityButton(
              focusNode: _tvPassVisNode,
              obscured: widget.obscurePassword,
              onMoveUp: () => _moveTvGridRow(rows, passRow, 1, -1),
              onMoveDown: () => _moveTvGridRow(rows, passRow, 1, 1),
              onMoveLeft: () => TvLinearFocusHelper.focusAndReveal(_tvPassNode),
              onPressed: widget.onTogglePasswordVisibility,
            ),
          ],
        ),
        if (showOtp) ...[
          const SizedBox(height: 10),
          TvEditableField(
            controller: widget.otpCodeController,
            focusNode: widget.otpFocusNode,
            label: strings.twoFactorCodeLabel,
            hintText: strings.twoFactorCodeHint,
            icon: Icons.verified_user_outlined,
            keyboardType: TextInputType.number,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(RegExp(r'[0-9\s]')),
              LengthLimitingTextInputFormatter(8),
            ],
            editHint: editHint,
            editingHint: editingHint,
            exitEditSignal: widget.exitEditSignal,
            onEditingChanged: _handleTvFieldEditingChanged,
            clampLeft: true,
            clampRight: true,
            onMoveUp: () => _moveTvGridRow(rows, otpRow, 0, -1),
            onMoveDown: () => _moveTvGridRow(rows, otpRow, 0, 1),
          ),
        ],
      ],
    );
  }

  Widget _buildVisibilityButton({
    required FocusNode focusNode,
    required bool obscured,
    required VoidCallback onMoveUp,
    required VoidCallback onMoveDown,
    required VoidCallback onMoveLeft,
    required VoidCallback onPressed,
  }) {
    final strings = widget.strings;
    return TvFocusableSurface(
      focusNode: focusNode,
      width: 52,
      height: 58,
      borderRadius: 14,
      borderWidth: 2.2,
      tooltip: obscured ? strings.showPassword : strings.hidePassword,
      backgroundColor: TvPalette.fieldSurface,
      focusedBackgroundColor: TvPalette.fieldFocusedSurface,
      borderColor: Colors.white.withValues(alpha: 0.16),
      focusedBorderColor: AppTheme.focusRing,
      onMoveUp: onMoveUp,
      onMoveDown: onMoveDown,
      onMoveLeft: onMoveLeft,
      clampRight: true,
      onPressed: onPressed,
      builder: (context, focused) => Center(
        child: Icon(
          obscured ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          size: 20,
          color: focused ? AppTheme.focusRing : TvPalette.textSecondary,
        ),
      ),
    );
  }

  Widget _buildTlsAndAdvancedSection({
    required List<List<FocusNode>> rows,
    required int tlsRow,
    required int advRow,
    required int rootRow,
    required int totpRow,
    required bool showTotp,
    required String editHint,
    required String editingHint,
  }) {
    final strings = widget.strings;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTlsToggleRow(rows, tlsRow),
        const SizedBox(height: 8),
        _buildAdvancedToggleRow(rows, advRow),
        if (widget.showAdvanced) ...[
          const SizedBox(height: 10),
          TvEditableField(
            controller: widget.rootPathController,
            focusNode: _tvRootNode,
            label: strings.startingRootPath,
            hintText: '/',
            icon: Icons.folder_open_outlined,
            editHint: editHint,
            editingHint: editingHint,
            exitEditSignal: widget.exitEditSignal,
            onEditingChanged: _handleTvFieldEditingChanged,
            clampLeft: true,
            clampRight: true,
            onMoveUp: () => _moveTvGridRow(rows, rootRow, 0, -1),
            onMoveDown: () => _moveTvGridRow(rows, rootRow, 0, 1),
          ),
          if (showTotp) ...[
            const SizedBox(height: 10),
            _buildTotpRow(
              rows: rows,
              totpRow: totpRow,
              editHint: editHint,
              editingHint: editingHint,
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildTlsToggleRow(List<List<FocusNode>> rows, int tlsRow) {
    return TvFocusableSurface(
      focusNode: _tvTlsNode,
      height: 48,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: TvPalette.fieldSurface,
      focusedBackgroundColor: TvPalette.fieldFocusedSurface,
      borderColor: Colors.white.withValues(alpha: 0.14),
      focusedBorderColor: AppTheme.focusRing,
      onMoveUp: () => _moveTvGridRow(rows, tlsRow, 0, -1),
      onMoveDown: () => _moveTvGridRow(rows, tlsRow, 0, 1),
      clampLeft: true,
      clampRight: true,
      onPressed: widget.onToggleAllowInsecureTls,
      builder: (context, focused) => Row(
        children: [
          Icon(
            Icons.verified_user_outlined,
            size: 18,
            color: focused ? AppTheme.focusRing : TvPalette.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.strings.allowInsecureTls,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IgnorePointer(
            child: ExcludeFocus(
              child: Switch(
                value: widget.allowInsecureTls,
                onChanged: (_) {},
                activeThumbColor: AppTheme.focusRing,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedToggleRow(List<List<FocusNode>> rows, int advRow) {
    return TvFocusableSurface(
      focusNode: _tvAdvNode,
      height: 42,
      borderRadius: 12,
      borderWidth: 2,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      backgroundColor: Colors.white.withValues(alpha: 0.04),
      focusedBackgroundColor: TvPalette.fieldFocusedSurface,
      borderColor: Colors.white.withValues(alpha: 0.12),
      focusedBorderColor: AppTheme.focusRing,
      onMoveUp: () => _moveTvGridRow(rows, advRow, 0, -1),
      onMoveDown: () => _moveTvGridRow(rows, advRow, 0, 1),
      clampLeft: true,
      clampRight: true,
      onPressed: widget.onToggleAdvanced,
      builder: (context, focused) => Row(
        children: [
          Icon(
            widget.showAdvanced
                ? Icons.expand_less_rounded
                : Icons.expand_more_rounded,
            size: 20,
            color: focused ? AppTheme.focusRing : CinemaPalette.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.strings.advancedRootPath,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: focused ? Colors.white : CinemaPalette.textSecondary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTotpRow({
    required List<List<FocusNode>> rows,
    required int totpRow,
    required String editHint,
    required String editingHint,
  }) {
    final strings = widget.strings;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: TvEditableField(
            controller: widget.totpSecretController,
            focusNode: _tvTotpNode,
            label: strings.twoFactorTotpSecretLabel,
            hintText: strings.twoFactorTotpSecretHint,
            icon: Icons.key_outlined,
            obscureText: widget.obscureTotpSecret,
            editHint: editHint,
            editingHint: editingHint,
            exitEditSignal: widget.exitEditSignal,
            onEditingChanged: _handleTvFieldEditingChanged,
            onChanged: (_) => widget.onTotpChanged(),
            clampLeft: true,
            onMoveUp: () => _moveTvGridRow(rows, totpRow, 0, -1),
            onMoveDown: () => _moveTvGridRow(rows, totpRow, 0, 1),
            onMoveRight: () =>
                TvLinearFocusHelper.focusAndReveal(_tvTotpVisNode),
          ),
        ),
        const SizedBox(width: 8),
        _buildVisibilityButton(
          focusNode: _tvTotpVisNode,
          obscured: widget.obscureTotpSecret,
          onMoveUp: () => _moveTvGridRow(rows, totpRow, 1, -1),
          onMoveDown: () => _moveTvGridRow(rows, totpRow, 1, 1),
          onMoveLeft: () => TvLinearFocusHelper.focusAndReveal(_tvTotpNode),
          onPressed: widget.onToggleTotpVisibility,
        ),
      ],
    );
  }

  Widget _buildTestBanner() {
    final accent = widget.testSucceeded == true
        ? OrbisPalettes.successDark
        : OrbisPalettes.dangerDark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.60)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            widget.testSucceeded == true
                ? Icons.check_circle_outline_rounded
                : Icons.error_outline_rounded,
            size: 18,
            color: accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.testMessage!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13.5,
                height: 1.38,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons({
    required List<List<FocusNode>> rows,
    required int actionsRow,
    required List<FocusNode> actionNodes,
  }) {
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 10,
      runSpacing: 8,
      children: [
        if (widget.onCancel != null)
          TvFocusableSurface(
            focusNode: _tvCancelNode,
            enabled: !widget.busy,
            borderRadius: 12,
            borderWidth: 2.2,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            backgroundColor: Colors.white.withValues(alpha: 0.06),
            focusedBackgroundColor: Colors.white.withValues(alpha: 0.16),
            borderColor: Colors.white.withValues(alpha: 0.16),
            focusedBorderColor: Colors.white,
            onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
              e,
              current: _tvCancelNode,
              nodes: actionNodes,
              onMoveUp: () => _moveTvGridRow(rows, actionsRow, 0, -1),
              clampHorizontal: true,
              clampDown: true,
            ),
            onPressed: widget.busy ? null : widget.onCancel,
            builder: (context, focused) => Text(
              widget.strings.cancel,
              style: TextStyle(
                color: focused ? Colors.white : CinemaPalette.textSecondary,
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        _buildTestButton(
          rows: rows,
          actionsRow: actionsRow,
          actionNodes: actionNodes,
        ),
        _buildSaveButton(
          rows: rows,
          actionsRow: actionsRow,
          actionNodes: actionNodes,
        ),
      ],
    );
  }

  Widget _buildTestButton({
    required List<List<FocusNode>> rows,
    required int actionsRow,
    required List<FocusNode> actionNodes,
  }) {
    return TvFocusableSurface(
      focusNode: _tvTestNode,
      enabled: !widget.busy,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      backgroundColor: Colors.white.withValues(alpha: 0.08),
      focusedBackgroundColor: AppTheme.focusRing.withValues(alpha: 0.24),
      borderColor: Colors.white.withValues(alpha: 0.22),
      focusedBorderColor: Colors.white,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: _tvTestNode,
        nodes: actionNodes,
        onMoveUp: () => _moveTvGridRow(
          rows,
          actionsRow,
          actionNodes.indexOf(_tvTestNode),
          -1,
        ),
        clampHorizontal: true,
        clampDown: true,
      ),
      onPressed: widget.busy ? null : widget.onTestConnection,
      builder: (context, focused) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.busy)
            const SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppTheme.focusRing,
              ),
            )
          else
            Icon(
              Icons.wifi_tethering_rounded,
              size: 18,
              color: focused ? Colors.white : AppTheme.focusRing,
            ),
          const SizedBox(width: 8),
          Text(
            widget.strings.testConnection,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSaveButton({
    required List<List<FocusNode>> rows,
    required int actionsRow,
    required List<FocusNode> actionNodes,
  }) {
    return TvFocusableSurface(
      focusNode: _tvSaveNode,
      enabled: !widget.busy,
      borderRadius: 12,
      borderWidth: 2.2,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      backgroundColor: AppTheme.focusRing.withValues(alpha: 0.28),
      focusedBackgroundColor: AppTheme.focusRing,
      borderColor: AppTheme.focusRing.withValues(alpha: 0.72),
      focusedBorderColor: Colors.white,
      focusedGlow: true,
      onDirectionalKey: (e) => TvLinearFocusHelper.handleRowKey(
        e,
        current: _tvSaveNode,
        nodes: actionNodes,
        onMoveUp: () => _moveTvGridRow(
          rows,
          actionsRow,
          actionNodes.indexOf(_tvSaveNode),
          -1,
        ),
        clampHorizontal: true,
        clampDown: true,
      ),
      onPressed: widget.busy ? null : widget.onSave,
      builder: (context, focused) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.check_rounded,
            size: 18,
            color: focused ? TvPalette.canvas : Colors.white,
          ),
          const SizedBox(width: 7),
          Text(
            widget.saveLabel ?? widget.strings.save,
            style: TextStyle(
              color: focused ? TvPalette.canvas : Colors.white,
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
