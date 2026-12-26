import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/platform/desktop_external_drop_bridge.dart';
import 'package:orbis/core/platform/local_path_boundary.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/local_openlist_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/controllers/browser_entry_actions.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_drag_drop.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_file_undo.dart';
import 'package:orbis/features/browser/shells/desktop/desktop_pane_action_coordinator.dart';
import 'package:orbis/l10n/app_localizations.dart';
import 'package:orbis/src/rust/models.dart';

/// Resolved target pane metadata for an OS external drag-and-drop operation.
class ExternalDropTargetSpec {
  /// Creates a target pane specification.
  const ExternalDropTargetSpec({
    required this.paneId,
    required this.serverId,
    required this.dirPath,
    required this.accepted,
    required this.isLocal,
    required this.targetLabel,
  });

  /// Primary (left) or secondary (right) pane.
  final BrowserPaneId paneId;

  /// Target server ID (`kLocalServerId` or remote site ID).
  final String? serverId;

  /// Normalized target virtual directory path.
  final String dirPath;

  /// True when the pane can currently accept dropped external files/folders.
  final bool accepted;

  /// True when dropping into Local Storage (copy) vs remote site (upload).
  final bool isLocal;

  /// Human-readable folder label for the drop overlay banner.
  final String targetLabel;
}

/// Pure hit-test resolving whether a logical window coordinate [point] targets
/// the secondary Split View pane or the primary pane.
BrowserPaneId resolveExternalDropPane({
  required Offset? point,
  required bool showSplit,
  required Rect? primaryBounds,
  required Rect? secondaryBounds,
}) {
  if (showSplit && point != null && secondaryBounds != null) {
    if (secondaryBounds.contains(point)) {
      return BrowserPaneId.secondary;
    }
  }
  if (point != null && primaryBounds != null && primaryBounds.contains(point)) {
    return BrowserPaneId.primary;
  }
  if (showSplit && point != null && secondaryBounds != null) {
    if (point.dx >= secondaryBounds.left) {
      return BrowserPaneId.secondary;
    }
  }
  return BrowserPaneId.primary;
}

/// Evaluates whether [paneId] can accept external OS file/folder drops.
ExternalDropTargetSpec evaluateExternalDropTarget({
  required WidgetRef ref,
  required BrowserPaneId paneId,
  required bool primaryInFiles,
  required AppLocalizations strings,
}) {
  final isPrimary = paneId == BrowserPaneId.primary;
  if (isPrimary && !primaryInFiles) {
    return ExternalDropTargetSpec(
      paneId: paneId,
      serverId: null,
      dirPath: '/',
      accepted: false,
      isLocal: false,
      targetLabel: strings.home,
    );
  }
  final serverId = ref.read(paneServerIdProvider(paneId));
  final paneState = ref.read(directoryPaneProvider(paneId));
  final dirPath = normalizeBoundaryPath(paneState.path);
  final targetLabel = dirPath == '/'
      ? strings.home
      : dirPath.split('/').where((s) => s.isNotEmpty).lastOrNull ?? dirPath;
  if (serverId == null) {
    return ExternalDropTargetSpec(
      paneId: paneId,
      serverId: null,
      dirPath: dirPath,
      accepted: false,
      isLocal: false,
      targetLabel: targetLabel,
    );
  }
  if (serverId == kLocalOpenListServerId &&
      !ref.read(localOpenListProvider).isRunning) {
    return ExternalDropTargetSpec(
      paneId: paneId,
      serverId: serverId,
      dirPath: dirPath,
      accepted: false,
      isLocal: false,
      targetLabel: targetLabel,
    );
  }
  if (isWindowsVirtualLocalRoot(serverId: serverId, path: dirPath)) {
    return ExternalDropTargetSpec(
      paneId: paneId,
      serverId: serverId,
      dirPath: dirPath,
      accepted: false,
      isLocal: true,
      targetLabel: targetLabel,
    );
  }
  final AccountPermissions perms = ref.read(
    paneDirectoryPermissionsProvider(paneId),
  );
  final isLocal = serverId == kLocalServerId;
  final accepted = perms.canWrite;
  return ExternalDropTargetSpec(
    paneId: paneId,
    serverId: serverId,
    dirPath: dirPath,
    accepted: accepted,
    isLocal: isLocal,
    targetLabel: targetLabel,
  );
}

/// Executes an OS external drop of [rawUris] into [target], routing files and
/// folders through [BrowserEntryActions.transferGroupsWithConflictResolution]
/// for both remote uploads and `__local__` local copies.
Future<void> handleExternalDropUris({
  required BuildContext context,
  required WidgetRef ref,
  required List<String> rawUris,
  required ExternalDropTargetSpec target,
  bool? isWindowsOverride,
}) async {
  final strings = ref.read(appLocalizationsProvider);
  final parsed = parseExternalDropUris(
    rawUris,
    isWindowsOverride: isWindowsOverride,
  );
  if (parsed.paths.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(strings.dropExternalUnsupported)));
    }
    return;
  }
  final dstServerId = target.serverId;
  if (!target.accepted || dstServerId == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.dropExternalReadOnly)));
    }
    return;
  }

  final entriesByDir = <String, List<String>>{};
  for (final hostPath in parsed.paths) {
    final split = BrowserEntryActions.splitLocalPathForUpload(
      hostPath,
      allowTrailingSeparator: true,
    );
    if (split == null) continue;
    final list = entriesByDir.putIfAbsent(split.srcDir, () => <String>[]);
    if (!list.contains(split.name)) {
      list.add(split.name);
    }
  }
  if (entriesByDir.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(strings.dropExternalUnsupported)));
    }
    return;
  }

  final undoNotifier = ref.read(desktopFileUndoProvider.notifier);
  final repo = ref.read(coreRepositoryProvider);
  final outcome =
      await BrowserEntryActions.transferGroupsWithConflictResolution(
        context,
        ref,
        srcServerId: kLocalServerId,
        entriesByDir: entriesByDir,
        dstServerId: dstServerId,
        dstDir: target.dirPath,
        isMove: false,
        openTransferDrawer: !target.isLocal,
        paneId: target.paneId,
      );
  if (outcome.cancelled || outcome.hasError) {
    if (parsed.rejectedCount > 0 && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.dropExternalSkippedUnsupported(parsed.rejectedCount),
          ),
        ),
      );
    }
    return;
  }
  if (outcome.executedCount == 0 && outcome.skippedCount > 0) {
    if (context.mounted) {
      final skippedMsg = strings.conflictAllSkipped(outcome.skippedCount);
      final combined = parsed.rejectedCount > 0
          ? '$skippedMsg · ${strings.dropExternalSkippedUnsupported(parsed.rejectedCount)}'
          : skippedMsg;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(combined)));
    }
    return;
  }

  final undoAction = target.isLocal
      ? await recordUndoableDesktopTransferWith(
          undoNotifier: undoNotifier,
          repo: repo,
          srcServerId: kLocalServerId,
          dstServerId: dstServerId,
          dstDir: target.dirPath,
          isMove: false,
          outcome: outcome,
        )
      : null;

  if (!context.mounted) return;
  final baseMessage = target.isLocal
      ? strings.copiedItemSHere(outcome.executedCount)
      : strings.queuedItemSForTransfer(outcome.executedCount);
  final message = parsed.rejectedCount > 0
      ? '$baseMessage · ${strings.dropExternalSkippedUnsupported(parsed.rejectedCount)}'
      : baseMessage;
  DesktopPaneActionCoordinator.showTransferOutcomeSnackBar(
    context,
    ref,
    message: message,
    undoAction: undoAction,
  );
}

/// Wraps the Desktop center split area to listen to native OS external drag-in
/// events, highlight the exact hovered pane (Left or Right in Split View), and
/// dispatch dropped files/folders via [handleExternalDropUris].
class DesktopExternalDropHost extends ConsumerStatefulWidget {
  /// Creates an external drop host around the desktop split area.
  const DesktopExternalDropHost({
    required this.showSplit,
    required this.primaryInFiles,
    required this.builder,
    super.key,
  });

  /// True when the secondary Split View pane is currently mounted.
  final bool showSplit;

  /// True when the primary pane is currently displaying the Files section.
  final bool primaryInFiles;

  /// Builds the split-area layout with attached pane keys and active hover
  /// overlay decorators for primary and secondary panes.
  final Widget Function(
    BuildContext context,
    GlobalKey primaryKey,
    GlobalKey secondaryKey,
    Widget Function(BrowserPaneId paneId, Widget child) wrapPane,
  )
  builder;

  @override
  ConsumerState<DesktopExternalDropHost> createState() =>
      _DesktopExternalDropHostState();
}

class _DesktopExternalDropHostState
    extends ConsumerState<DesktopExternalDropHost> {
  final GlobalKey _primaryKey = GlobalKey(debugLabel: 'ext-drop-primary');
  final GlobalKey _secondaryKey = GlobalKey(debugLabel: 'ext-drop-secondary');
  ExternalDropTargetSpec? _activeHover;

  @override
  void initState() {
    super.initState();
    DesktopExternalDropBridge.addListener(_onExternalDropEvent);
  }

  @override
  void dispose() {
    DesktopExternalDropBridge.removeListener(_onExternalDropEvent);
    super.dispose();
  }

  Rect? _boundsForKey(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx == null || !ctx.mounted) return null;
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    return topLeft & box.size;
  }

  ExternalDropTargetSpec _resolveTarget(Offset? position) {
    final paneId = resolveExternalDropPane(
      point: position,
      showSplit: widget.showSplit,
      primaryBounds: _boundsForKey(_primaryKey),
      secondaryBounds: widget.showSplit ? _boundsForKey(_secondaryKey) : null,
    );
    return evaluateExternalDropTarget(
      ref: ref,
      paneId: paneId,
      primaryInFiles: widget.primaryInFiles,
      strings: ref.read(appLocalizationsProvider),
    );
  }

  void _onExternalDropEvent(ExternalDropEvent event) {
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent == false) {
      if (_activeHover != null) {
        setState(() => _activeHover = null);
      }
      return;
    }
    switch (event.phase) {
      case ExternalDropPhase.enter:
      case ExternalDropPhase.update:
        final next = _resolveTarget(event.position);
        final prev = _activeHover;
        if (prev == null ||
            prev.paneId != next.paneId ||
            prev.accepted != next.accepted ||
            prev.targetLabel != next.targetLabel ||
            prev.isLocal != next.isLocal) {
          setState(() => _activeHover = next);
        }
      case ExternalDropPhase.leave:
        if (_activeHover != null) {
          setState(() => _activeHover = null);
        }
      case ExternalDropPhase.drop:
        final target = _resolveTarget(event.position);
        if (_activeHover != null) {
          setState(() => _activeHover = null);
        }
        unawaited(
          handleExternalDropUris(
            context: context,
            ref: ref,
            rawUris: event.rawUris,
            target: target,
          ).catchError((Object error) {
            if (kDebugMode) {
              debugPrint('DesktopExternalDropHost drop failed: $error');
            }
          }),
        );
    }
  }

  Widget _wrapPane(BrowserPaneId paneId, Widget child) {
    final hover = _activeHover;
    final showOverlay = hover != null && hover.paneId == paneId;
    if (!showOverlay) {
      return Stack(fit: StackFit.expand, children: [child]);
    }
    final scheme = Theme.of(context).colorScheme;
    final strings = ref.watch(appLocalizationsProvider);
    final accent = hover.accepted ? scheme.primary : scheme.error;
    final onAccent = hover.accepted ? scheme.onPrimary : scheme.onError;
    final label = !hover.accepted
        ? strings.dropExternalReadOnly
        : hover.isLocal
        ? strings.dropExternalHereToCopy(hover.targetLabel)
        : strings.dropExternalHereToUpload(hover.targetLabel);
    final icon = !hover.accepted
        ? Icons.block_rounded
        : hover.isLocal
        ? Icons.file_copy_outlined
        : Icons.cloud_upload_outlined;

    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.08),
                border: Border.all(
                  color: accent.withValues(alpha: 0.8),
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              ),
              child: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: const EdgeInsets.only(top: 64),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 16, color: onAccent),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: onAccent,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _primaryKey, _secondaryKey, _wrapPane);
}
