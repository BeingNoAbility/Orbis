import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/platform/shortcut_matcher.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/library_provider.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/platform/native_file_bridge.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/breadcrumb_bar.dart';
import 'package:orbis/features/browser/widgets/entry_artwork.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

/// Desktop file browser layout mode.
enum DesktopViewMode { details, grid }

class _BrowserTab {
  _BrowserTab({required this.id, required this.path, this.serverId});

  final int id;
  String? serverId;
  String path;

  String get label {
    if (path == '/' || path.isEmpty) return 'Home';
    final segs = path.split('/').where((s) => s.isNotEmpty).toList();
    return segs.isEmpty ? 'Home' : segs.last;
  }
}

/// Wide-window 2B Modern Frosted / Fluent Mica shell:
/// - Ambient Mica gradient canvas with floating frosted-glass panels
/// - Single-pass BackdropFilter ONLY on outer panes (never inside scrolling items)
/// - Details table (aligned columns) & Thumbnail Grid view toggle (D1)
/// - Collapsible right Inspector glass pane (D2)
/// - Editable breadcrumb address bar, upload button & bottom Status Bar (D4)
class DesktopShell extends ConsumerStatefulWidget {
  /// Creates the shell.
  const DesktopShell({required this.onOpenEntry, super.key});

  /// Opens a file entry (routed to the matching preview page).
  final void Function(FileEntry entry) onOpenEntry;

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode(debugLabel: 'desktop-search');
  final FocusNode _shellFocus = FocusNode(debugLabel: 'desktop-shell');
  final Set<String> _selectedPaths = <String>{};
  int? _lastAnchorIndex;
  String _lastPath = '/';
  DesktopViewMode _viewMode = DesktopViewMode.details;
  double _gridTileExtent = 184;
  bool _inspectorOpen = false;
  DateTime? _lastEntryMenuAt;
  String? _lastTappedPath;
  DateTime? _lastTapAt;
  int _speedLimitBps = 0;
  String _localFilter = '';
  final List<String> _navBackStack = <String>[];
  final List<String> _navForwardStack = <String>[];
  String _trackedNavPath = '/';
  int _nextTabId = 2;
  final List<_BrowserTab> _tabs = <_BrowserTab>[_BrowserTab(id: 1, path: '/')];
  int _activeTabIndex = 0;

  void _syncActiveTab(BrowserState state) {
    if (_activeTabIndex >= _tabs.length) {
      _activeTabIndex = _tabs.length - 1;
    }
    final active = _tabs[_activeTabIndex];
    active.path = state.path;
    active.serverId = ref.read(activeServerIdProvider);
  }

  void _openNewTab() {
    final current = _tabs[_activeTabIndex];
    setState(() {
      _tabs.add(
        _BrowserTab(id: _nextTabId++, serverId: current.serverId, path: '/'),
      );
      _activeTabIndex = _tabs.length - 1;
    });
    ref.read(browserProvider.notifier).navigateTo('/');
  }

  void _switchTab(int index) {
    if (index < 0 || index >= _tabs.length || index == _activeTabIndex) return;
    final target = _tabs[index];
    setState(() => _activeTabIndex = index);
    if (target.serverId != null &&
        target.serverId != ref.read(activeServerIdProvider)) {
      ref.read(activeServerIdProvider.notifier).select(target.serverId!);
    }
    ref.read(browserProvider.notifier).navigateTo(target.path);
  }

  void _closeTab(int index) {
    if (_tabs.length <= 1 || index < 0 || index >= _tabs.length) return;
    final wasActive = index == _activeTabIndex;
    setState(() {
      _tabs.removeAt(index);
      if (_activeTabIndex >= _tabs.length) {
        _activeTabIndex = _tabs.length - 1;
      } else if (index < _activeTabIndex) {
        _activeTabIndex -= 1;
      }
    });
    if (wasActive) {
      final target = _tabs[_activeTabIndex];
      if (target.serverId != null &&
          target.serverId != ref.read(activeServerIdProvider)) {
        ref.read(activeServerIdProvider.notifier).select(target.serverId!);
      }
      ref.read(browserProvider.notifier).navigateTo(target.path);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _shellFocus.dispose();
    super.dispose();
  }

  void _syncSelectionForState(BrowserState state) {
    if (state.path != _lastPath) {
      _lastPath = state.path;
      _selectedPaths.clear();
      _lastAnchorIndex = null;
      return;
    }
    final valid = state.entries.map((e) => e.path).toSet();
    _selectedPaths.removeWhere((p) => !valid.contains(p));
  }

  List<FileEntry> _selectedEntries(BrowserState state) {
    if (_selectedPaths.isEmpty) return const <FileEntry>[];
    return state.entries
        .where((entry) => _selectedPaths.contains(entry.path))
        .toList();
  }

  void _handleRowTap(BrowserState state, int index, FileEntry entry) {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    final ctrlOrMeta =
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight) ||
        keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight);
    final shift =
        keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);

    if (shift && _lastAnchorIndex != null) {
      final start = _lastAnchorIndex! < index ? _lastAnchorIndex! : index;
      final end = _lastAnchorIndex! > index ? _lastAnchorIndex! : index;
      setState(() {
        for (var i = start; i <= end && i < state.entries.length; i++) {
          _selectedPaths.add(state.entries[i].path);
        }
      });
      return;
    }

    if (ctrlOrMeta) {
      setState(() {
        if (!_selectedPaths.add(entry.path)) {
          _selectedPaths.remove(entry.path);
        }
        _lastAnchorIndex = index;
      });
      return;
    }

    final now = DateTime.now();
    final isDoubleClick =
        _lastTappedPath == entry.path &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!).inMilliseconds <= 380;
    if (isDoubleClick) {
      _lastTappedPath = null;
      _lastTapAt = null;
      _open(entry);
      return;
    }
    _lastTappedPath = entry.path;
    _lastTapAt = now;
    setState(() {
      _selectedPaths
        ..clear()
        ..add(entry.path);
      _lastAnchorIndex = index;
    });
  }

  void _selectAll(BrowserState state) {
    if (state.entries.isEmpty) return;
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(state.entries.map((e) => e.path));
      _lastAnchorIndex = 0;
    });
  }

  void _clearSelection() {
    if (_selectedPaths.isEmpty) return;
    setState(() {
      _selectedPaths.clear();
      _lastAnchorIndex = null;
    });
  }

  Future<void> _showContextMenu(
    BuildContext context,
    Offset globalPosition,
    FileEntry entry,
  ) async {
    _lastEntryMenuAt = DateTime.now();
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final position = RelativeRect.fromRect(
      Rect.fromPoints(globalPosition, globalPosition),
      Offset.zero & overlay.size,
    );
    final action = await showMenu<String>(
      context: context,
      position: position,
      popUpAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 80),
        reverseDuration: Duration(milliseconds: 60),
      ),
      items: () {
        final strings = ref.read(appStringsProvider);
        final activeServerId = ref.read(activeServerIdProvider);
        final clip = ref.read(remoteClipboardProvider);
        final canPasteHere =
            clip != null &&
            activeServerId != null &&
            clip.serverId == activeServerId;
        return <PopupMenuEntry<String>>[
          PopupMenuItem<String>(
            value: entry.isDir ? 'open' : 'preview',
            child: Text(entry.isDir ? strings.open : strings.preview),
          ),
          if (!entry.isDir)
            PopupMenuItem<String>(
              value: 'open_external',
              child: Text(strings.openExternalApp),
            ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'remote_copy',
            child: Text(strings.isZh ? '复制（站内）' : 'Copy (Remote)'),
          ),
          PopupMenuItem<String>(
            value: 'remote_cut',
            child: Text(strings.isZh ? '剪切（站内）' : 'Cut (Remote)'),
          ),
          if (canPasteHere)
            PopupMenuItem<String>(
              value: 'remote_paste',
              child: Text(
                strings.isZh
                    ? '粘贴到此处（${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项）'
                    : 'Paste Here (${clip.isCut ? 'Move' : 'Copy'} ${clip.names.length})',
              ),
            ),
          PopupMenuItem<String>(
            value: 'remote_move',
            child: Text(strings.isZh ? '移动到…' : 'Move to…'),
          ),
          const PopupMenuDivider(),
          if (!entry.isDir) ...[
            PopupMenuItem<String>(
              value: 'download',
              child: Text(strings.isZh ? '下载到…' : 'Download to…'),
            ),
            PopupMenuItem<String>(
              value: 'copy_file',
              child: Text(
                strings.isZh
                    ? '复制到电脑剪贴板 (Ctrl+C)'
                    : 'Copy to Computer Clipboard (Ctrl+C)',
              ),
            ),
            PopupMenuItem<String>(
              value: 'copy_link',
              child: Text(strings.copyProxyLink),
            ),
          ],
          if (entry.isDir)
            PopupMenuItem<String>(
              value: 'pin',
              child: Text(
                ref.read(libraryProvider).isFavorite(activeServerId, entry.path)
                    ? strings.unpinFromSidebar
                    : strings.pinToQuickAccess,
              ),
            ),
          PopupMenuItem<String>(value: 'inspect', child: Text(strings.inspect)),
          PopupMenuItem<String>(value: 'rename', child: Text(strings.rename)),
          PopupMenuItem<String>(value: 'delete', child: Text(strings.delete)),
        ];
      }(),
    );
    if (!context.mounted || action == null) return;
    if (action == 'open') {
      _open(entry);
    } else if (action == 'pin') {
      final serverId = ref.read(activeServerIdProvider);
      if (serverId != null) {
        ref
            .read(libraryProvider.notifier)
            .toggleFavorite(serverId: serverId, entry: entry);
      }
    } else if (action == 'inspect') {
      setState(() {
        _selectedPaths
          ..clear()
          ..add(entry.path);
        _inspectorOpen = true;
      });
    } else {
      await _handleAction(context, ref, entry, action);
    }
  }

  void _recordNavPath(String currentPath) {
    if (currentPath != _trackedNavPath) {
      _navBackStack.add(_trackedNavPath);
      if (_navBackStack.length > 40) _navBackStack.removeAt(0);
      _navForwardStack.clear();
      _trackedNavPath = currentPath;
    }
  }

  void _clearFilterState() {
    if (_search.text.isNotEmpty || _localFilter.isNotEmpty) {
      _search.clear();
      setState(() => _localFilter = '');
    }
    if (ref.read(browserProvider).isSearching) {
      ref.read(browserProvider.notifier).clearSearch();
    }
  }

  Future<void> _copySelectedFilesToOsClipboard(BrowserState state) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final files = _selectedEntries(state).where((e) => !e.isDir).toList();
    if (files.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '正在缓存 ${files.length} 个文件到剪贴板（详见右侧传输进度）…'
                : 'Caching ${files.length} file(s) to OS clipboard (see Transfers)…',
          ),
        ),
      );
    }
    try {
      final paths = <String>[];
      for (final file in files) {
        final local = await NativeFileBridge.cacheViaTransferQueue(
          ref: ref,
          serverId: serverId,
          entry: file,
        );
        paths.add(local);
      }
      final ok = await NativeFileBridge.copyFilesToOsClipboard(paths);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ok
                  ? (strings.isZh
                        ? '已复制 ${paths.length} 个文件，可直接 Ctrl+V 粘贴到电脑文件夹'
                        : 'Copied ${paths.length} file(s) to OS clipboard — paste anywhere')
                  : (strings.isZh
                        ? '文件已缓存，但写入系统剪贴板失败'
                        : 'Cached locally, but OS clipboard copy failed'),
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  void _navigateBack() {
    _clearFilterState();
    if (_navBackStack.isEmpty) {
      ref.read(browserProvider.notifier).goUp();
      return;
    }
    final prev = _navBackStack.removeLast();
    _navForwardStack.add(_trackedNavPath);
    _trackedNavPath = prev;
    ref.read(browserProvider.notifier).navigateTo(prev);
  }

  void _navigateForward() {
    _clearFilterState();
    if (_navForwardStack.isEmpty) return;
    final next = _navForwardStack.removeLast();
    _navBackStack.add(_trackedNavPath);
    _trackedNavPath = next;
    ref.read(browserProvider.notifier).navigateTo(next);
  }

  Future<void> _showBlankContextMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    final last = _lastEntryMenuAt;
    if (last != null && DateTime.now().difference(last).inMilliseconds < 250) {
      return;
    }
    final strings = ref.read(appStringsProvider);
    final settings = ref.read(appSettingsProvider);
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final position = RelativeRect.fromRect(
      Rect.fromPoints(globalPosition, globalPosition),
      Offset.zero & overlay.size,
    );
    final action = await showMenu<String>(
      context: context,
      position: position,
      popUpAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 80),
        reverseDuration: Duration(milliseconds: 60),
      ),
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'refresh',
          child: Row(
            children: [
              const Icon(Icons.refresh_rounded, size: 17),
              const SizedBox(width: 10),
              Text(strings.refresh),
            ],
          ),
        ),
        if (ref.read(remoteClipboardProvider) != null &&
            ref.read(remoteClipboardProvider)!.serverId ==
                ref.read(activeServerIdProvider))
          PopupMenuItem<String>(
            value: 'remote_paste',
            child: Row(
              children: [
                const Icon(Icons.content_paste_rounded, size: 17),
                const SizedBox(width: 10),
                Text(
                  strings.isZh
                      ? '粘贴到此处（${ref.read(remoteClipboardProvider)!.isCut ? '移动' : '复制'} ${ref.read(remoteClipboardProvider)!.names.length} 项）'
                      : 'Paste Here (${ref.read(remoteClipboardProvider)!.isCut ? 'Move' : 'Copy'} ${ref.read(remoteClipboardProvider)!.names.length})',
                ),
              ],
            ),
          ),
        PopupMenuItem<String>(
          value: 'new_folder',
          child: Row(
            children: [
              const Icon(Icons.create_new_folder_outlined, size: 17),
              const SizedBox(width: 10),
              Text(strings.newFolder),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'upload',
          child: Row(
            children: [
              const Icon(Icons.upload_file_outlined, size: 17),
              const SizedBox(width: 10),
              Text(strings.uploadFile),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'toggle_view',
          child: Row(
            children: [
              Icon(
                _viewMode == DesktopViewMode.details
                    ? Icons.grid_view_outlined
                    : Icons.view_list_outlined,
                size: 17,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _viewMode == DesktopViewMode.details
                      ? strings.switchToGrid
                      : strings.switchToList,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'toggle_grid_preview',
          child: Row(
            children: [
              Icon(
                settings.gridInlinePreview
                    ? Icons.check_box_outlined
                    : Icons.check_box_outline_blank,
                size: 17,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  strings.toggleGridPreview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'select_all',
          child: Row(
            children: [
              const Icon(Icons.select_all_rounded, size: 17),
              const SizedBox(width: 10),
              Text(strings.selectAll),
            ],
          ),
        ),
      ],
    );
    if (!context.mounted || action == null) return;
    final state = ref.read(browserProvider);
    switch (action) {
      case 'refresh':
        await ref.read(browserProvider.notifier).refresh();
      case 'remote_paste':
        await _pasteRemoteClipboard(context);
      case 'new_folder':
        await _promptNewFolder(context, ref);
      case 'upload':
        await _promptUpload(context, ref, state.path);
      case 'toggle_view':
        setState(() {
          _viewMode = _viewMode == DesktopViewMode.details
              ? DesktopViewMode.grid
              : DesktopViewMode.details;
        });
      case 'toggle_grid_preview':
        ref
            .read(appSettingsProvider.notifier)
            .setGridInlinePreview(!settings.gridInlinePreview);
      case 'select_all':
        setState(() {
          _selectedPaths
            ..clear()
            ..addAll(state.entries.map((e) => e.path));
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final drawerOpen = ref.watch(transferDrawerProvider);
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    _syncSelectionForState(state);
    _syncActiveTab(state);
    _recordNavPath(state.path);
    final selected = _selectedEntries(state);
    final inspectedEntry = selected.length == 1
        ? selected.first
        : (state.entries.isNotEmpty ? state.entries.first : null);

    final customShortcuts = ref.watch(appSettingsProvider).shortcuts;
    SingleActivator bind(String id, SingleActivator fallback) =>
        ShortcutMatcher.parseActivator(customShortcuts[id]) ?? fallback;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        bind(
          'newTab',
          const SingleActivator(LogicalKeyboardKey.keyT, control: true),
        ): () {
          if (!_searchFocus.hasFocus) _openNewTab();
        },
        const SingleActivator(LogicalKeyboardKey.keyT, meta: true): () {
          if (!_searchFocus.hasFocus) _openNewTab();
        },
        bind(
          'closeTab',
          const SingleActivator(LogicalKeyboardKey.keyW, control: true),
        ): () {
          if (!_searchFocus.hasFocus && _tabs.length > 1) {
            _closeTab(_activeTabIndex);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () {
          if (!_searchFocus.hasFocus && _tabs.length > 1) {
            _closeTab(_activeTabIndex);
          }
        },
        bind('refresh', const SingleActivator(LogicalKeyboardKey.f5)): () {
          notifier.refresh();
        },
        bind(
          'focusSearch',
          const SingleActivator(LogicalKeyboardKey.keyF, control: true),
        ): () {
          _searchFocus.requestFocus();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_selectedPaths.isNotEmpty) {
            _clearSelection();
          } else if (_search.text.isNotEmpty ||
              _localFilter.isNotEmpty ||
              state.isSearching) {
            _clearFilterState();
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
            _navigateBack,
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
            _navigateForward,
        const SingleActivator(LogicalKeyboardKey.f2): () {
          if (_searchFocus.hasFocus) return;
          final picked = _selectedEntries(state);
          if (picked.length == 1) {
            _promptRename(context, ref, picked.first);
          }
        },
      },
      child: Focus(
        focusNode: _shellFocus,
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          // Never hijack Backspace / Delete / Ctrl+A / Ctrl+C while typing in any TextField!
          final focusedWidget =
              FocusManager.instance.primaryFocus?.context?.widget;
          final editingText =
              _searchFocus.hasFocus ||
              focusedWidget is EditableText ||
              FocusManager.instance.primaryFocus?.context
                      ?.findAncestorWidgetOfExactType<EditableText>() !=
                  null;
          if (editingText) return KeyEventResult.ignored;

          final key = event.logicalKey;
          final isCtrl =
              HardwareKeyboard.instance.isControlPressed ||
              HardwareKeyboard.instance.isMetaPressed;
          if (isCtrl && key == LogicalKeyboardKey.keyA) {
            _selectAll(state);
            return KeyEventResult.handled;
          }
          if (isCtrl &&
              key == LogicalKeyboardKey.keyC &&
              _selectedPaths.isNotEmpty) {
            unawaited(_copySelectedFilesToOsClipboard(state));
            return KeyEventResult.handled;
          }
          if (isCtrl && key == LogicalKeyboardKey.keyV) {
            unawaited(_pasteRemoteClipboard(context));
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.backspace) {
            _clearFilterState();
            if (!state.isAtRoot) {
              notifier.goUp();
            }
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter) {
            final picked = _selectedEntries(state);
            if (picked.length == 1) {
              _open(picked.first);
              return KeyEventResult.handled;
            }
          }
          if (key == LogicalKeyboardKey.delete) {
            final picked = _selectedEntries(state);
            if (picked.isNotEmpty) {
              notifier.delete(picked);
              _clearSelection();
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          onPointerDown: (event) {
            if (event.buttons == kBackMouseButton) {
              _navigateBack();
            } else if (event.buttons == kForwardMouseButton) {
              _navigateForward();
            }
          },
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: AppTheme.micaBackdrop(
              context,
              child: Padding(
                padding: const EdgeInsets.all(AppTheme.gutter),
                child: Row(
                  children: [
                    SizedBox(
                      width: 238,
                      child: AppTheme.frostedPanel(
                        context,
                        child: _SiteSidebar(
                          onOpenEntry: widget.onOpenEntry,
                          pinnedFolders: ref
                              .watch(libraryProvider)
                              .favoritesFor(ref.watch(activeServerIdProvider))
                              .where((f) => f.isDir)
                              .map((f) => f.toFileEntry())
                              .toList(growable: false),
                          onOpenPinned: (path) => ref
                              .read(browserProvider.notifier)
                              .navigateTo(path),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppTheme.gutter),
                    Expanded(
                      child: AppTheme.frostedPanel(
                        context,
                        elevated: true,
                        child: Column(
                          children: [
                            _tabStrip(context),
                            const Divider(height: 1),
                            _toolbar(context),
                            const Divider(height: 1),
                            Expanded(child: _content(context)),
                            if (_selectedPaths.isNotEmpty) ...[
                              const Divider(height: 1),
                              _selectionBar(context, state),
                            ],
                            const Divider(height: 1),
                            _statusBar(context, state, selected),
                          ],
                        ),
                      ),
                    ),
                    if (_inspectorOpen) ...[
                      const SizedBox(width: AppTheme.gutter),
                      SizedBox(
                        width: 284,
                        child: AppTheme.frostedPanel(
                          context,
                          child: _InspectorPane(
                            entry: inspectedEntry,
                            onClose: () =>
                                setState(() => _inspectorOpen = false),
                            onOpen: inspectedEntry == null
                                ? null
                                : () => _open(inspectedEntry),
                            onDownload:
                                inspectedEntry == null || inspectedEntry.isDir
                                ? null
                                : () => _enqueueDownload(
                                    context,
                                    ref,
                                    inspectedEntry,
                                  ),
                            onRename: inspectedEntry == null
                                ? null
                                : () => _promptRename(
                                    context,
                                    ref,
                                    inspectedEntry,
                                  ),
                            onDelete: inspectedEntry == null
                                ? null
                                : () async {
                                    await ref
                                        .read(browserProvider.notifier)
                                        .delete(<FileEntry>[inspectedEntry]);
                                    _clearSelection();
                                  },
                          ),
                        ),
                      ),
                    ],
                    if (drawerOpen) ...[
                      const SizedBox(width: AppTheme.gutter),
                      SizedBox(
                        width: 304,
                        child: AppTheme.frostedPanel(
                          context,
                          child: const TransfersPanel(compact: true),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _selectionBar(BuildContext context, BrowserState state) {
    final theme = Theme.of(context);
    final selected = _selectedEntries(state);
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: theme.colorScheme.primary.withValues(alpha: 0.12),
      child: Row(
        children: [
          Text(
            '${selected.length} selected',
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.primary,
            ),
          ),
          const Spacer(),
          if (selected.length == 1)
            TextButton.icon(
              onPressed: () => _promptRename(context, ref, selected.first),
              icon: const Icon(Icons.drive_file_rename_outline, size: 16),
              label: const Text('Rename (F2)'),
            ),
          TextButton.icon(
            onPressed: () async {
              await ref.read(browserProvider.notifier).delete(selected);
              _clearSelection();
            },
            icon: const Icon(Icons.delete_outline, size: 16),
            label: const Text('Delete'),
          ),
          IconButton(
            tooltip: 'Clear selection (Esc)',
            visualDensity: VisualDensity.compact,
            onPressed: _clearSelection,
            icon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }

  Widget _tabStrip(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      height: 36,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _tabs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 4),
              itemBuilder: (context, index) {
                final tab = _tabs[index];
                final active = index == _activeTabIndex;
                return Material(
                  color: active
                      ? AppTheme.panelSurface(context)
                      : Colors.transparent,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(8),
                  ),
                  child: InkWell(
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(8),
                    ),
                    onTap: () => _switchTab(index),
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 112,
                        maxWidth: 196,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: active
                          ? BoxDecoration(
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(8),
                              ),
                              border: Border.all(
                                color: scheme.primary.withValues(alpha: 0.34),
                              ),
                            )
                          : null,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.folder_outlined,
                            size: 14,
                            color: active
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              tab.path == '/'
                                  ? (ref.watch(appStringsProvider).isZh
                                        ? '根目录'
                                        : 'Home')
                                  : tab.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: active
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                          if (_tabs.length > 1) ...[
                            const SizedBox(width: 4),
                            InkWell(
                              borderRadius: BorderRadius.circular(
                                AppTheme.radiusSm,
                              ),
                              onTap: () => _closeTab(index),
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  Icons.close,
                                  size: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          IconButton(
            tooltip: '${ref.watch(appStringsProvider).newTabTooltip} (Ctrl+T)',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            onPressed: _openNewTab,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final strings = ref.watch(appStringsProvider);
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          IconButton(
            tooltip: strings.backToParent,
            visualDensity: VisualDensity.compact,
            onPressed: state.isAtRoot ? null : notifier.goUp,
            icon: const Icon(Icons.arrow_upward, size: 18),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: BreadcrumbBar(
              path: state.path,
              rootLabel: strings.isZh ? '根目录' : 'Home',
              onNavigate: notifier.navigateTo,
              onRefresh: notifier.refresh,
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 206,
            height: 34,
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              decoration: InputDecoration(
                hintText: strings.searchThisFolder,
                prefixIcon: const Icon(Icons.search, size: 16),
                contentPadding: const EdgeInsets.symmetric(vertical: 4),
                suffixIcon: (state.isSearching || _localFilter.isNotEmpty)
                    ? IconButton(
                        iconSize: 16,
                        onPressed: () {
                          _search.clear();
                          setState(() => _localFilter = '');
                          notifier.clearSearch();
                        },
                        icon: const Icon(Icons.close),
                      )
                    : null,
              ),
              onChanged: (value) => setState(() => _localFilter = value.trim()),
              onSubmitted: notifier.search,
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: _viewMode == DesktopViewMode.details
                ? strings.switchToGrid
                : strings.switchToList,
            visualDensity: VisualDensity.compact,
            onPressed: () {
              setState(() {
                _viewMode = _viewMode == DesktopViewMode.details
                    ? DesktopViewMode.grid
                    : DesktopViewMode.details;
              });
            },
            icon: Icon(
              _viewMode == DesktopViewMode.details
                  ? Icons.grid_view_outlined
                  : Icons.view_list_outlined,
              size: 18,
            ),
          ),
          IconButton(
            tooltip: strings.inspectorPane,
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _inspectorOpen = !_inspectorOpen),
            icon: Icon(
              _inspectorOpen ? Icons.info : Icons.info_outline,
              size: 18,
              color: _inspectorOpen
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
          ),
          IconButton(
            tooltip: strings.uploadFile,
            visualDensity: VisualDensity.compact,
            onPressed: () => _promptUpload(context, ref, state.path),
            icon: const Icon(Icons.upload_file_outlined, size: 18),
          ),
          IconButton(
            tooltip: strings.newFolder,
            visualDensity: VisualDensity.compact,
            onPressed: () => _promptNewFolder(context, ref),
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
          ),
          IconButton(
            tooltip: strings.transfers,
            visualDensity: VisualDensity.compact,
            onPressed: () => ref.read(transferDrawerProvider.notifier).toggle(),
            icon: Icon(
              drawerOpenIcon(ref.watch(transferDrawerProvider)),
              size: 18,
              color: ref.watch(transferDrawerProvider)
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
          ),
        ],
      ),
    );
  }

  static IconData drawerOpenIcon(bool open) =>
      open ? Icons.download_done : Icons.download_outlined;

  Widget _content(BuildContext context) {
    final state = ref.watch(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        _SortHeader(
          field: state.sortField,
          ascending: state.ascending,
          onSort: notifier.sortBy,
        ),
        const Divider(height: 1),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onSecondaryTapDown: (details) =>
                _showBlankContextMenu(context, details.globalPosition),
            child: state.entries.isEmpty
                ? Center(child: Text(ref.watch(appStringsProvider).emptyFolder))
                : _viewMode == DesktopViewMode.details
                ? _buildDetailsList(context, state)
                : _buildThumbnailGrid(context, state),
          ),
        ),
      ],
    );
  }

  List<FileEntry> _visibleEntries(BrowserState state) {
    if (_localFilter.isEmpty) return state.entries;
    final needle = _localFilter.toLowerCase();
    return state.entries
        .where((e) => e.name.toLowerCase().contains(needle))
        .toList(growable: false);
  }

  Widget _buildDetailsList(BuildContext context, BrowserState state) {
    final entries = _visibleEntries(state);
    final showLoadMore = _localFilter.isEmpty && state.hasMore;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: entries.length + (showLoadMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= entries.length) {
          return _LoadMoreRow(
            isLoading: state.isLoadingMore,
            onLoadMore: () => ref.read(browserProvider.notifier).loadMore(),
          );
        }
        final entry = entries[index];
        final isSelected = _selectedPaths.contains(entry.path);
        return GestureDetector(
          onSecondaryTapDown: (details) =>
              _showContextMenu(context, details.globalPosition, entry),
          child: FileListTile(
            entry: entry,
            tabular: true,
            selected: isSelected,
            onTap: () => _handleRowTap(state, index, entry),
            onAction: (action) => _handleAction(context, ref, entry, action),
          ),
        );
      },
    );
  }

  Widget _buildThumbnailGrid(BuildContext context, BrowserState state) {
    return Listener(
      onPointerSignal: (signal) {
        if (signal is PointerScrollEvent) {
          final keys = HardwareKeyboard.instance.logicalKeysPressed;
          final ctrlOrMeta =
              keys.contains(LogicalKeyboardKey.controlLeft) ||
              keys.contains(LogicalKeyboardKey.controlRight) ||
              keys.contains(LogicalKeyboardKey.metaLeft) ||
              keys.contains(LogicalKeyboardKey.metaRight);
          if (ctrlOrMeta) {
            setState(() {
              _gridTileExtent = (_gridTileExtent - signal.scrollDelta.dy * 0.25)
                  .clamp(136, 260);
            });
          }
        }
      },
      child: GridView.builder(
        padding: const EdgeInsets.all(14),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: _gridTileExtent,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 0.90,
        ),
        itemCount: _visibleEntries(state).length,
        itemBuilder: (context, index) {
          final entry = _visibleEntries(state)[index];
          final isSelected = _selectedPaths.contains(entry.path);
          return RepaintBoundary(
            child: _GridFileCard(
              entry: entry,
              selected: isSelected,
              onTap: () => _handleRowTap(state, index, entry),
              onSecondaryTapDown: (details) =>
                  _showContextMenu(context, details.globalPosition, entry),
            ),
          );
        },
      ),
    );
  }

  Widget _statusBar(
    BuildContext context,
    BrowserState state,
    List<FileEntry> selected,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final transfers = ref.watch(transferListProvider).value ?? const [];
    final runningCount = transfers
        .where((t) => t.status == TransferStatus.running)
        .length;
    final totalBytes = selected.fold<int>(
      0,
      (sum, e) => sum + (e.isDir ? 0 : e.size),
    );
    final strings = ref.watch(appStringsProvider);
    final speedLabel = _speedLimitBps <= 0
        ? (strings.isZh ? '限速：不限速' : 'Speed: Unlimited')
        : (strings.isZh
              ? '限速：${formatFileSize(_speedLimitBps)}/s'
              : 'Cap: ${formatFileSize(_speedLimitBps)}/s');

    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          Text(
            strings.isZh
                ? '共 ${state.entries.length} 项${state.total > state.entries.length ? ' / ${state.total}' : ''}'
                : '${state.entries.length} items${state.total > state.entries.length ? ' of ${state.total}' : ''}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (selected.isNotEmpty) ...[
            const SizedBox(width: 12),
            Text(
              strings.isZh
                  ? '已选 ${selected.length} 项${totalBytes > 0 ? ' (${formatFileSize(totalBytes)})' : ''}'
                  : '${selected.length} selected${totalBytes > 0 ? ' (${formatFileSize(totalBytes)})' : ''}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (state.fromCache) ...[
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              ),
              child: Text(
                strings.isZh ? '本地缓存' : 'SWR cache',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
          const Spacer(),
          if (runningCount > 0) ...[
            const Icon(Icons.sync, size: 13, color: AppTheme.accent),
            const SizedBox(width: 4),
            Text(
              strings.isZh ? '$runningCount 个传输中' : '$runningCount active',
              style: theme.textTheme.labelSmall?.copyWith(
                color: AppTheme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 12),
          ],
          PopupMenuButton<int>(
            tooltip: 'Global transfer speed limit',
            onSelected: (bps) async {
              if (bps < 0) {
                await _promptCustomSpeedLimit(context);
                return;
              }
              setState(() => _speedLimitBps = bps);
              await ref.read(transferListProvider.notifier).setSpeedLimit(bps);
            },
            itemBuilder: (_) => <PopupMenuEntry<int>>[
              const PopupMenuItem<int>(value: 0, child: Text('Unlimited')),
              const PopupMenuItem<int>(
                value: 1024 * 1024,
                child: Text('1 MB/s'),
              ),
              const PopupMenuItem<int>(
                value: 5 * 1024 * 1024,
                child: Text('5 MB/s'),
              ),
              const PopupMenuItem<int>(
                value: 10 * 1024 * 1024,
                child: Text('10 MB/s'),
              ),
              const PopupMenuItem<int>(
                value: 50 * 1024 * 1024,
                child: Text('50 MB/s'),
              ),
              const PopupMenuDivider(),
              PopupMenuItem<int>(
                value: -1,
                child: Text(strings.isZh ? '自定义限速…' : 'Custom speed…'),
              ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.speed_outlined,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    speedLabel,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _open(FileEntry entry) {
    if (entry.isDir) {
      _clearFilterState();
      _clearSelection();
      ref.read(browserProvider.notifier).enterDirectory(entry);
    } else {
      widget.onOpenEntry(entry);
    }
  }

  Future<void> _handleAction(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
    String action,
  ) async {
    switch (action) {
      case 'preview':
        widget.onOpenEntry(entry);
      case 'remote_copy':
        _stageRemoteClipboard(entry, isCut: false);
      case 'remote_cut':
        _stageRemoteClipboard(entry, isCut: true);
      case 'remote_paste':
        await _pasteRemoteClipboard(context);
      case 'remote_move':
        await _promptMoveEntry(context, entry);
      case 'open_external':
        await _openExternally(context, ref, entry);
      case 'copy_file':
        setState(() {
          _selectedPaths
            ..clear()
            ..add(entry.path);
        });
        await _copySelectedFilesToOsClipboard(ref.read(browserProvider));
      case 'copy_link':
        await _copyStreamLink(context, ref, entry);
      case 'download':
        await _enqueueDownload(context, ref, entry);
      case 'rename':
        await _promptRename(context, ref, entry);
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Confirm Delete'),
            content: Text('Delete "${entry.name}"? This cannot be undone.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(ref.read(appStringsProvider).delete),
              ),
            ],
          ),
        );
        if (confirmed == true) {
          await ref.read(browserProvider.notifier).delete(<FileEntry>[entry]);
        }
    }
  }

  Future<void> _enqueueDownload(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    final defaultPath =
        '${Directory.systemTemp.path}${Platform.pathSeparator}${entry.name}';
    var target = await NativeFileBridge.pickSaveFilePath(
      suggestedName: entry.name,
      title: strings.isZh ? '选择保存位置' : 'Save File As',
    );
    if (target == null && context.mounted) {
      target = await _promptText(
        context,
        title: strings.isZh ? '保存到本地路径' : 'Save File To',
        label: strings.isZh ? '完整保存路径' : 'Destination path',
        initial: defaultPath,
      );
    }
    if (target == null || target.trim().isEmpty) return;
    await ref
        .read(transferListProvider.notifier)
        .enqueueDownload(
          serverId: serverId,
          remotePath: entry.path,
          localPath: target,
        );
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已加入下载队列：${entry.name} -> $target'
              : 'Queued download: ${entry.name}',
        ),
      ),
    );
  }

  void _stageRemoteClipboard(FileEntry entry, {required bool isCut}) {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    final names = targets.map((e) => e.name).toList(growable: false);
    ref
        .read(remoteClipboardProvider.notifier)
        .setItems(
          serverId: serverId,
          srcDir: state.path,
          names: names,
          isCut: isCut,
        );
    final strings = ref.read(appStringsProvider);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '已${isCut ? '剪切' : '复制'} ${names.length} 项（进入目标文件夹后右键粘贴即可${isCut ? '移动' : '复制'}）'
                : '${isCut ? 'Cut' : 'Copied'} ${names.length} item(s) — paste in destination folder',
          ),
        ),
      );
    }
  }

  Future<void> _pasteRemoteClipboard(BuildContext context) async {
    final clip = ref.read(remoteClipboardProvider);
    if (clip == null) return;
    final ok = await ref.read(browserProvider.notifier).pasteFromClipboard();
    if (!ok || !context.mounted) return;
    final strings = ref.read(appStringsProvider);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          strings.isZh
              ? '已${clip.isCut ? '移动' : '复制'} ${clip.names.length} 项到当前目录'
              : '${clip.isCut ? 'Moved' : 'Copied'} ${clip.names.length} item(s) here',
        ),
      ),
    );
  }

  Future<void> _promptMoveEntry(BuildContext context, FileEntry entry) async {
    final strings = ref.read(appStringsProvider);
    final state = ref.read(browserProvider);
    final selected = _selectedEntries(state);
    final targets = selected.any((e) => e.path == entry.path)
        ? selected
        : <FileEntry>[entry];
    final dstDir = await _promptText(
      context,
      title: strings.isZh ? '移动到目标目录' : 'Move to Directory',
      label: strings.isZh ? '目标目录路径（例如 /Movies）' : 'Target path (e.g. /Movies)',
      initial: state.path,
    );
    if (dstDir == null ||
        dstDir.trim().isEmpty ||
        dstDir.trim() == state.path) {
      return;
    }
    await ref
        .read(browserProvider.notifier)
        .moveItems(
          srcDir: state.path,
          dstDir: dstDir.trim(),
          names: targets.map((e) => e.name).toList(growable: false),
        );
    _clearSelection();
  }

  Future<void> _promptCustomSpeedLimit(BuildContext context) async {
    final strings = ref.read(appStringsProvider);
    final currentMb = _speedLimitBps > 0
        ? (_speedLimitBps / (1024 * 1024)).toStringAsFixed(1)
        : '';
    final raw = await _promptText(
      context,
      title: strings.isZh ? '自定义传输限速' : 'Custom Transfer Speed Limit',
      label: strings.isZh
          ? '速率上限（MB/s，0 表示不限速）'
          : 'Limit in MB/s (0 = unlimited)',
      initial: currentMb,
    );
    if (raw == null) return;
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || parsed < 0) return;
    final bps = parsed <= 0 ? 0 : (parsed * 1024 * 1024).round();
    setState(() => _speedLimitBps = bps);
    await ref.read(transferListProvider.notifier).setSpeedLimit(bps);
  }

  Future<void> _copyStreamLink(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final url = await ref
        .read(coreRepositoryProvider)
        .resolvePlaybackUrl(serverId: serverId, path: entry.path);
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Copied stream link: ${entry.name}')),
    );
  }

  Future<void> _openExternally(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final strings = ref.read(appStringsProvider);
    ref.read(transferDrawerProvider.notifier).setOpen(true);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            strings.isZh
                ? '正在缓存 ${entry.name}（详见右侧传输进度），完成后自动调用本机应用打开…'
                : 'Caching ${entry.name} (see Transfers), will open with default app…',
          ),
        ),
      );
    }
    try {
      final localPath = await NativeFileBridge.cacheViaTransferQueue(
        ref: ref,
        serverId: serverId,
        entry: entry,
      );
      final ok = await NativeFileBridge.openWithNativeApp(localPath);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              strings.isZh
                  ? '无法调用系统默认应用打开 ${entry.name}'
                  : 'Could not open ${entry.name} in a native app',
            ),
          ),
        );
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> _promptUpload(
    BuildContext context,
    WidgetRef ref,
    String currentDir,
  ) async {
    final serverId = ref.read(activeServerIdProvider);
    if (serverId == null) return;
    final localPath = await _promptText(
      context,
      title: 'Upload local file',
      label: 'Local file path',
    );
    if (localPath == null || localPath.trim().isEmpty) return;
    final trimmed = localPath.trim();
    final name = trimmed.split(RegExp(r'[/\\]')).last;
    final remotePath = currentDir == '/' ? '/$name' : '$currentDir/$name';
    await ref
        .read(transferListProvider.notifier)
        .enqueueUpload(
          serverId: serverId,
          localPath: trimmed,
          remotePath: remotePath,
        );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Queued upload: $name')));
  }

  Future<void> _promptNewFolder(BuildContext context, WidgetRef ref) async {
    final name = await _promptText(context, title: 'New folder', label: 'Name');
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).createFolder(name);
  }

  Future<void> _promptRename(
    BuildContext context,
    WidgetRef ref,
    FileEntry entry,
  ) async {
    final name = await _promptText(
      context,
      title: 'Rename',
      label: 'New name',
      initial: entry.name,
    );
    if (name == null || name.isEmpty) return;
    await ref.read(browserProvider.notifier).rename(entry, name);
  }

  Future<String?> _promptText(
    BuildContext context, {
    required String title,
    required String label,
    String initial = '',
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

class _GridFileCard extends StatelessWidget {
  const _GridFileCard({
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTapDown,
  });

  final FileEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final GestureTapDownCallback onSecondaryTapDown;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return GestureDetector(
      onSecondaryTapDown: onSecondaryTapDown,
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.16)
            : AppTheme.panelSurface(context),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusLg),
              border: Border.all(
                color: selected ? scheme.primary : AppTheme.hairline(context),
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: EntryArtwork(
                      entry: entry,
                      borderRadius: 9,
                      iconSize: 42,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.isDir ? 'Folder' : formatFileSize(entry.size),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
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

class _InspectorPane extends ConsumerWidget {
  const _InspectorPane({
    required this.entry,
    required this.onClose,
    this.onOpen,
    this.onDownload,
    this.onRename,
    this.onDelete,
  });

  final FileEntry? entry;
  final VoidCallback onClose;
  final VoidCallback? onOpen;
  final VoidCallback? onDownload;
  final VoidCallback? onRename;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final item = entry;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
          child: Row(
            children: [
              Text(
                'Inspector',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Close inspector',
                visualDensity: VisualDensity.compact,
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 16),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: item == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      'Select an item to inspect details.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(14),
                  children: [
                    SizedBox(
                      height: 126,
                      child: EntryArtwork(
                        entry: item,
                        borderRadius: 12,
                        iconSize: 52,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      item.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    _MetaRow(
                      label: strings.isZh ? '类型' : 'Type',
                      value: item.fileType.name,
                    ),
                    _MetaRow(
                      label: strings.colSize,
                      value: item.isDir
                          ? strings.folder
                          : formatFileSize(item.size),
                    ),
                    _MetaRow(
                      label: strings.colModified,
                      value: formatModifiedAt(item.modifiedAt),
                    ),
                    _MetaRow(
                      label: strings.isZh ? '路径' : 'Path',
                      value: item.path,
                    ),
                    if (item.etag != null)
                      _MetaRow(label: 'ETag', value: item.etag!),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: onOpen,
                      icon: Icon(
                        item.isDir ? Icons.folder_open : Icons.open_in_new,
                        size: 16,
                      ),
                      label: Text(
                        item.isDir
                            ? (strings.isZh ? '打开文件夹' : 'Open Folder')
                            : strings.preview,
                      ),
                    ),
                    if (!item.isDir && onDownload != null) ...[
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: onDownload,
                        icon: const Icon(Icons.download_outlined, size: 16),
                        label: Text(strings.download),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: onRename,
                            child: Text(strings.rename),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: onDelete,
                            child: Text(strings.delete),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 68,
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.labelSmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _LoadMoreRow extends ConsumerWidget {
  const _LoadMoreRow({required this.isLoading, required this.onLoadMore});

  final bool isLoading;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: isLoading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : TextButton(
                onPressed: onLoadMore,
                child: Text(
                  ref.watch(appStringsProvider).isZh ? '加载更多' : 'Load more',
                ),
              ),
      ),
    );
  }
}

class _SiteSidebar extends ConsumerWidget {
  const _SiteSidebar({
    required this.onOpenEntry,
    required this.pinnedFolders,
    required this.onOpenPinned,
  });

  final List<FileEntry> pinnedFolders;
  final ValueChanged<String> onOpenPinned;

  final void Function(FileEntry entry) onOpenEntry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final servers = ref.watch(serverListProvider);
    final activeId = ref.watch(activeServerIdProvider);
    final strings = ref.watch(appStringsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 16, 12, 12),
          child: Row(
            children: [
              AppTheme.brandLogo(size: 32),
              const SizedBox(width: 10),
              Text(
                'Orbis',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: servers.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Padding(
              padding: const EdgeInsets.all(12),
              child: Text(error.toString(), style: theme.textTheme.bodySmall),
            ),
            data: (list) {
              if (list.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(strings.isZh ? '暂无站点' : 'No sites yet'),
                );
              }
              return ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                itemCount: list.length,
                itemBuilder: (context, index) {
                  final server = list[index];
                  final selected = server.id == activeId;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: GestureDetector(
                      onSecondaryTapDown: (details) => _showSiteContextMenu(
                        context,
                        ref,
                        details.globalPosition,
                        server,
                      ),
                      child: Material(
                        color: selected
                            ? scheme.primary.withValues(alpha: 0.14)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(
                            AppTheme.radiusMd,
                          ),
                          onTap: () {
                            ref
                                .read(activeServerIdProvider.notifier)
                                .select(server.id);
                            ref.read(browserProvider.notifier).navigateTo('/');
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: selected
                                ? BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      AppTheme.radiusMd,
                                    ),
                                    border: Border.all(
                                      color: scheme.primary.withValues(
                                        alpha: 0.28,
                                      ),
                                    ),
                                  )
                                : null,
                            child: Row(
                              children: [
                                Container(
                                  width: 3,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? scheme.primary
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Icon(
                                  switch (server.serverType) {
                                    ServerType.openList => Icons.cloud_outlined,
                                    ServerType.webDav => Icons.dns_outlined,
                                  },
                                  size: 18,
                                  color: selected
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        server.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              fontWeight: selected
                                                  ? FontWeight.w600
                                                  : FontWeight.w500,
                                            ),
                                      ),
                                      Text(
                                        switch (server.serverType) {
                                          ServerType.openList => 'OpenList',
                                          ServerType.webDav => 'WebDAV',
                                        },
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
        if (pinnedFolders.isNotEmpty) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Text(
              strings.quickAccess,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final pinned in pinnedFolders)
            ListTile(
              dense: true,
              leading: const Icon(Icons.push_pin_outlined, size: 16),
              title: Text(
                pinned.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: strings.isZh ? '取消固定' : 'Unpin',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 15),
                onPressed: () {
                  final sid = ref.read(activeServerIdProvider);
                  if (sid != null) {
                    ref
                        .read(libraryProvider.notifier)
                        .toggleFavorite(serverId: sid, entry: pinned);
                  }
                },
              ),
              onTap: () => onOpenPinned(pinned.path),
            ),
        ],
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => ServerFormDialog.show(context),
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(strings.addSite),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: strings.settings,
                visualDensity: VisualDensity.compact,
                onPressed: () => context.push('/settings'),
                icon: const Icon(Icons.settings_outlined, size: 18),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _showSiteContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
    ServerConfig server,
  ) async {
    final strings = ref.read(appStringsProvider);
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'edit',
          child: Row(
            children: [
              const Icon(Icons.edit_outlined, size: 17),
              const SizedBox(width: 10),
              Text(strings.editSite),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          child: Row(
            children: [
              Icon(
                Icons.delete_outline,
                size: 17,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: 10),
              Text(
                strings.deleteSite,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ),
        ),
      ],
    );
    if (!context.mounted || action == null) return;
    if (action == 'edit') {
      await ServerFormDialog.show(context, existing: server);
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(strings.confirmDeleteTitle),
          content: Text(strings.confirmDeleteBody(server.name)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(strings.delete),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await ref.read(serverListProvider.notifier).remove(server.id);
      }
    }
  }
}

class _SortHeader extends ConsumerWidget {
  const _SortHeader({
    required this.field,
    required this.ascending,
    required this.onSort,
  });

  final SortField field;
  final bool ascending;
  final ValueChanged<SortField> onSort;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final strings = ref.watch(appStringsProvider);
    Widget cell(String label, SortField target, {int flex = 1}) {
      final active = field == target;
      return Expanded(
        flex: flex,
        child: InkWell(
          onTap: () => onSort(target),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (active) ...[
                  const SizedBox(width: 4),
                  Icon(
                    ascending ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 12,
                    color: theme.colorScheme.primary,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      color: AppTheme.chromeSurface(context),
      child: Row(
        children: [
          cell(strings.colName, SortField.name, flex: 3),
          cell(strings.colSize, SortField.size),
          cell(strings.colModified, SortField.modifiedAt, flex: 2),
        ],
      ),
    );
  }
}
