import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:orbis/core/bridge/core_repository.dart';
import 'package:orbis/core/platform/path_normalizer.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

/// Pure in-memory [CoreRepository] used by every headless test.
///
/// It pre-seeds one OpenList site and a multi-type directory tree so widget and
/// provider tests never touch a native `.so`.
class FakeCoreRepository implements CoreRepository {
  /// Creates the fake with a seeded site and directory tree.
  FakeCoreRepository({
    List<ServerConfig>? servers,
    Map<String, List<FileEntry>>? tree,
  }) : _servers = servers != null
           ? List<ServerConfig>.from(servers)
           : <ServerConfig>[_seedServer()],
       _tree = tree != null
           ? Map<String, List<FileEntry>>.from(tree)
           : _seedTree();

  /// Builds the default OpenList site used by tests.
  static ServerConfig _seedServer() => const ServerConfig(
    id: 'srv-openlist',
    name: 'Living Room NAS',
    serverType: ServerType.openList,
    baseUrl: 'http://192.168.1.10:5244',
    username: 'orbis',
    password: 'secret',
    rootPath: '/',
    allowInsecureTls: false,
    maxConcurrency: 4,
    createdAt: 1700000000000,
    updatedAt: 1700000000000,
  );

  /// Builds the default directory tree.
  static Map<String, List<FileEntry>> _seedTree() {
    return <String, List<FileEntry>>{
      '/': const <FileEntry>[
        FileEntry(
          name: 'Movies',
          path: '/Movies',
          isDir: true,
          size: 0,
          modifiedAt: 1714560000,
          fileType: FileType.directory,
          thumbUrl: null,
          etag: null,
          sign: null,
        ),
        FileEntry(
          name: 'Music',
          path: '/Music',
          isDir: true,
          size: 0,
          modifiedAt: 1714560100,
          fileType: FileType.directory,
          thumbUrl: null,
          etag: null,
          sign: null,
        ),
        FileEntry(
          name: 'readme.txt',
          path: '/readme.txt',
          isDir: false,
          size: 2048,
          modifiedAt: 1714560200,
          fileType: FileType.text,
          thumbUrl: null,
          etag: null,
          sign: null,
        ),
      ],
      '/Movies': const <FileEntry>[
        FileEntry(
          name: 'demo.mkv',
          path: '/Movies/demo.mkv',
          isDir: false,
          size: 1073741824,
          modifiedAt: 1714649400,
          fileType: FileType.video,
          thumbUrl: 'http://192.168.1.10:5244/d/demo.mkv?type=thumb',
          etag: '"etag-demo"',
          sign: 'sign-demo',
        ),
        FileEntry(
          name: 'poster.jpg',
          path: '/Movies/poster.jpg',
          isDir: false,
          size: 524288,
          modifiedAt: 1714649500,
          fileType: FileType.image,
          thumbUrl: null,
          etag: null,
          sign: null,
        ),
      ],
      '/Music': const <FileEntry>[
        FileEntry(
          name: 'track.flac',
          path: '/Music/track.flac',
          isDir: false,
          size: 41943040,
          modifiedAt: 1714649600,
          fileType: FileType.audio,
          thumbUrl: null,
          etag: null,
          sign: null,
        ),
      ],
      '/Private': const <FileEntry>[],
    };
  }

  final List<ServerConfig> _servers;
  final Map<String, List<FileEntry>> _tree;
  final Map<String, PlaybackProgress> _progress = <String, PlaybackProgress>{};
  final List<TransferTask> _transfers = <TransferTask>[];
  int _clockMs = 1714650000000;

  int _nextTimestampMs() {
    _clockMs += 1000;
    return _clockMs;
  }

  /// Counts invocations of [shutdownCore] for lifecycle assertions.
  int shutdownCoreCalls = 0;

  /// Seeds sample transfer rows for widget and screenshot tests.
  void seedTransfers(Iterable<TransferTask> items) {
    _transfers.addAll(items);
  }

  /// Replaces entries for a directory (useful for SWR refresh tests).
  void setDirectoryEntries(String path, List<FileEntry> entries) {
    _tree[path] = entries;
  }

  final StreamController<TransferProgressEvent> _progressEvents =
      StreamController<TransferProgressEvent>.broadcast();

  final StreamController<DirUpdatedEvent> _dirUpdates =
      StreamController<DirUpdatedEvent>.broadcast();

  /// Last configured proxy memory cap (bytes), for TV memory-cap assertions.
  int? lastProxyMemoryCap;

  /// Last configured global transfer speed limit (bytes/sec).
  int lastTransferSpeedLimit = 0;

  /// Directories whose listing answers `[PASSWORD_REQUIRED]`.
  final Set<String> lockedDirectories = <String>{'/Private'};

  /// Number of `listDirectory` calls, for cache/refresh assertions.
  int listDirectoryCalls = 0;

  /// Number of `resolvePlaybackUrl` calls (Media read-ahead pool).
  int resolvePlaybackCalls = 0;

  /// Number of `resolvePassthroughUrl` calls (zero-cache passthrough pool).
  int resolvePassthroughCalls = 0;

  /// In-memory Rust secret vault mirror (`serverId -> password`) for tests.
  final Map<String, String> serverSecrets = <String, String>{};

  /// In-memory Rust JWT session token vault mirror (`serverId -> token`) for tests.
  final Map<String, String> serverAuthTokens = <String, String>{};

  /// In-memory Rust TOTP secret vault mirror (`serverId -> totpSecret`) for tests.
  final Map<String, String> serverTotpSecrets = <String, String>{};

  /// Server IDs that answer `[TWO_FACTOR_REQUIRED]` until verified via [submitServer2fa].
  final Set<String> serversRequiring2fa = <String>{};

  /// Expected 6-digit OTP code for fake 2FA validation (default `'123456'`).
  String expected2faCode = '123456';

  /// When true, [testServerConnectionWithOtp] requires [expected2faCode] for OpenList sites.
  bool testConnectionRequires2fa = false;

  /// Recorded reorder calls for assertions.
  final List<List<String>> reorderCalls = <List<String>>[];

  /// Optional seeded storage capacity keyed by `'$serverId::$path'` or `serverId`.
  final Map<String, StorageSpaceInfo> storageSpaces =
      <String, StorageSpaceInfo>{};

  /// When true every call throws.
  bool failEverything = false;

  /// Seeded archive entries keyed by remotePath.
  final Map<String, List<ArchiveEntryInfo>> archiveEntries =
      <String, List<ArchiveEntryInfo>>{};

  /// Optional seeded raw bytes for [extractArchiveEntry] keyed by
  /// `'$remotePath::$entryName'` or `entryName`.
  final Map<String, Uint8List> archiveEntryContents = <String, Uint8List>{};

  /// Injects a progress event as if the Rust engine emitted it.
  void emitProgress(TransferProgressEvent event) => _progressEvents.add(event);

  /// Injects a SWR directory update event as if the Rust engine emitted it.
  void emitDirUpdate(DirUpdatedEvent event) => _dirUpdates.add(event);

  /// Disposes the internal stream controllers.
  Future<void> dispose() async {
    await _progressEvents.close();
    await _dirUpdates.close();
  }

  @override
  Future<void> initCore(String dataDir) async {}

  @override
  Future<void> shutdownCore() async {
    shutdownCoreCalls += 1;
  }

  @override
  Future<List<ServerConfig>> listServers() async {
    _guard();
    return List<ServerConfig>.unmodifiable(_servers);
  }

  @override
  Future<ServerConfig> upsertServer(ServerConfig config) async {
    _guard();
    final stored = ServerConfig(
      id: config.id.isEmpty ? 'srv-${_servers.length + 1}' : config.id,
      name: config.name,
      serverType: config.serverType,
      baseUrl: config.baseUrl,
      username: config.username,
      password: config.password,
      rootPath: config.rootPath,
      allowInsecureTls: config.allowInsecureTls,
      maxConcurrency: config.maxConcurrency,
      createdAt: config.createdAt,
      updatedAt: config.updatedAt,
    );
    final existingIdx = _servers.indexWhere((server) => server.id == stored.id);
    if (existingIdx >= 0) {
      _servers[existingIdx] = stored;
    } else {
      _servers.add(stored);
    }
    return stored;
  }

  @override
  Future<void> deleteServer(String serverId) async {
    _guard();
    _servers.removeWhere((server) => server.id == serverId);
    serverSecrets.remove(serverId);
    serverAuthTokens.remove(serverId);
    serverTotpSecrets.remove(serverId);
  }

  @override
  Future<void> reorderServers(List<String> orderedIds) async {
    _guard();
    reorderCalls.add(List<String>.of(orderedIds));
    final byId = <String, ServerConfig>{for (final s in _servers) s.id: s};
    final reordered = <ServerConfig>[];
    for (final id in orderedIds) {
      final hit = byId.remove(id);
      if (hit != null) reordered.add(hit);
    }
    reordered.addAll(byId.values);
    _servers
      ..clear()
      ..addAll(reordered);
  }

  @override
  Future<void> setServerAuthToken({
    required String serverId,
    required String token,
  }) async {
    _guard();
    if (token.trim().isEmpty) {
      serverAuthTokens.remove(serverId);
    } else {
      serverAuthTokens[serverId] = token.trim();
      serversRequiring2fa.remove(serverId);
    }
  }

  @override
  Future<void> setServerTotpSecret({
    required String serverId,
    required String totpSecret,
  }) async {
    _guard();
    if (totpSecret.trim().isEmpty) {
      serverTotpSecrets.remove(serverId);
    } else {
      serverTotpSecrets[serverId] = totpSecret.trim();
    }
  }

  @override
  Future<String> submitServer2fa({
    required String serverId,
    required String otpCode,
  }) async {
    _guard();
    if (otpCode.trim() != expected2faCode) {
      throw const CoreFfiError(
        code: CoreErrorCode.twoFactorRequired,
        message: 'invalid 2fa code',
      );
    }
    serversRequiring2fa.remove(serverId);
    final token = 'jwt-$serverId-${otpCode.trim()}';
    serverAuthTokens[serverId] = token;
    return token;
  }

  @override
  Future<void> setServerSecret({
    required String serverId,
    required String password,
  }) async {
    _guard();
    if (password.isEmpty) {
      serverSecrets.remove(serverId);
    } else {
      serverSecrets[serverId] = password;
    }
  }

  /// Last hydrated folder vault key (for tests).
  String? folderVaultKey;

  @override
  Future<void> setFolderVaultKey(String hexKey) async {
    _guard();
    folderVaultKey = hexKey;
  }

  @override
  Future<void> clearServerSecret(String serverId) async {
    _guard();
    serverSecrets.remove(serverId);
    serverAuthTokens.remove(serverId);
    serverTotpSecrets.remove(serverId);
  }

  @override
  Future<Capabilities> testServerConnection(ServerConfig config) async {
    _guard();
    return const Capabilities(
      supportsPagination: true,
      supportsServerSearch: true,
      supportsThumbnails: true,
      supportsDirectLink: true,
      supportsOfflineDl: false,
    );
  }

  @override
  Future<ServerConnectionTestResult> testServerConnectionWithOtp(
    ServerConfig config, {
    String? otpCode,
    String? totpSecret,
  }) async {
    _guard();
    if (testConnectionRequires2fa &&
        config.serverType == ServerType.openList &&
        (totpSecret == null || totpSecret.trim().isEmpty)) {
      if (otpCode == null || otpCode.trim() != expected2faCode) {
        throw const CoreFfiError(
          code: CoreErrorCode.twoFactorRequired,
          message: 'invalid 2fa code',
        );
      }
      return ServerConnectionTestResult(
        capabilities: await testServerConnection(config),
        authToken: 'jwt-verified-${otpCode.trim()}',
      );
    }
    return ServerConnectionTestResult(
      capabilities: await testServerConnection(config),
      authToken: config.serverType == ServerType.openList
          ? 'jwt-default-session'
          : null,
    );
  }

  @override
  Future<StorageSpaceInfo?> getStorageSpace(
    String serverId, {
    String? path,
  }) async {
    _guard();
    final key = path == null || path.isEmpty ? serverId : '$serverId::$path';
    return storageSpaces[key] ?? storageSpaces[serverId];
  }

  @override
  Future<List<FileEntry>> sortFileEntriesAsync({
    required List<FileEntry> entries,
    required String sortBy,
    required bool ascending,
    String? locale,
  }) async => _sortEntries(
    entries: entries,
    sortBy: sortBy,
    ascending: ascending,
    locale: locale,
  );

  @override
  Future<List<String>> classifyEntryBucketsAsync(List<String> names) async =>
      names.map(_fakeBucketForName).toList(growable: false);

  List<FileEntry> _sortEntries({
    required List<FileEntry> entries,
    required String sortBy,
    required bool ascending,
    String? locale,
  }) {
    final sorted = [...entries];
    final key = sortBy.toLowerCase();
    sorted.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      int cmp;
      if (key == 'size') {
        cmp = a.size.compareTo(b.size);
        if (cmp == 0) cmp = _compareNatural(a.name, b.name);
      } else if (key == 'modified' ||
          key == 'modified_at' ||
          key == 'modifiedat') {
        cmp = a.modifiedAt.compareTo(b.modifiedAt);
        if (cmp == 0) cmp = _compareNatural(a.name, b.name);
      } else {
        cmp = _compareNatural(a.name, b.name);
      }
      return ascending ? cmp : -cmp;
    });
    return List<FileEntry>.unmodifiable(sorted);
  }

  static String _fakeBucketForName(String raw) {
    var s = raw.trim();
    final prefix = RegExp(r'^(?:\[[^\]]+\]|【[^】]+】|\([^)]+\)|（[^）]+）)\s*');
    while (true) {
      final m = prefix.firstMatch(s);
      if (m == null) break;
      final rest = s.substring(m.end).trimLeft();
      if (rest.isEmpty) break;
      s = rest;
    }
    s = s.replaceFirst(
      RegExp(r'^[「」『』【】\[\]()（）《》〈〉\s!@#\$%\^&\*\-_+=.,:;]+'),
      '',
    );
    if (s.isEmpty) return '#';
    final ch = s[0];
    final code = ch.codeUnitAt(0);
    if (code >= 0x41 && code <= 0x5A) return ch;
    if (code >= 0x61 && code <= 0x7A) return ch.toUpperCase();
    // Minimal deterministic Pinyin/Kana table for headless widget tests.
    const table = <String, String>{
      '阿': 'A',
      '啊': 'A',
      'あ': 'A',
      'ア': 'A',
      '北': 'B',
      '成': 'C',
      '大': 'D',
      'ド': 'D',
      '恶': 'E',
      '飞': 'F',
      '功': 'G',
      'ガ': 'G',
      '黑': 'H',
      '进': 'J',
      '柯': 'K',
      'か': 'K',
      '流': 'L',
      '名': 'M',
      '哪': 'N',
      'ニ': 'N',
      '偶': 'O',
      '飘': 'P',
      'ポ': 'P',
      '千': 'Q',
      '热': 'R',
      '三': 'S',
      'す': 'S',
      '唐': 'T',
      '无': 'W',
      'ワ': 'W',
      '西': 'X',
      '英': 'Y',
      '战': 'Z',
      '葬': 'Z',
    };
    return table[ch] ?? '#';
  }

  static final RegExp _numChunk = RegExp(r'(\d+|\D+)');

  static int _compareNatural(String a, String b) {
    final ma = _numChunk
        .allMatches(a.toLowerCase())
        .map((m) => m.group(0)!)
        .toList();
    final mb = _numChunk
        .allMatches(b.toLowerCase())
        .map((m) => m.group(0)!)
        .toList();
    final len = ma.length < mb.length ? ma.length : mb.length;
    for (var i = 0; i < len; i += 1) {
      final sa = ma[i];
      final sb = mb[i];
      final na = int.tryParse(sa);
      final nb = int.tryParse(sb);
      final cmp = (na != null && nb != null)
          ? na.compareTo(nb)
          : sa.compareTo(sb);
      if (cmp != 0) return cmp;
    }
    return ma.length.compareTo(mb.length);
  }

  @override
  Future<DirPage> listDirectory({
    required String serverId,
    required String path,
    required int page,
    required int perPage,
    required bool refresh,
    String? password,
  }) async {
    _guard();
    listDirectoryCalls += 1;
    if (serversRequiring2fa.contains(serverId)) {
      throw const CoreFfiError(
        code: CoreErrorCode.twoFactorRequired,
        message: '2FA code required',
      );
    }
    if (lockedDirectories.contains(path) &&
        (password == null || password.isEmpty)) {
      throw CoreFfiError(code: CoreErrorCode.passwordRequired, message: path);
    }
    final all = _tree[path] ?? const <FileEntry>[];
    final safePage = page < 1 ? 1 : page;
    final start = perPage > 0 ? (safePage - 1) * perPage : 0;
    final slice = start >= all.length
        ? const <FileEntry>[]
        : (perPage > 0
              ? all.sublist(
                  start,
                  (start + perPage) > all.length ? all.length : start + perPage,
                )
              : all);
    final hasMore = perPage > 0 && (start + slice.length) < all.length;
    return DirPage(
      path: path,
      entries: slice,
      total: all.length,
      page: safePage,
      perPage: perPage,
      hasMore: hasMore,
      fromCache: !refresh,
    );
  }

  @override
  Stream<DirUpdatedEvent> subscribeDirUpdates() => _dirUpdates.stream;

  @override
  Future<DirPage> searchFiles({
    required String serverId,
    required String parent,
    required String keyword,
    required int page,
    required int perPage,
  }) async {
    _guard();
    final needle = keyword.toLowerCase();
    final matches = <FileEntry>[
      for (final entries in _tree.values)
        for (final entry in entries)
          if (entry.path.startsWith(parent) &&
              entry.name.toLowerCase().contains(needle))
            entry,
    ];
    return DirPage(
      path: parent,
      entries: matches,
      total: matches.length,
      page: page,
      perPage: perPage,
      hasMore: false,
      fromCache: false,
    );
  }

  @override
  Future<void> createFolder({
    required String serverId,
    required String path,
  }) async {
    _guard();
    final parent = _parentOf(path);
    final name = path.split('/').last;
    _tree[parent] = <FileEntry>[
      ...?_tree[parent],
      FileEntry(
        name: name,
        path: path,
        isDir: true,
        size: 0,
        modifiedAt: 1714650000,
        fileType: FileType.directory,
        thumbUrl: null,
        etag: null,
        sign: null,
      ),
    ];
    _tree.putIfAbsent(path, () => const <FileEntry>[]);
  }

  void _rewriteSubtree({
    required String oldPrefix,
    required String newPrefix,
    required bool removeOld,
  }) {
    final normOld = _normPath(oldPrefix);
    final normNew = _normPath(newPrefix);
    if (normOld == normNew) return;
    final matchingKeys = _tree.keys
        .where((k) => k == normOld || k.startsWith('$normOld/'))
        .toList(growable: false);
    for (final key in matchingKeys) {
      final suffix = key.substring(normOld.length);
      final targetKey = '$normNew$suffix';
      final oldEntries = _tree[key] ?? const <FileEntry>[];
      _tree[targetKey] = oldEntries
          .map((e) {
            final childPath = e.path.startsWith('$normOld/')
                ? '$normNew${e.path.substring(normOld.length)}'
                : (targetKey == '/' ? '/${e.name}' : '$targetKey/${e.name}');
            return FileEntry(
              name: e.name,
              path: childPath,
              isDir: e.isDir,
              size: e.size,
              modifiedAt: e.modifiedAt,
              fileType: e.fileType,
              thumbUrl: e.thumbUrl,
              etag: e.etag,
              sign: e.sign,
            );
          })
          .toList(growable: false);
      if (removeOld) {
        _tree.remove(key);
      }
    }
  }

  @override
  Future<void> renameItem({
    required String serverId,
    required String path,
    required String newName,
  }) async {
    _guard();
    final normPath = _normPath(path);
    final parent = _parentOf(normPath);
    final newPath = parent == '/' ? '/$newName' : '$parent/$newName';
    final entries = _tree[parent] ?? const <FileEntry>[];
    var renamedDir = false;
    _tree[parent] = <FileEntry>[
      for (final entry in entries)
        if (entry.path == normPath)
          () {
            if (entry.isDir) renamedDir = true;
            return FileEntry(
              name: newName,
              path: newPath,
              isDir: entry.isDir,
              size: entry.size,
              modifiedAt: entry.modifiedAt,
              fileType: entry.fileType,
              thumbUrl: entry.thumbUrl,
              etag: entry.etag,
              sign: entry.sign,
            );
          }()
        else
          entry,
    ];
    if (renamedDir) {
      _rewriteSubtree(oldPrefix: normPath, newPrefix: newPath, removeOld: true);
    }
    _migratePlaybackProgressSubtree(
      serverId: serverId,
      oldPath: normPath,
      newPath: newPath,
    );
  }

  @override
  Future<void> copyItems({
    required String serverId,
    required String srcDir,
    required String dstDir,
    required List<String> names,
  }) async {
    _guard();
    final normSrc = _normPath(srcDir);
    final normDst = _normPath(dstDir);
    final srcList = _tree[normSrc] ?? const <FileEntry>[];
    final dstList = List<FileEntry>.of(_tree[normDst] ?? const <FileEntry>[]);
    for (final name in names) {
      final found = srcList.where((e) => e.name == name).firstOrNull;
      if (found != null) {
        final newPath = normDst == '/' ? '/$name' : '$normDst/$name';
        dstList.removeWhere((e) => e.name == name);
        dstList.add(
          FileEntry(
            name: found.name,
            path: newPath,
            isDir: found.isDir,
            size: found.size,
            modifiedAt: found.modifiedAt,
            fileType: found.fileType,
            thumbUrl: found.thumbUrl,
            etag: found.etag,
            sign: found.sign,
          ),
        );
        if (found.isDir) {
          _rewriteSubtree(
            oldPrefix: found.path,
            newPrefix: newPath,
            removeOld: false,
          );
        }
      }
    }
    _tree[normDst] = dstList;
  }

  @override
  Future<void> moveItems({
    required String serverId,
    required String srcDir,
    required String dstDir,
    required List<String> names,
  }) async {
    final normSrc = _normPath(srcDir);
    final normDst = _normPath(dstDir);
    await copyItems(
      serverId: serverId,
      srcDir: srcDir,
      dstDir: dstDir,
      names: names,
    );
    if (normSrc != normDst) {
      for (final name in names) {
        final oldPath = normSrc == '/' ? '/$name' : '$normSrc/$name';
        final newPath = normDst == '/' ? '/$name' : '$normDst/$name';
        _migratePlaybackProgressSubtree(
          serverId: serverId,
          oldPath: oldPath,
          newPath: newPath,
        );
      }
      _deleteTreeItemsOnly(
        serverId: serverId,
        dirPath: srcDir,
        names: names,
        recordCall: true,
      );
    }
  }

  /// Recorded `(dirPath, names)` delete invocations for assertions.
  final List<({String dirPath, List<String> names})> deleteCalls =
      <({String dirPath, List<String> names})>[];

  void _deleteTreeItemsOnly({
    required String serverId,
    required String dirPath,
    required List<String> names,
    required bool recordCall,
  }) {
    final normDir = _normPath(dirPath);
    if (recordCall) {
      deleteCalls.add((dirPath: dirPath, names: List<String>.of(names)));
    }
    final current = _tree[normDir] ?? const <FileEntry>[];
    for (final entry in current) {
      if (entry.isDir && names.contains(entry.name)) {
        final prefix = _normPath(entry.path);
        _tree.removeWhere((k, _) => k == prefix || k.startsWith('$prefix/'));
      }
    }
    _tree[normDir] = <FileEntry>[
      for (final entry in current)
        if (!names.contains(entry.name)) entry,
    ];
  }

  @override
  Future<void> deleteItems({
    required String serverId,
    required String dirPath,
    required List<String> names,
  }) async {
    _guard();
    final normDir = _normPath(dirPath);
    for (final name in names) {
      final path = normDir == '/' ? '/$name' : '$normDir/$name';
      _deletePlaybackProgressSubtree(serverId: serverId, path: path);
    }
    _deleteTreeItemsOnly(
      serverId: serverId,
      dirPath: dirPath,
      names: names,
      recordCall: true,
    );
  }

  @override
  Future<String> resolvePlaybackUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    _guard();
    resolvePlaybackCalls += 1;
    return 'http://127.0.0.1:12345/stream/test-token/session-1?path=$path';
  }

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    _guard();
    resolvePassthroughCalls += 1;
    return 'http://127.0.0.1:12345/stream/test-token/passthrough-1?path=$path';
  }

  static const List<String> _coverStems = <String>[
    'folder',
    'poster',
    'cover',
    'backdrop',
    'fanart',
  ];
  static const List<String> _coverExts = <String>['jpg', 'jpeg', 'png', 'webp'];

  /// Number of `resolveFolderCover` calls made (used by cache-invalidation tests).
  int resolveFolderCoverCalls = 0;

  @override
  Future<String?> resolveFolderCover({
    required String serverId,
    required String dirPath,
  }) async {
    _guard();
    resolveFolderCoverCalls += 1;
    final entries = _tree[dirPath] ?? const <FileEntry>[];
    FileEntry? best;
    var bestStem = 999;
    var bestExt = 999;
    for (final entry in entries) {
      if (entry.isDir) continue;
      final lower = entry.name.toLowerCase();
      final dot = lower.lastIndexOf('.');
      if (dot <= 0) continue;
      final stemIdx = _coverStems.indexOf(lower.substring(0, dot));
      final extIdx = _coverExts.indexOf(lower.substring(dot + 1));
      if (stemIdx < 0 || extIdx < 0) continue;
      if (stemIdx < bestStem || (stemIdx == bestStem && extIdx < bestExt)) {
        best = entry;
        bestStem = stemIdx;
        bestExt = extIdx;
      }
    }
    if (best == null) return null;
    return best.thumbUrl ??
        'http://127.0.0.1:12345/stream/test-token/cover?path=${best.path}';
  }

  @override
  Future<void> setProxyMemoryCap(int maxCacheBytes) async {
    _guard();
    lastProxyMemoryCap = maxCacheBytes;
  }

  @override
  Future<List<ArchiveEntryInfo>> peekArchive({
    required String serverId,
    required String remotePath,
    String? password,
  }) async {
    _guard();
    return archiveEntries[remotePath] ??
        const <ArchiveEntryInfo>[
          ArchiveEntryInfo(
            name: '001.jpg',
            compressedSize: 102400,
            uncompressedSize: 102400,
            compressionMethod: 0,
            localHeaderOffset: 0,
            isDir: false,
          ),
          ArchiveEntryInfo(
            name: 'readme.txt',
            compressedSize: 64,
            uncompressedSize: 96,
            compressionMethod: 8,
            localHeaderOffset: 102500,
            isDir: false,
          ),
        ];
  }

  @override
  Future<Uint8List> extractArchiveEntry({
    required String serverId,
    required String remotePath,
    required String entryName,
    String? password,
  }) async {
    _guard();
    final seeded =
        archiveEntryContents['$remotePath::$entryName'] ??
        archiveEntryContents[entryName];
    if (seeded != null) return seeded;
    return Uint8List.fromList(utf8.encode('Extracted content of $entryName'));
  }

  /// Optional paired TV server returned by [takePairedTvServer] in tests.
  ServerConfig? pendingPairedTvServer;

  /// Counts invocations of [stopTvPairing] for lifecycle assertions.
  int stopTvPairingCalls = 0;

  @override
  Future<PairingSessionInfo> startTvPairing() async {
    _guard();
    return const PairingSessionInfo(
      url: 'http://192.168.1.42:53210/pair?token=fake-token',
      pin: '482910',
      port: 53210,
    );
  }

  @override
  Future<void> stopTvPairing() async {
    stopTvPairingCalls += 1;
  }

  @override
  Future<ServerConfig?> takePairedTvServer() async {
    final next = pendingPairedTvServer;
    pendingPairedTvServer = null;
    return next;
  }

  @override
  Future<TransferTask> enqueueDownload({
    required String serverId,
    required String remotePath,
    required String localPath,
  }) async {
    _guard();
    final task = TransferTask(
      id: 'task-${_transfers.length + 1}',
      serverId: serverId,
      direction: TransferDirection.download,
      remotePath: remotePath,
      localPath: localPath,
      fileName: remotePath.split('/').last,
      totalBytes: 4096,
      transferredBytes: 0,
      status: TransferStatus.pending,
      errorMessage: null,
      etag: null,
      createdAt: 1714650000000,
      updatedAt: 1714650000000,
    );
    _transfers.insert(0, task);
    return task;
  }

  @override
  Future<TransferTask> enqueueUpload({
    required String serverId,
    required String localPath,
    required String remotePath,
  }) async {
    _guard();
    final task = TransferTask(
      id: 'task-${_transfers.length + 1}',
      serverId: serverId,
      direction: TransferDirection.upload,
      remotePath: remotePath,
      localPath: localPath,
      fileName: remotePath.split('/').last,
      totalBytes: 8192,
      transferredBytes: 0,
      status: TransferStatus.pending,
      errorMessage: null,
      etag: null,
      createdAt: 1714650000000,
      updatedAt: 1714650000000,
    );
    _transfers.insert(0, task);
    return task;
  }

  @override
  Future<void> pauseTransfer(String taskId) async {
    _guard();
    _updateTransferStatus(taskId, TransferStatus.paused);
  }

  @override
  Future<TransferTask> resumeTransfer(String taskId) async {
    _guard();
    _updateTransferStatus(taskId, TransferStatus.running);
    return _transfers.firstWhere((t) => t.id == taskId);
  }

  @override
  Future<void> setTransferSpeedLimit(int bytesPerSec) async {
    _guard();
    lastTransferSpeedLimit = bytesPerSec;
  }

  @override
  Future<List<TransferTask>> listTransfers() async {
    _guard();
    return List<TransferTask>.unmodifiable(_transfers);
  }

  @override
  Future<void> removeTransfer(String taskId) async {
    _transfers.removeWhere((t) => t.id == taskId);
  }

  @override
  Future<void> clearTransfers() async {
    _transfers.removeWhere(
      (t) =>
          t.status == TransferStatus.completed ||
          t.status == TransferStatus.failed ||
          t.status == TransferStatus.cancelled,
    );
  }

  @override
  Future<void> cancelTransfer(String taskId) async {
    _guard();
    _updateTransferStatus(taskId, TransferStatus.cancelled);
  }

  void _updateTransferStatus(String taskId, TransferStatus status) {
    for (var index = 0; index < _transfers.length; index += 1) {
      final task = _transfers[index];
      if (task.id != taskId) continue;
      _transfers[index] = TransferTask(
        id: task.id,
        serverId: task.serverId,
        direction: task.direction,
        remotePath: task.remotePath,
        localPath: task.localPath,
        fileName: task.fileName,
        totalBytes: task.totalBytes,
        transferredBytes: task.transferredBytes,
        status: status,
        errorMessage: task.errorMessage,
        errorCode: task.errorCode,
        etag: task.etag,
        createdAt: task.createdAt,
        updatedAt: task.updatedAt,
      );
    }
  }

  @override
  Stream<TransferProgressEvent> subscribeTransferProgress() =>
      _progressEvents.stream;

  /// Optional per-server account permissions used by read-only UI tests.
  final Map<String, AccountPermissions> permissionsByServer =
      <String, AccountPermissions>{};

  /// Optional per-path permissions (keyed by `'$serverId:$path'` or `path`) for
  /// testing read-only local directories.
  final Map<String, AccountPermissions> permissionsByPath =
      <String, AccountPermissions>{};

  @override
  Future<AccountPermissions> getServerPermissions(
    String serverId, {
    String? path,
  }) async {
    _guard();
    if (path != null) {
      final exact =
          permissionsByPath['$serverId:$path'] ?? permissionsByPath[path];
      if (exact != null) return exact;
    }
    return permissionsByServer[serverId] ??
        const AccountPermissions(
          canWrite: true,
          canRename: true,
          canMove: true,
          canCopy: true,
          canDelete: true,
          canOfflineDl: true,
          isReadOnly: false,
        );
  }

  /// Seeded server-side OpenList offline download tools for headless tests.
  List<String> offlineTools = <String>['SimpleHttp'];

  /// Seeded server-side OpenList offline download tasks for headless tests.
  final List<OfflineDownloadTask> offlineTasks = <OfflineDownloadTask>[];

  @override
  Future<ShareLinkInfo> resolveShareLink({
    required String serverId,
    required String path,
    String? password,
  }) async {
    _guard();
    final srv = _servers.where((s) => s.id == serverId).firstOrNull;
    final isWebDav = srv?.serverType == ServerType.webDav;
    return ShareLinkInfo(
      url: isWebDav
          ? 'https://demo.example.invalid/dav$path'
          : 'https://demo.example.invalid/d$path?sign=fake-signed-token',
      isDirect: !isWebDav,
      requiresAuth: isWebDav,
      providerLabel: isWebDav ? 'WebDAV' : 'OpenList',
      warning: isWebDav
          ? 'WebDAV link requires account credentials to open.'
          : null,
    );
  }

  @override
  Future<List<String>> listOfflineDownloadTools(String serverId) async {
    _guard();
    final srv = _servers.where((s) => s.id == serverId).firstOrNull;
    if (srv?.serverType != ServerType.openList) return const <String>[];
    return List<String>.from(offlineTools);
  }

  @override
  Future<List<OfflineDownloadTask>> addOfflineDownload({
    required String serverId,
    required String path,
    required List<String> urls,
    required String tool,
    required String deletePolicy,
  }) async {
    _guard();
    final created = <OfflineDownloadTask>[];
    for (final url in urls) {
      final task = OfflineDownloadTask(
        id: 'off-${offlineTasks.length + 1}',
        name: 'download $url to ($path)',
        state: 0,
        status: 'pending',
        progress: 0,
        error: '',
        totalBytes: -1,
        creator: 'tester',
      );
      offlineTasks.insert(0, task);
      created.add(task);
    }
    return created;
  }

  @override
  Future<List<OfflineDownloadTask>> listOfflineTasks(String serverId) async {
    _guard();
    return List<OfflineDownloadTask>.from(offlineTasks);
  }

  @override
  Future<void> cancelOfflineTask({
    required String serverId,
    required String tid,
  }) async {
    _guard();
    for (var i = 0; i < offlineTasks.length; i++) {
      final t = offlineTasks[i];
      if (t.id == tid) {
        offlineTasks[i] = OfflineDownloadTask(
          id: t.id,
          name: t.name,
          state: 4,
          status: 'canceled',
          progress: t.progress,
          error: t.error,
          totalBytes: t.totalBytes,
          creator: t.creator,
        );
      }
    }
  }

  @override
  Future<void> deleteOfflineTask({
    required String serverId,
    required String tid,
  }) async {
    _guard();
    offlineTasks.removeWhere((t) => t.id == tid);
  }

  @override
  Future<void> retryOfflineTask({
    required String serverId,
    required String tid,
  }) async {
    _guard();
    for (var i = 0; i < offlineTasks.length; i++) {
      final t = offlineTasks[i];
      if (t.id == tid) {
        offlineTasks[i] = OfflineDownloadTask(
          id: t.id,
          name: t.name,
          state: 0,
          status: 'pending',
          progress: 0,
          error: '',
          totalBytes: t.totalBytes,
          creator: t.creator,
        );
      }
    }
  }

  @override
  Future<void> clearDoneOfflineTasks(String serverId) async {
    _guard();
    offlineTasks.removeWhere(
      (t) => t.state == 2 || t.state == 4 || t.state == 7,
    );
  }

  /// Seeded local roots returned by [listLocalRoots] in headless tests.
  List<LocalRootEntry> localRoots = const <LocalRootEntry>[
    LocalRootEntry(name: 'Home', path: '/home/demo', kind: 'home'),
    LocalRootEntry(
      name: 'Downloads',
      path: '/home/demo/Downloads',
      kind: 'downloads',
    ),
  ];

  @override
  Future<List<LocalRootEntry>> listLocalRoots() async =>
      List<LocalRootEntry>.from(localRoots);

  /// Records the last resolved items passed to [transferItemsResolved] (for tests).
  List<ResolvedTransferItem> lastResolvedTransferItems =
      const <ResolvedTransferItem>[];

  static String _suggestFakeUniqueName(
    String name,
    bool isDir,
    bool Function(String candidate) exists,
  ) {
    String stem = name;
    String ext = '';
    if (!isDir) {
      final dot = name.lastIndexOf('.');
      if (dot > 0) {
        stem = name.substring(0, dot);
        ext = name.substring(dot);
      }
    }
    for (var i = 1; i < 1000; i++) {
      final cand = '$stem ($i)$ext';
      if (!exists(cand)) return cand;
    }
    return '$stem (copy)$ext';
  }

  static String _normPath(String raw) => normalizeVirtualPath(raw);

  @override
  Future<List<TransferConflictInfo>> probeTransferConflicts({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
  }) async {
    _guard();
    final normSrc = _normPath(srcDir);
    final normDst = _normPath(dstDir);
    final isSameLocation = srcServerId == dstServerId && normSrc == normDst;
    final srcList = _tree[normSrc] ?? const <FileEntry>[];
    final dstList = _tree[normDst] ?? const <FileEntry>[];
    final dstByName = <String, FileEntry>{for (final e in dstList) e.name: e};
    final srcByName = <String, FileEntry>{for (final e in srcList) e.name: e};
    final reserved = <String>{...dstByName.keys, ...names};
    final conflicts = <TransferConflictInfo>[];
    for (final name in names) {
      final dst = dstByName[name];
      if (dst == null) continue;
      final src = srcByName[name];
      final srcIsDir = src?.isDir ?? dst.isDir;
      final suggested = _suggestFakeUniqueName(
        name,
        srcIsDir,
        reserved.contains,
      );
      reserved.add(suggested);
      conflicts.add(
        TransferConflictInfo(
          name: name,
          isSameLocation: isSameLocation,
          srcIsDir: srcIsDir,
          srcSize: src?.size ?? 0,
          srcModifiedAt: src?.modifiedAt ?? 0,
          dstIsDir: dst.isDir,
          dstSize: dst.size,
          dstModifiedAt: dst.modifiedAt,
          suggestedRename: suggested,
        ),
      );
    }
    return conflicts;
  }

  @override
  Future<List<TransferTask>> transferItemsResolved({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<ResolvedTransferItem> items,
    required bool isMove,
  }) async {
    _guard();
    lastResolvedTransferItems = List<ResolvedTransferItem>.unmodifiable(items);
    if (items.isEmpty) return const <TransferTask>[];
    final normSrc = _normPath(srcDir);
    final normDst = _normPath(dstDir);
    if (srcServerId == dstServerId) {
      final srcList = List<FileEntry>.from(
        _tree[normSrc] ?? const <FileEntry>[],
      );
      final dstList = normSrc == normDst
          ? srcList
          : List<FileEntry>.from(_tree[normDst] ?? const <FileEntry>[]);
      for (final item in items) {
        final idx = srcList.indexWhere((e) => e.name == item.srcName);
        if (idx < 0) continue;
        final srcEntry = srcList[idx];
        final targetPath = normDst == '/'
            ? '/${item.dstName}'
            : '$normDst/${item.dstName}';
        if (normSrc == normDst && item.srcName == item.dstName) {
          continue;
        }
        final existingIdx = dstList.indexWhere((e) => e.name == item.dstName);
        if (existingIdx >= 0) {
          if (!item.overwrite) {
            throw CoreFfiError(
              code: CoreErrorCode.conflict,
              message: 'file [${item.dstName}] exists',
            );
          }
          dstList.removeAt(existingIdx);
        }
        dstList.add(
          FileEntry(
            name: item.dstName,
            path: targetPath,
            isDir: srcEntry.isDir,
            size: srcEntry.size,
            modifiedAt: srcEntry.modifiedAt,
            fileType: srcEntry.fileType,
            thumbUrl: srcEntry.thumbUrl,
            etag: srcEntry.etag,
            sign: srcEntry.sign,
          ),
        );
        if (srcEntry.isDir) {
          _rewriteSubtree(
            oldPrefix: srcEntry.path,
            newPrefix: targetPath,
            removeOld: isMove,
          );
        }
        if (isMove) {
          srcList.removeWhere((e) => e.name == item.srcName);
          _migratePlaybackProgressSubtree(
            serverId: srcServerId,
            oldPath: srcEntry.path,
            newPath: targetPath,
          );
        }
      }
      _tree[normSrc] = srcList;
      _tree[normDst] = dstList;
      return const <TransferTask>[];
    }
    final tasks = <TransferTask>[];
    for (final item in items) {
      final dstPath = normDst == '/'
          ? '/${item.dstName}'
          : '$normDst/${item.dstName}';
      final direction = dstServerId == '__local__'
          ? TransferDirection.download
          : (srcServerId == '__local__'
                ? TransferDirection.upload
                : TransferDirection.relay);
      final ts = _nextTimestampMs();
      final task = TransferTask(
        id: 'tx-${_transfers.length + 1}',
        serverId: dstServerId == '__local__' ? srcServerId : dstServerId,
        direction: direction,
        remotePath: dstPath,
        localPath: srcServerId == '__local__'
            ? '$normSrc/${item.srcName}'
            : dstPath,
        fileName: item.dstName,
        totalBytes: 1024,
        transferredBytes: 1024,
        status: TransferStatus.completed,
        errorMessage: null,
        errorCode: null,
        etag: null,
        createdAt: ts,
        updatedAt: ts,
      );
      _transfers.insert(0, task);
      tasks.add(task);
    }
    return tasks;
  }

  @override
  Future<List<TransferTask>> transferItems({
    required String srcServerId,
    required String srcDir,
    required String dstServerId,
    required String dstDir,
    required List<String> names,
    required bool isMove,
  }) async {
    _guard();
    if (srcServerId == dstServerId) {
      if (isMove) {
        await moveItems(
          serverId: srcServerId,
          srcDir: srcDir,
          dstDir: dstDir,
          names: names,
        );
      } else {
        await copyItems(
          serverId: srcServerId,
          srcDir: srcDir,
          dstDir: dstDir,
          names: names,
        );
      }
      return const <TransferTask>[];
    }
    final tasks = <TransferTask>[];
    for (final name in names) {
      final dstPath = dstDir == '/' ? '/$name' : '$dstDir/$name';
      final direction = dstServerId == '__local__'
          ? TransferDirection.download
          : (srcServerId == '__local__'
                ? TransferDirection.upload
                : TransferDirection.relay);
      final ts = _nextTimestampMs();
      final task = TransferTask(
        id: 'tx-${_transfers.length + 1}',
        serverId: dstServerId == '__local__' ? srcServerId : dstServerId,
        direction: direction,
        remotePath: dstPath,
        localPath: srcServerId == '__local__' ? '$srcDir/$name' : dstPath,
        fileName: name,
        totalBytes: 1024,
        transferredBytes: 1024,
        status: TransferStatus.completed,
        errorMessage: null,
        errorCode: null,
        etag: null,
        createdAt: ts,
        updatedAt: ts,
      );
      _transfers.insert(0, task);
      tasks.add(task);
    }
    return tasks;
  }

  static String? _rewriteSubtreePath(
    String path,
    String oldNorm,
    String newNorm,
  ) {
    final norm = _normPath(path);
    if (norm == oldNorm) return newNorm;
    if (norm.startsWith('$oldNorm/')) {
      return '$newNorm${norm.substring(oldNorm.length)}';
    }
    return null;
  }

  static String? _normalizeFakeCoverPath(String? raw) {
    if (raw == null) return null;
    if (raw.contains('\u0000')) {
      throw const CoreFfiError(
        code: CoreErrorCode.invalidArgument,
        message: 'cover_path must not contain NUL bytes',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('file://') ||
        lower.startsWith('local://') ||
        lower.startsWith('content://') ||
        lower.startsWith('data:') ||
        lower.startsWith('blob:') ||
        trimmed.contains('://')) {
      throw const CoreFfiError(
        code: CoreErrorCode.invalidArgument,
        message: 'cover_path must be a virtual path, not a URL',
      );
    }
    final normalized = _normPath(trimmed);
    if (normalized == '/') {
      throw const CoreFfiError(
        code: CoreErrorCode.invalidArgument,
        message: 'cover_path must point to a file, not /',
      );
    }
    return normalized;
  }

  void _migratePlaybackProgressSubtree({
    required String serverId,
    required String oldPath,
    required String newPath,
  }) {
    final oldNorm = _normPath(oldPath);
    final newNorm = _normPath(newPath);
    if (oldNorm == newNorm || oldNorm == '/') return;
    final snapshot = _progress.entries
        .where((e) => e.value.serverId == serverId)
        .toList(growable: false);
    for (final entry in snapshot) {
      final item = entry.value;
      final migratedPath = _rewriteSubtreePath(
        item.remotePath,
        oldNorm,
        newNorm,
      );
      final migratedCover = item.coverPath == null
          ? null
          : (_rewriteSubtreePath(item.coverPath!, oldNorm, newNorm) ??
                item.coverPath);
      if (migratedPath == null && migratedCover == item.coverPath) {
        continue;
      }
      final nextPath = migratedPath ?? item.remotePath;
      final nextKey = '$serverId:$nextPath';
      if (migratedPath != null) {
        _progress.remove(entry.key);
      }
      final existingTarget = _progress[nextKey];
      _progress[nextKey] = PlaybackProgress(
        serverId: item.serverId,
        remotePath: nextPath,
        positionMs: item.positionMs,
        durationMs: item.durationMs,
        updatedAt: item.updatedAt,
        coverPath: migratedCover ?? existingTarget?.coverPath,
      );
    }
  }

  void _deletePlaybackProgressSubtree({
    required String serverId,
    required String path,
  }) {
    final norm = _normPath(path);
    final snapshot = _progress.entries
        .where((e) => e.value.serverId == serverId)
        .toList(growable: false);
    for (final entry in snapshot) {
      final item = entry.value;
      final itemNorm = _normPath(item.remotePath);
      final inDeletedSubtree =
          norm == '/' || itemNorm == norm || itemNorm.startsWith('$norm/');
      if (inDeletedSubtree) {
        _progress.remove(entry.key);
        continue;
      }
      final cover = item.coverPath;
      if (cover != null) {
        final coverNorm = _normPath(cover);
        if (norm == '/' ||
            coverNorm == norm ||
            coverNorm.startsWith('$norm/')) {
          _progress[entry.key] = PlaybackProgress(
            serverId: item.serverId,
            remotePath: item.remotePath,
            positionMs: item.positionMs,
            durationMs: item.durationMs,
            updatedAt: item.updatedAt,
            coverPath: null,
          );
        }
      }
    }
  }

  @override
  Future<void> savePlaybackProgress(PlaybackProgress progress) async {
    _guard();
    final key = '${progress.serverId}:${progress.remotePath}';
    final normalizedCover = _normalizeFakeCoverPath(progress.coverPath);
    final existing = _progress[key];
    _progress[key] = PlaybackProgress(
      serverId: progress.serverId,
      remotePath: progress.remotePath,
      positionMs: progress.positionMs,
      durationMs: progress.durationMs,
      updatedAt: progress.updatedAt,
      coverPath: normalizedCover ?? existing?.coverPath,
    );
  }

  @override
  Future<PlaybackProgress?> getPlaybackProgress({
    required String serverId,
    required String remotePath,
  }) async {
    _guard();
    return _progress['$serverId:$remotePath'];
  }

  @override
  Future<List<PlaybackProgress>> listRecentPlaybackProgress({
    required String serverId,
    int limit = 12,
  }) async {
    _guard();
    final items =
        _progress.values
            .where(
              (p) =>
                  p.serverId == serverId &&
                  p.positionMs > 0 &&
                  !p.remotePath.toLowerCase().endsWith('.epub'),
            )
            .toList(growable: false)
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return items.take(limit.clamp(1, 50)).toList(growable: false);
  }

  /// Seeded cache stats returned by [getCacheStats] in headless tests.
  CacheStats fakeCacheStats = const CacheStats(
    dirCacheEntries: 3,
    dirCacheBytes: 12288,
    archiveCacheEntries: 1,
  );
  int clearDirCacheCalls = 0;
  int clearArchiveCacheCalls = 0;

  @override
  Future<CacheStats> getCacheStats() async {
    _guard();
    return fakeCacheStats;
  }

  @override
  Future<int> clearDirCache() async {
    _guard();
    clearDirCacheCalls += 1;
    final removed = fakeCacheStats.dirCacheEntries;
    fakeCacheStats = CacheStats(
      dirCacheEntries: 0,
      dirCacheBytes: 0,
      archiveCacheEntries: fakeCacheStats.archiveCacheEntries,
    );
    return removed;
  }

  @override
  Future<int> clearArchiveCache() async {
    _guard();
    clearArchiveCacheCalls += 1;
    final removed = fakeCacheStats.archiveCacheEntries;
    fakeCacheStats = CacheStats(
      dirCacheEntries: fakeCacheStats.dirCacheEntries,
      dirCacheBytes: fakeCacheStats.dirCacheBytes,
      archiveCacheEntries: 0,
    );
    return removed;
  }

  /// Optional override for [resolveExternalLaunchTarget] in tests.
  ExternalLaunchTarget Function({
    required String serverId,
    required String path,
    String? password,
  })?
  externalLaunchTargetOverride;

  int resolveExternalLaunchCalls = 0;

  @override
  Future<ExternalLaunchTarget> resolveExternalLaunchTarget({
    required String serverId,
    required String path,
    String? password,
  }) async {
    _guard();
    resolveExternalLaunchCalls += 1;
    final override = externalLaunchTargetOverride;
    if (override != null) {
      return override(serverId: serverId, path: path, password: password);
    }
    if (serverId == '__local__') {
      return ExternalLaunchTarget(
        url: path,
        headers: const <HeaderPair>[],
        isLocal: true,
        isDirectPassthrough: true,
        requiresAuth: false,
        mimeType: 'application/octet-stream',
        fallbackProxyUrl: null,
        size: 1024,
        providerLabel: 'Local',
      );
    }
    final srv = _servers.where((s) => s.id == serverId).firstOrNull;
    final isWebDav = srv?.serverType == ServerType.webDav;
    final lower = path.toLowerCase();
    final mime =
        lower.endsWith('.mkv') ||
            lower.endsWith('.mp4') ||
            lower.endsWith('.mov')
        ? 'video/mp4'
        : lower.endsWith('.mp3') || lower.endsWith('.flac')
        ? 'audio/mpeg'
        : lower.endsWith('.pdf')
        ? 'application/pdf'
        : 'application/octet-stream';
    final entry = _tree.values
        .expand((l) => l)
        .where((e) => e.path == path)
        .firstOrNull;
    return ExternalLaunchTarget(
      url: isWebDav
          ? 'https://demo.example.invalid/dav$path'
          : 'https://demo.example.invalid/d$path?sign=fake-direct',
      headers: isWebDav
          ? const <HeaderPair>[
              HeaderPair(name: 'Authorization', value: 'Basic ZGVtbzpkZW1v'),
            ]
          : const <HeaderPair>[],
      isLocal: false,
      isDirectPassthrough: !isWebDav,
      requiresAuth: isWebDav,
      mimeType: mime,
      fallbackProxyUrl: isWebDav ? 'http://127.0.0.1:41234/stream/fake' : null,
      size: entry?.size ?? 0,
      providerLabel: isWebDav ? 'WebDAV' : 'OpenList',
    );
  }

  final StreamController<LocalOpenListStatus> _sidecarEvents =
      StreamController<LocalOpenListStatus>.broadcast();

  /// Seeded in-memory Local OpenList sidecar state for Desktop UI & provider tests.
  LocalOpenListStatus fakeSidecarStatus = const LocalOpenListStatus(
    supported: true,
    phase: SidecarPhase.notInstalled,
    installed: false,
    installedVersion: '',
    binaryPath: '/tmp/orbis_fake/sidecar/openlist/bin/openlist',
    dataDir: '/tmp/orbis_fake/sidecar/openlist/data',
    port: 15244,
    bindLan: false,
    autoStart: true,
    localUrl: 'http://127.0.0.1:15244',
    lanUrl: '',
    mirrorPrefix: '',
    existing5244Detected: false,
    lastError: null,
    recentLogs: <String>[],
    downloadDoneBytes: 0,
    downloadTotalBytes: 0,
  );
  bool _sidecarInitialized = false;
  int sidecarStartCalls = 0;
  int sidecarStopCalls = 0;
  int sidecarInstallCalls = 0;

  LocalOpenListStatus _copySidecar({
    SidecarPhase? phase,
    bool? installed,
    String? installedVersion,
    int? port,
    bool? bindLan,
    bool? autoStart,
    String? mirrorPrefix,
    List<String>? recentLogs,
    int? downloadDoneBytes,
    int? downloadTotalBytes,
  }) {
    final nextPort = port ?? fakeSidecarStatus.port;
    final nextBindLan = bindLan ?? fakeSidecarStatus.bindLan;
    return LocalOpenListStatus(
      supported: fakeSidecarStatus.supported,
      phase: phase ?? fakeSidecarStatus.phase,
      installed: installed ?? fakeSidecarStatus.installed,
      installedVersion: installedVersion ?? fakeSidecarStatus.installedVersion,
      binaryPath: fakeSidecarStatus.binaryPath,
      dataDir: fakeSidecarStatus.dataDir,
      port: nextPort,
      bindLan: nextBindLan,
      autoStart: autoStart ?? fakeSidecarStatus.autoStart,
      localUrl: 'http://127.0.0.1:$nextPort',
      lanUrl: nextBindLan ? 'http://10.0.0.42:$nextPort' : '',
      mirrorPrefix: mirrorPrefix ?? fakeSidecarStatus.mirrorPrefix,
      existing5244Detected: fakeSidecarStatus.existing5244Detected,
      lastError: null,
      recentLogs: recentLogs ?? fakeSidecarStatus.recentLogs,
      downloadDoneBytes:
          downloadDoneBytes ?? fakeSidecarStatus.downloadDoneBytes,
      downloadTotalBytes:
          downloadTotalBytes ?? fakeSidecarStatus.downloadTotalBytes,
    );
  }

  @override
  Future<LocalOpenListStatus> getLocalOpenListStatus() async {
    _guard();
    return fakeSidecarStatus;
  }

  @override
  Future<LocalOpenListStatus> installLocalOpenList({
    String? mirrorPrefix,
  }) async {
    _guard();
    sidecarInstallCalls += 1;
    fakeSidecarStatus = _copySidecar(
      phase: SidecarPhase.downloading,
      mirrorPrefix: mirrorPrefix ?? fakeSidecarStatus.mirrorPrefix,
      downloadDoneBytes: 500,
      downloadTotalBytes: 1000,
    );
    _sidecarEvents.add(fakeSidecarStatus);
    fakeSidecarStatus = _copySidecar(
      phase: SidecarPhase.stopped,
      installed: true,
      installedVersion: 'v4.2.10',
      downloadDoneBytes: 1000,
      downloadTotalBytes: 1000,
      recentLogs: const <String>['installed v4.2.10'],
    );
    _sidecarEvents.add(fakeSidecarStatus);
    return fakeSidecarStatus;
  }

  @override
  Future<LocalOpenListStatus> importLocalOpenListBinary(
    String sourcePath,
  ) async {
    _guard();
    fakeSidecarStatus = _copySidecar(
      phase: SidecarPhase.stopped,
      installed: true,
      installedVersion: 'custom',
      recentLogs: <String>['imported $sourcePath'],
    );
    _sidecarEvents.add(fakeSidecarStatus);
    return fakeSidecarStatus;
  }

  @override
  Future<LocalOpenListStartResult> startLocalOpenList() async {
    _guard();
    sidecarStartCalls += 1;
    final initialPwd = _sidecarInitialized ? null : 'FakeInitPass12345678';
    _sidecarInitialized = true;
    fakeSidecarStatus = _copySidecar(
      phase: SidecarPhase.running,
      installed: true,
      installedVersion: fakeSidecarStatus.installedVersion.isEmpty
          ? 'v4.2.10'
          : fakeSidecarStatus.installedVersion,
      recentLogs: <String>[
        ...fakeSidecarStatus.recentLogs,
        'OpenList listening on ${fakeSidecarStatus.localUrl}',
      ],
    );
    _sidecarEvents.add(fakeSidecarStatus);
    return LocalOpenListStartResult(
      status: fakeSidecarStatus,
      initialAdminPassword: initialPwd,
    );
  }

  @override
  Future<LocalOpenListStatus> stopLocalOpenList() async {
    _guard();
    sidecarStopCalls += 1;
    fakeSidecarStatus = _copySidecar(
      phase: fakeSidecarStatus.installed
          ? SidecarPhase.stopped
          : SidecarPhase.notInstalled,
    );
    _sidecarEvents.add(fakeSidecarStatus);
    return fakeSidecarStatus;
  }

  @override
  Future<LocalOpenListStatus> updateLocalOpenListConfig(
    LocalOpenListConfigPatch patch,
  ) async {
    _guard();
    fakeSidecarStatus = _copySidecar(
      port: patch.preferredPort,
      bindLan: patch.bindLan,
      autoStart: patch.autoStart,
      mirrorPrefix: patch.mirrorPrefix,
    );
    _sidecarEvents.add(fakeSidecarStatus);
    return fakeSidecarStatus;
  }

  @override
  Future<String> resetLocalOpenListAdminPassword() async {
    _guard();
    _sidecarInitialized = true;
    return 'ResetAdminPass987654';
  }

  @override
  Future<LocalOpenListStatus> uninstallLocalOpenList({
    bool removeData = false,
  }) async {
    _guard();
    if (removeData) _sidecarInitialized = false;
    fakeSidecarStatus = _copySidecar(
      phase: SidecarPhase.notInstalled,
      installed: false,
      installedVersion: '',
      recentLogs: const <String>[],
    );
    _sidecarEvents.add(fakeSidecarStatus);
    return fakeSidecarStatus;
  }

  @override
  Stream<LocalOpenListStatus> subscribeLocalOpenListEvents() =>
      _sidecarEvents.stream;

  void _guard() {
    if (failEverything) {
      throw const CoreFfiError(
        code: CoreErrorCode.upstream,
        message: 'fake failure',
      );
    }
  }

  static String _parentOf(String path) {
    final segments = path
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.length <= 1) return '/';
    return '/${segments.sublist(0, segments.length - 1).join('/')}';
  }
}
