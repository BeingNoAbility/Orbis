import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/browser_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/widgets/file_list_tile.dart';
import 'package:orbis/src/rust/models.dart';

/// Android TV shell: read-only 10-foot card grid driven by D-pad focus
/// with a per-directory focus memory stack so BACK restores exact focus.
class TvShell extends ConsumerStatefulWidget {
  /// Creates the shell.
  const TvShell({required this.onOpenEntry, super.key});

  /// Opens a file entry (routed to the matching preview page).
  final void Function(FileEntry entry) onOpenEntry;

  @override
  ConsumerState<TvShell> createState() => _TvShellState();
}

class _TvShellState extends ConsumerState<TvShell> {
  final Map<String, int> _focusMemory = <String, int>{};
  final Map<int, FocusNode> _cardFocusNodes = <int, FocusNode>{};
  int _focusedIndex = 0;
  String _lastPath = '';

  @override
  void dispose() {
    for (final node in _cardFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _nodeForIndex(int index) {
    return _cardFocusNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'tv-card-$index'),
    );
  }

  void _syncFocusOnDirectoryChange(BrowserState state) {
    if (state.isLoading || state.path == _lastPath) return;
    _lastPath = state.path;
    if (state.entries.isEmpty) {
      _focusedIndex = 0;
      return;
    }
    final remembered = _focusMemory[state.path] ?? 0;
    final targetIndex = remembered.clamp(0, state.entries.length - 1);
    _focusedIndex = targetIndex;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _nodeForIndex(targetIndex).requestFocus();
    });
  }

  void _enterDir(BrowserState state, int index, FileEntry entry) {
    _focusMemory[state.path] = index;
    ref.read(browserProvider.notifier).enterDirectory(entry);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(browserProvider);
    _syncFocusOnDirectoryChange(state);

    return Focus(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.escape ||
                event.logicalKey == LogicalKeyboardKey.backspace ||
                event.logicalKey == LogicalKeyboardKey.goBack)) {
          if (!state.isAtRoot) {
            ref.read(browserProvider.notifier).goUp();
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0C0F13),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Orbis',
                      style: theme.textTheme.headlineMedium?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        state.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: Colors.white70,
                        ),
                      ),
                    ),
                    const _QrPairingPlaceholder(),
                  ],
                ),
                const SizedBox(height: 18),
                Expanded(
                  child: state.isLoading
                      ? const Center(child: CircularProgressIndicator())
                      : state.entries.isEmpty
                      ? const Center(
                          child: Text(
                            'This folder is empty',
                            style: TextStyle(color: Colors.white70),
                          ),
                        )
                      : GridView.builder(
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 260,
                                mainAxisSpacing: 18,
                                crossAxisSpacing: 18,
                                childAspectRatio: 0.92,
                              ),
                          itemCount: state.entries.length,
                          itemBuilder: (context, index) {
                            final entry = state.entries[index];
                            return _TvCard(
                              entry: entry,
                              autofocus: index == _focusedIndex,
                              focusNode: _nodeForIndex(index),
                              onFocused: () {
                                _focusMemory[state.path] = index;
                                setState(() => _focusedIndex = index);
                              },
                              onSelect: () {
                                if (entry.isDir) {
                                  _enterDir(state, index, entry);
                                } else {
                                  widget.onOpenEntry(entry);
                                }
                              },
                            );
                          },
                        ),
                ),
                const SizedBox(height: 8),
                Text(
                  '$_focusedIndex / ${state.entries.length}  ·  D-pad to move, OK to open, BACK to go up',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: Colors.white38,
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

class _TvCard extends StatefulWidget {
  const _TvCard({
    required this.entry,
    required this.onSelect,
    required this.onFocused,
    this.autofocus = false,
    this.focusNode,
  });

  final FileEntry entry;
  final VoidCallback onSelect;
  final VoidCallback onFocused;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<_TvCard> createState() => _TvCardState();
}

class _TvCardState extends State<_TvCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: (focused) {
        setState(() => _focused = focused);
        if (focused) widget.onFocused();
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.gameButtonA)) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedScale(
          scale: _focused ? 1.045 : 1,
          duration: const Duration(milliseconds: 140),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: AppTheme.focusableCard(context, focused: _focused),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  iconForFileType(widget.entry.fileType),
                  size: 44,
                  color: _focused
                      ? AppTheme.focusRing
                      : colorForFileType(
                          widget.entry.fileType,
                          theme.colorScheme,
                        ),
                ),
                const SizedBox(height: 12),
                Text(
                  widget.entry.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.entry.isDir
                      ? 'Folder'
                      : '${formatFileSize(widget.entry.size)}  ·  '
                            '${formatModifiedAt(widget.entry.modifiedAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: Colors.white54,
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

class _QrPairingPlaceholder extends StatelessWidget {
  const _QrPairingPlaceholder();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white10,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white24),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.qr_code_2, size: 18, color: Colors.white54),
          SizedBox(width: 8),
          Text(
            'Scan to pair (Stage 2)',
            style: TextStyle(fontSize: 12, color: Colors.white54),
          ),
        ],
      ),
    );
  }
}
