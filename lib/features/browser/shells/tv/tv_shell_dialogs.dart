part of '../tv_shell.dart';

/// TV search dialog, server picker, and LAN QR pairing dialog.
extension _TvShellDialogs on _TvShellState {
  Future<void> _openSearchDialog(
    BuildContext context,
    AppStrings strings,
    BrowserState state,
  ) async {
    final controller = TextEditingController(text: state.searchKeyword);
    final keyword = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        title: Row(
          children: [
            const Icon(Icons.search_rounded, color: AppTheme.focusRing),
            const SizedBox(width: 10),
            Text(
              strings.l10n.searchMediaLibrary,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: TextField(
            controller: controller,
            autofocus: true,
            cursorColor: AppTheme.focusRing,
            style: const TextStyle(color: Colors.white, fontSize: 16),
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0xFF0B1220),
              hintText: strings.l10n.typeMovieOrAnimeTitle,
              hintStyle: const TextStyle(color: Colors.white60),
              prefixIcon: const Icon(Icons.search, color: Colors.white70),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: Colors.white.withValues(alpha: 0.28),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: AppTheme.focusRing,
                  width: 2,
                ),
              ),
            ),
            onSubmitted: (val) => Navigator.of(dialogCtx).pop(val.trim()),
          ),
        ),
        actions: [
          if (state.isSearching)
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(''),
              child: Text(strings.l10n.clear2),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogCtx).pop(controller.text.trim()),
            child: Text(strings.l10n.search2),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || keyword == null) return;
    if (keyword.isEmpty) {
      await ref.read(browserProvider.notifier).clearSearch();
    } else {
      _updateState(() => _selectedBucket = 'ALL');
      await ref.read(browserProvider.notifier).search(keyword);
    }
  }


  Future<void> _openPairingDialog(
    BuildContext context,
    AppStrings strings,
  ) async {
    final repository = ref.read(coreRepositoryProvider);
    var pairingStarted = false;
    try {
      final session = await repository.startTvPairing();
      pairingStarted = true;
      if (!context.mounted) return;
      final pairingUrl = localizedTvPairingUrl(session.url, isZh: strings.isZh);
      var paired = await showDialog<ServerConfig>(
        context: context,
        builder: (_) => TvQrPairingDialog(
          pairingUrl: pairingUrl,
          pin: session.pin,
          isZh: strings.isZh,
          pollPairedServer: repository.takePairedTvServer,
        ),
      );
      paired ??= await repository.takePairedTvServer();
      if (!mounted || paired == null) return;
      // Persist via ServerListNotifier so the password is stored in OS Keychain
      // instead of plaintext SQLite, and switch to the newly paired site.
      await ref.read(serverListProvider.notifier).save(paired);
      if (!mounted) return;
      await ref.read(browserProvider.notifier).load(path: '/');
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.l10n.couldNotStartPairingServer(error),
          ),
        ),
      );
    } finally {
      if (pairingStarted) {
        unawaited(repository.stopTvPairing().catchError((_) {}));
      }
    }
  }

  Future<void> _openSitePicker(
    BuildContext context,
    List<ServerConfig> servers,
    String? activeId,
    AppStrings strings,
  ) async {
    if (servers.isEmpty) {
      await _openPairingDialog(context, strings);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF141B29),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
        ),
        title: Text(
          strings.l10n.switchMediaServer,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 22,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final server in servers)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: server.id == activeId
                              ? AppTheme.focusRing
                              : Colors.white.withValues(alpha: 0.08),
                          width: 1.5,
                        ),
                      ),
                      tileColor: server.id == activeId
                          ? AppTheme.focusRing.withValues(alpha: 0.16)
                          : Colors.white.withValues(alpha: 0.04),
                      leading: Icon(
                        server.serverType == ServerType.openList
                            ? Icons.cloud_outlined
                            : Icons.storage_rounded,
                        color: server.id == activeId
                            ? AppTheme.focusRing
                            : Colors.white70,
                      ),
                      title: Text(
                        server.name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      subtitle: Text(
                        server.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12.5,
                        ),
                      ),
                      trailing: server.id == activeId
                          ? const Icon(
                              Icons.check_circle_rounded,
                              color: AppTheme.focusRing,
                            )
                          : null,
                      onTap: () {
                        ref
                            .read(activeServerIdProvider.notifier)
                            .select(server.id);
                        Navigator.of(dialogContext).pop();
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

}

/// Interactive LAN QR Pairing dialog displayed on Android TV.
class TvQrPairingDialog extends StatefulWidget {
  /// Creates the pairing dialog.
  const TvQrPairingDialog({
    required this.pairingUrl,
    required this.pin,
    this.isZh = false,
    this.pollPairedServer,
    super.key,
  });

  /// Ephemeral LAN URL hosted by Rust `PairingServer`.
  final String pairingUrl;

  /// One-time 6-digit PIN verified by `PairingServer`.
  final String pin;

  /// Whether to render Simplified Chinese copy.
  final bool isZh;

  /// Optional poller returning the newly pushed site so the dialog closes
  /// automatically once pairing completes on the phone.
  final Future<ServerConfig?> Function()? pollPairedServer;

  @override
  State<TvQrPairingDialog> createState() => _TvQrPairingDialogState();
}

class _TvQrPairingDialogState extends State<TvQrPairingDialog> {
  Timer? _pollTimer;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    final poller = widget.pollPairedServer;
    if (poller != null) {
      _pollTimer = Timer.periodic(const Duration(milliseconds: 800), (_) async {
        if (!mounted || _polling) return;
        _polling = true;
        try {
          final paired = await poller();
          if (mounted && paired != null) {
            _pollTimer?.cancel();
            Navigator.of(context).pop(paired);
          }
        } catch (_) {
          // Ignore transient poll errors until dialog closes.
        } finally {
          _polling = false;
        }
      });
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isZh = widget.isZh;
    final pin = widget.pin;
    final pairingUrl = widget.pairingUrl;
    final theme = Theme.of(context);
    final formattedPin = pin.length == 6
        ? '${pin.substring(0, 3)} ${pin.substring(3)}'
        : pin;
    return AlertDialog(
      backgroundColor: const Color(0xFF141B29),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
      ),
      title: Row(
        children: [
          const Icon(Icons.qr_code_scanner_rounded, color: AppTheme.focusRing),
          const SizedBox(width: 10),
          Text(
            AppStrings.l10nFor(isZh).scanToPairWithPhone,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Row(
          children: [
            ScannableQrCode(data: pairingUrl, size: 164),
            const SizedBox(width: 22),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppStrings.l10nFor(isZh).msg1ConnectPhoneToThe,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: Colors.white70,
                      height: 1.55,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppStrings.l10nFor(isZh).oneTimePin,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.white70,
                      letterSpacing: 1.2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    formattedPin,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      color: AppTheme.focusRing,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 4,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    pairingUrl,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(AppStrings.l10nFor(isZh).close),
        ),
      ],
    );
  }
}

/// Horizontal D-pad focusable quick-index strip (`ALL`, `#`, `A`..`Z`)
/// using natural Pinyin + Japanese Kana Romaji bucketing for large libraries.
