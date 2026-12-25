import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';
import 'package:path/path.dart' as p;

/// In-app remote clipboard for server-side Copy / Cut / Paste (files & folders)
/// powered by OpenList `/api/fs/copy`, `/api/fs/move` and WebDAV `COPY`/`MOVE`.
class RemoteClipboardState {
  /// Creates a remote clipboard snapshot.
  const RemoteClipboardState({
    required this.serverId,
    required this.srcDir,
    required this.names,
    required this.isCut,
    this.groupedByDir,
  });

  /// Owning server ID.
  final String serverId;

  /// Primary source directory virtual path (for single-directory selections).
  final String srcDir;

  /// Entry names (files or folders) to copy or move.
  final List<String> names;

  /// True for Cut (server-side move), false for Copy (server-side copy).
  final bool isCut;

  /// Optional per-directory grouping for multi-folder selections (e.g. search).
  final Map<String, List<String>>? groupedByDir;

  /// Entries grouped by their actual parent directory (essential when copied
  /// from search results spanning multiple subfolders).
  Map<String, List<String>> get entriesByDir =>
      groupedByDir ?? <String, List<String>>{srcDir: names};
}

/// Manages the shared remote clipboard across Desktop and Mobile shells.
class RemoteClipboardNotifier extends Notifier<RemoteClipboardState?> {
  @override
  RemoteClipboardState? build() => null;

  /// Places [names] from [srcDir] onto the remote clipboard.
  void setItems({
    required String serverId,
    required String srcDir,
    required List<String> names,
    required bool isCut,
  }) {
    if (names.isEmpty) return;
    state = RemoteClipboardState(
      serverId: serverId,
      srcDir: srcDir,
      names: List<String>.unmodifiable(names),
      isCut: isCut,
    );
  }

  /// Places [entries] onto the remote clipboard, preserving each entry's real
  /// parent directory so search-result copies/cuts never target the wrong folder.
  void setEntries({
    required String serverId,
    required String fallbackDir,
    required List<FileEntry> entries,
    required bool isCut,
  }) {
    if (entries.isEmpty) return;
    final grouped = <String, List<String>>{};
    final allNames = <String>[];
    for (final entry in entries) {
      final rawParent = entry.path.isNotEmpty
          ? p.posix.dirname(entry.path)
          : fallbackDir;
      final parentDir = (rawParent.isEmpty || rawParent == '.')
          ? '/'
          : rawParent;
      grouped.putIfAbsent(parentDir, () => <String>[]).add(entry.name);
      allNames.add(entry.name);
    }
    final frozen = <String, List<String>>{
      for (final e in grouped.entries)
        e.key: List<String>.unmodifiable(e.value),
    };
    state = RemoteClipboardState(
      serverId: serverId,
      srcDir: frozen.keys.first,
      names: List<String>.unmodifiable(allNames),
      isCut: isCut,
      groupedByDir: Map<String, List<String>>.unmodifiable(frozen),
    );
  }

  /// Clears the remote clipboard.
  void clear() => state = null;
}

/// Shared remote clipboard provider (Desktop + Mobile).
final remoteClipboardProvider =
    NotifierProvider<RemoteClipboardNotifier, RemoteClipboardState?>(
      RemoteClipboardNotifier.new,
    );

/// True if pasting [clip] into [activeServerId] is allowed under [activePerms].
bool canPasteRemoteClipboard({
  required RemoteClipboardState? clip,
  required String? activeServerId,
  required AccountPermissions activePerms,
}) {
  if (clip == null || activeServerId == null) return false;
  return canAcceptTransferInto(
    srcServerId: clip.serverId,
    dstServerId: activeServerId,
    isMove: clip.isCut,
    dstPerms: activePerms,
  );
}
