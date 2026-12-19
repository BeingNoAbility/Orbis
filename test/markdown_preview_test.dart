import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/core/providers/app_settings_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/features/preview/markdown_preview_view.dart';
import 'package:orbis/features/preview/text_preview_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

/// 1x1 transparent PNG bytes used when mocking network images in widget tests.
final Uint8List _kTransparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg==',
);

class _StringFakeHttpClient implements TextPreviewHttpClient {
  _StringFakeHttpClient(this.bytes);

  _StringFakeHttpClient.utf8(String text) : bytes = utf8.encode(text);

  final List<int> bytes;

  @override
  Future<List<int>> getBytes(Uri uri, {required int maxBytes}) async {
    return bytes.length > maxBytes ? bytes.sublist(0, maxBytes) : bytes;
  }
}

class _TrackingImageRepository extends FakeCoreRepository {
  _TrackingImageRepository({this.failFirstPath, List<LocalRootEntry>? roots})
    : _roots = roots ?? const <LocalRootEntry>[];

  final List<LocalRootEntry> _roots;
  final String? failFirstPath;
  bool _failedOnce = false;
  final List<({String serverId, String path})> passthroughCalls =
      <({String serverId, String path})>[];

  @override
  List<LocalRootEntry> listLocalRoots() => _roots;

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    passthroughCalls.add((serverId: serverId, path: path));
    if (failFirstPath != null && path == failFirstPath && !_failedOnce) {
      _failedOnce = true;
      throw StateError('transient proxy error');
    }
    return 'http://127.0.0.1:45123/stream/fake?path=${Uri.encodeQueryComponent(path)}';
  }
}

/// Minimal fake [HttpClient] serving a 1x1 PNG via
/// [debugNetworkImageHttpClientProvider] so [Image.network] resolves cleanly
/// in headless tests without opening real sockets.
class _FakePngHttpClient implements HttpClient {
  _FakePngHttpClient(this.requestedUris);

  final List<Uri> requestedUris;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requestedUris.add(url);
    return _FakePngHttpRequest(url);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePngHttpRequest implements HttpClientRequest {
  _FakePngHttpRequest(this.uri);

  @override
  final Uri uri;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async => _FakePngHttpResponse();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakePngHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _kTransparentPng.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_kTransparentPng).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Markdown parsing & preprocessing', () {
    test('isMarkdownPath matches .md, .markdown, .mkd case-insensitively', () {
      expect(isMarkdownPath('/Notes/README.md'), isTrue);
      expect(isMarkdownPath('/Notes/README.MD'), isTrue);
      expect(isMarkdownPath('/Notes/guide.markdown'), isTrue);
      expect(isMarkdownPath('/Notes/guide.MarkDown'), isTrue);
      expect(isMarkdownPath('/Notes/spec.mkd'), isTrue);
      expect(isMarkdownPath('/Notes/spec.MKD'), isTrue);

      expect(isMarkdownPath('/Notes/readme.txt'), isFalse);
      expect(isMarkdownPath('/Notes/movie.srt'), isFalse);
      expect(isMarkdownPath('/Notes/page.mdx'), isFalse);
      expect(isMarkdownPath('/Notes/readme.md.bak'), isFalse);
      expect(isMarkdownPath('/Notes/markdown'), isFalse);
    });

    test('stripYamlFrontmatter strips valid leading YAML without harming body rules', () {
      const withFrontmatter =
          '---\n'
          'title: Release Notes\n'
          'tags:\n'
          '  - orbis\n'
          '  - markdown\n'
          '---\n'
          '# Real Title\n\n'
          '---\n\n'
          'After divider.';
      expect(
        stripYamlFrontmatter(withFrontmatter),
        '# Real Title\n\n---\n\nAfter divider.',
      );

      const crlfFrontmatter = '---\r\ntitle: CRLF\r\n---\r\n# Body\r\n';
      expect(stripYamlFrontmatter(crlfFrontmatter), '# Body\r\n');

      // Body horizontal rule must not be touched.
      const bodyRule = '# Heading\n\n---\n\nParagraph\n';
      expect(stripYamlFrontmatter(bodyRule), bodyRule);

      // Leading `---` wrapping regular prose/heading must not be mistaken for YAML.
      const leadingRuleProse = '---\n\n# Heading\n\nJust prose.\n\n---\n';
      expect(stripYamlFrontmatter(leadingRuleProse), leadingRuleProse);

      // Exceeding 32 lines is preserved untouched.
      final tooManyLines = StringBuffer('---\n');
      for (var i = 0; i < 34; i++) {
        tooManyLines.writeln('k$i: v$i');
      }
      tooManyLines.writeln('---');
      tooManyLines.writeln('# Body');
      expect(
        stripYamlFrontmatter(tooManyLines.toString()),
        tooManyLines.toString(),
      );

      // Exceeding 4 KiB is preserved untouched.
      final tooLarge = '---\nkey: ${'a' * 4200}\n---\n# Body';
      expect(stripYamlFrontmatter(tooLarge), tooLarge);

      // Unclosed frontmatter is preserved untouched.
      const unclosed = '---\ntitle: Unclosed\n# Body';
      expect(stripYamlFrontmatter(unclosed), unclosed);
    });

    test(
      'healTruncatedCodeFences closes unterminated fences only when truncated',
      () {
        const openBacktick = '# Code\n```dart\nvoid main() {\n';
        expect(
          healTruncatedCodeFences(openBacktick, truncated: false),
          openBacktick,
        );
        expect(
          healTruncatedCodeFences(openBacktick, truncated: true),
          '$openBacktick```\n',
        );

        const openTilde = '~~~~python\nprint("hi")';
        expect(
          healTruncatedCodeFences(openTilde, truncated: true),
          '$openTilde\n~~~~\n',
        );

        const alreadyClosed = '```dart\nfinal x = 1;\n```\n';
        expect(
          healTruncatedCodeFences(alreadyClosed, truncated: true),
          alreadyClosed,
        );

        const quotedFence = '> ```sh\n> echo hi';
        expect(
          healTruncatedCodeFences(quotedFence, truncated: true),
          '$quotedFence\n> ```\n',
        );
      },
    );

    test('parseMarkdownDocument offloads >= 32 KiB documents via Isolate.run', () async {
      final buffer = StringBuffer('# Large Doc\n\n');
      for (var i = 0; i < 650; i++) {
        buffer.writeln(
          'Paragraph $i with **bold**, `code`, and https://example.com/item/$i.',
        );
        buffer.writeln();
      }
      buffer.writeln('![hero](https://example.com/hero.png?raw=1#dark)');
      final source = buffer.toString();
      expect(source.length, greaterThanOrEqualTo(kMarkdownIsolateThreshold));

      final parsed = await parseMarkdownDocument(source, truncated: false);
      expect(parsed.nodes.length, greaterThan(600));
      expect(parsed.remoteRasterImageCount, 1);
    });

    test(
      'remoteRasterImageCount counts only loadable https:// raster images',
      () {
        const sample = '''
![png](https://example.com/photo.png?raw=1#dark)
![jpg](https://example.com/pic.JPEG)
![webp](https://example.com/banner.webp)
![svg](https://example.com/logo.svg)
![badge](https://img.shields.io/badge/build-passing-green)
![plaintext](http://example.com/insecure.png)
![relative](./local.png)
![js](javascript:alert(1))
''';
        final parsed = parseMarkdownDocumentSync(sample, truncated: false);
        expect(parsed.remoteRasterImageCount, 3);
      },
    );

    test('stripHtmlComments removes HTML comments while keeping HTML blocks as inert text', () {
      expect(stripHtmlComments('<!-- hidden -->Hello<!-- again -->'), 'Hello');
      const htmlDoc = '''
<!-- top secret comment -->

<div>Safe plain text</div>
''';
      final parsed = parseMarkdownDocumentSync(htmlDoc, truncated: false);
      final combined = parsed.nodes
          .map((n) => stripHtmlComments(n.textContent).trim())
          .where((s) => s.isNotEmpty)
          .join('\n');
      expect(combined, contains('<div>Safe plain text</div>'));
      expect(combined, isNot(contains('top secret comment')));
    });
  });

  group('Markdown path & security sandbox', () {
    test('Desktop Linux blocks traversal outside ceiling and never falls back to /', () {
      const roots = <LocalRootEntry>[
        LocalRootEntry(name: 'Home', path: '/home/user', kind: 'home'),
        LocalRootEntry(name: '/', path: '/', kind: 'root'),
      ];

      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: '/home/user/docs/a.md',
          localRoots: roots,
          isAndroid: false,
        ),
        '/home/user',
      );

      // Escaping above /home/user -> blocked.
      expect(
        resolveMarkdownTarget(
          rawTarget: '../../../../etc/passwd',
          currentDocPath: '/home/user/docs/a.md',
          serverId: kLocalServerId,
          localRoots: roots,
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );

      // Even re-entering after escaping ceiling -> blocked.
      expect(
        resolveMarkdownTarget(
          rawTarget: '../../../../home/user/docs/pic.png',
          currentDocPath: '/home/user/docs/a.md',
          serverId: kLocalServerId,
          localRoots: roots,
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );

      // Even with no localRoots, fallback is doc parent dir (/home/user/docs).
      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: '/home/user/docs/a.md',
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ),
        '/home/user/docs',
      );
      expect(
        resolveMarkdownTarget(
          rawTarget: '../../../../etc/passwd',
          currentDocPath: '/home/user/docs/a.md',
          serverId: kLocalServerId,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );

      // A file directly at `/a.md` has no safe non-root ceiling -> null / blocked.
      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: '/a.md',
          localRoots: roots,
          isAndroid: false,
        ),
        isNull,
      );
      expect(
        resolveMarkdownTarget(
          rawTarget: './pic.png',
          currentDocPath: '/a.md',
          serverId: kLocalServerId,
          localRoots: roots,
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );

      // Safe sibling inside ceiling is allowed.
      final ok = resolveMarkdownTarget(
        rawTarget: './assets/diagram.png',
        currentDocPath: '/home/user/docs/a.md',
        serverId: kLocalServerId,
        localRoots: roots,
        isAndroid: false,
      );
      expect(ok.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(ok.virtualPath, '/home/user/docs/assets/diagram.png');
      expect(ok.isRasterImage, isTrue);
    });

    test('Windows drive paths block cross-drive, root-relative, drive-prefixed, and raw UNC', () {
      const doc = '/C:/docs/a.md';
      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: doc,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ),
        '/C:',
      );

      for (final malicious in const <String>[
        '../../../../D:/secret.png',
        '../D:/secret.png',
        '/etc/x.png',
        '/__unc__/evil/share/x.png',
        r'C:\x.png',
        r'\\evil\share\x.png',
        '%5c%5cevil%5cshare%5cx.png',
      ]) {
        expect(
          resolveMarkdownTarget(
            rawTarget: malicious,
            currentDocPath: doc,
            serverId: kLocalServerId,
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ).kind,
          MarkdownTargetKind.blocked,
          reason: 'Expected $malicious to be blocked on Windows local storage',
        );
      }

      final ok = resolveMarkdownTarget(
        rawTarget: r'.\img\cover.png',
        currentDocPath: doc,
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(ok.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(ok.virtualPath, '/C:/docs/img/cover.png');
      expect(ok.isRasterImage, isTrue);
    });

    test('Windows UNC pins ceiling to /__unc__/host/share and allows same-share relatives', () {
      const doc = '/__unc__/nas/media/a.md';
      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: doc,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ),
        '/__unc__/nas/media',
      );

      expect(
        resolveMarkdownTarget(
          rawTarget: '../../other/x.png',
          currentDocPath: doc,
          serverId: kLocalServerId,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );
      expect(
        resolveMarkdownTarget(
          rawTarget: '../other/x.png',
          currentDocPath: doc,
          serverId: kLocalServerId,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );

      final ok = resolveMarkdownTarget(
        rawTarget: './cover.jpg',
        currentDocPath: doc,
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(ok.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(ok.virtualPath, '/__unc__/nas/media/cover.jpg');
      expect(ok.isRasterImage, isTrue);

      // Deeper doc within same share can go up 1 level but never past share root.
      final nestedOk = resolveMarkdownTarget(
        rawTarget: '../cover.jpg',
        currentDocPath: '/__unc__/nas/media/sub/a.md',
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(nestedOk.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(nestedOk.virtualPath, '/__unc__/nas/media/cover.jpg');
      expect(
        resolveMarkdownTarget(
          rawTarget: '../../other/x.png',
          currentDocPath: '/__unc__/nas/media/sub/a.md',
          serverId: kLocalServerId,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );
    });

    test('Android volume root blocks volume escape and decodes %20 + strips ?query#fragment', () {
      const doc = '/storage/emulated/0/Notes/a.md';
      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: doc,
          localRoots: const <LocalRootEntry>[],
          isAndroid: true,
        ),
        '/storage/emulated/0',
      );

      expect(
        resolveMarkdownTarget(
          rawTarget: '../../Android/secret.png',
          currentDocPath: doc,
          serverId: kLocalServerId,
          localRoots: const <LocalRootEntry>[],
          isAndroid: true,
        ).kind,
        MarkdownTargetKind.blocked,
      );

      final ok = resolveMarkdownTarget(
        rawTarget: './img/pic%201.png?raw=1#dark',
        currentDocPath: doc,
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: true,
      );
      expect(ok.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(ok.virtualPath, '/storage/emulated/0/Notes/img/pic 1.png');
      expect(ok.isRasterImage, isTrue);
    });

    test('Blocks unsafe URI schemes, NUL bytes, malformed percent, and double-encoding', () {
      for (final target in const <String>[
        'javascript:alert(1)',
        'JAVASCRIPT:void(0)',
        'file:///etc/passwd',
        'data:image/png;base64,iVBORw0KGgo=',
        'smb://nas/share/pic.png',
        '//example.com/protocol-relative.png',
        './pic%00.png',
        './pic\x00.png',
        './pic\n.png',
        '%252e%252e/secret.png',
        '%252fetc%252fpasswd',
        './bad%ZZ.png',
      ]) {
        expect(
          resolveMarkdownTarget(
            rawTarget: target,
            currentDocPath: '/Docs/readme.md',
            serverId: 'srv-openlist',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ).kind,
          MarkdownTargetKind.blocked,
          reason: 'Expected $target to be blocked',
        );
      }

      final https = resolveMarkdownTarget(
        rawTarget: 'https://example.com/photo.png?raw=1#dark',
        currentDocPath: '/Docs/readme.md',
        serverId: 'srv-openlist',
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(https.kind, MarkdownTargetKind.externalUrl);
      expect(https.isRasterImage, isTrue);

      final mailto = resolveMarkdownTarget(
        rawTarget: 'mailto:hello@example.com',
        currentDocPath: '/Docs/readme.md',
        serverId: 'srv-openlist',
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(mailto.kind, MarkdownTargetKind.externalUrl);
      expect(mailto.isRasterImage, isFalse);
    });
  });

  group('TextPreviewPage Markdown widget integration & accessibility', () {
    testWidgets(
      '.md opens rendered by default, toggles cleanly to source, while .txt/.srt stay plain',
      (tester) async {
        const mdSample = '''---
title: Frontmatter Hidden
---
# Welcome Orbis

A **bold** paragraph with `inline_code`.
''';
        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(_StringFakeHttpClient.utf8(mdSample));
        addTearDown(() => HttpClientFactory.override(previousClient));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Notes/guide.md',
                displayName: 'guide.md',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Rendered mode is active by default; frontmatter is hidden.
        expect(
          find.byKey(const ValueKey<String>('markdown-rendered-list')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('markdown-mode-toggle')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Welcome Orbis', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.textContaining('Frontmatter Hidden', findRichText: true),
          findsNothing,
        );

        // Toggle to source view: raw frontmatter & `# ` syntax appear.
        await tester.tap(
          find.byKey(const ValueKey<String>('markdown-mode-toggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('text-source-list')),
          findsOneWidget,
        );
        expect(find.text('# Welcome Orbis'), findsOneWidget);
        expect(find.text('title: Frontmatter Hidden'), findsOneWidget);

        // Toggle back to rendered view.
        await tester.tap(
          find.byKey(const ValueKey<String>('markdown-mode-toggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('markdown-rendered-list')),
          findsOneWidget,
        );

        // Non-Markdown `.srt` keeps plain monospace view with no toggle button.
        HttpClientFactory.override(
          _StringFakeHttpClient.utf8(
            '1\n00:00:01,000 --> 00:00:03,000\n# Not a heading\n',
          ),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Subs/movie.srt',
                displayName: 'movie.srt',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('markdown-mode-toggle')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('text-source-list')),
          findsOneWidget,
        );
        expect(find.text('# Not a heading'), findsOneWidget);
      },
    );

    testWidgets(
      '360px narrow screen + Light/Dark theme + 1.5x text scale renders wide table & long code with zero overflow',
      (tester) async {
        final denseMarkdown =
            '''
# Compact Screen Stress Test

![Hero](https://example.com/hero.png)
![Badge](https://img.shields.io/badge/status-ok-blue)

- [x] Completed task with a fairly long description that must wrap cleanly
- [ ] Pending task with [nested **`code_link`**](https://example.com/docs)

> Deeply styled quote block with **bold** and *italic* text.

| Column Alpha | Column Beta | Column Gamma | Column Delta | Column Epsilon |
| :--- | :---: | ---: | :--- | :--- |
| Long cell content here | 42 | 99.9% | `inline_snippet()` | Extra wide trailing column value |

```dart
final superLongLine = "${'x' * 160}";
```
''';

        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(_StringFakeHttpClient.utf8(denseMarkdown));
        addTearDown(() => HttpClientFactory.override(previousClient));

        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        for (final theme in <ThemeData>[AppTheme.light(), AppTheme.dark()]) {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                key: ValueKey<Brightness>(theme.brightness),
                theme: theme,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(1.5)),
                  child: child!,
                ),
                home: const TextPreviewPage(
                  remotePath: '/Docs/stress.markdown',
                  displayName: 'stress.markdown',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byIcon(Icons.check_box_rounded), findsOneWidget);
          expect(
            find.byIcon(Icons.check_box_outline_blank_rounded),
            findsOneWidget,
          );

          // Scroll through the virtualized ListView so Table and long code
          // block are both built and laid out at 360px + 1.5x text scale.
          final verticalScrollable = find.descendant(
            of: find.byKey(const ValueKey<String>('markdown-rendered-list')),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          );
          await tester.scrollUntilVisible(
            find.byType(Table),
            160,
            scrollable: verticalScrollable,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(Table), findsOneWidget);

          await tester.scrollUntilVisible(
            find.byKey(const ValueKey<String>('markdown-copy-code')),
            160,
            scrollable: verticalScrollable,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey<String>('markdown-copy-code')),
            findsOneWidget,
          );
        }
      },
    );

    testWidgets(
      'Relative images use resolvePassthroughUrl capped at 48, and remote https images load only after banner tap',
      (tester) async {
        final requestedUris = <Uri>[];
        debugNetworkImageHttpClientProvider = () =>
            _FakePngHttpClient(requestedUris);
        addTearDown(() => debugNetworkImageHttpClientProvider = null);

        // 1. Remote images gated by banner + relative image auto-loaded.
        const sample = '''
# Gallery

![Local Cover](./cover.png)

![Remote One](https://example.com/one.png)

![Svg Ignored](https://example.com/logo.svg)

![Http Ignored](http://example.com/plain.png)
''';
        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(_StringFakeHttpClient.utf8(sample));
        addTearDown(() => HttpClientFactory.override(previousClient));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Docs/gallery.md',
                displayName: 'gallery.md',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Banner reports exactly 1 loadable remote image (svg & http ignored).
        expect(
          find.byKey(const ValueKey<String>('markdown-remote-image-banner')),
          findsOneWidget,
        );
        expect(find.text('Contains 1 remote image'), findsOneWidget);

        // Relative image resolved through FakeCoreRepository; remote image NOT requested yet.
        expect(
          repo.passthroughCalls.any((c) => c.path == '/Docs/cover.png'),
          isTrue,
        );
        expect(requestedUris.any((u) => u.host == 'example.com'), isFalse);

        // Tap "Load images" -> banner disappears, remote https image loads.
        await tester.tap(
          find.byKey(const ValueKey<String>('markdown-load-remote-images')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('markdown-remote-image-banner')),
          findsNothing,
        );
        expect(
          requestedUris.any(
            (u) => u.toString() == 'https://example.com/one.png',
          ),
          isTrue,
        );
        expect(
          requestedUris.any(
            (u) => u.scheme == 'http' && u.host == 'example.com',
          ),
          isFalse,
        );

        // 2. Cap test: 55 distinct relative images -> at most 48 passthrough calls.
        final manyImages = StringBuffer();
        for (var i = 0; i < 55; i++) {
          manyImages.writeln('![img$i](./img_$i.png)');
          manyImages.writeln();
        }
        final capRepo = _TrackingImageRepository();
        final capContainer = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(capRepo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(capContainer.dispose);
        capContainer
            .read(activeServerIdProvider.notifier)
            .select('srv-openlist');
        HttpClientFactory.override(
          _StringFakeHttpClient.utf8(manyImages.toString()),
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: capContainer,
            child: MaterialApp(
              key: const ValueKey<String>('cap-test-app'),
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Docs/many.md',
                displayName: 'many.md',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Scroll steadily to the bottom so ListView.builder visits all 55 images.
        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('markdown-rendered-list')),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          ),
        );
        var offset = 0.0;
        while (offset < scrollable.position.maxScrollExtent) {
          offset = (offset + 300).clamp(
            0.0,
            scrollable.position.maxScrollExtent,
          );
          scrollable.position.jumpTo(offset);
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 200));

        final imageCalls = capRepo.passthroughCalls
            .where((c) => c.path != '/Docs/many.md')
            .map((c) => c.path)
            .toSet();
        expect(imageCalls.length, kMaxMarkdownLocalImagesPerDoc);
      },
    );

    testWidgets(
      'Failed local image resolution is evicted from cache and retries cleanly',
      (tester) async {
        final requestedUris = <Uri>[];
        debugNetworkImageHttpClientProvider = () =>
            _FakePngHttpClient(requestedUris);
        addTearDown(() => debugNetworkImageHttpClientProvider = null);

        final repo = _TrackingImageRepository(failFirstPath: '/Docs/flaky.png');
        final parsed = parseMarkdownDocumentSync(
          '![Flaky](./flaky.png)',
          truncated: false,
        );
        final controller = ScrollController();
        addTearDown(controller.dispose);

        Widget buildHost(bool isTv) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: OrbisMarkdownView(
              document: parsed,
              scrollController: controller,
              docPath: '/Docs/doc.md',
              serverId: 'srv-openlist',
              localRoots: const <LocalRootEntry>[],
              isAndroid: false,
              isTv: isTv,
              strings: const AppStrings(AppLanguage.en),
              resolvePassthroughUrl: (p) =>
                  repo.resolvePassthroughUrl(serverId: 'srv-openlist', path: p),
              onLinkTap: (_) async {},
            ),
          ),
        );

        await tester.pumpWidget(buildHost(false));
        await tester.pumpAndSettle();
        expect(
          repo.passthroughCalls
              .where((c) => c.path == '/Docs/flaky.png')
              .length,
          1,
        );
        // First call failed -> fallback icon shown & failed Future evicted.
        expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);

        // Rebuild triggers retry because failed Future was removed from cache.
        await tester.pumpWidget(buildHost(true));
        await tester.pumpAndSettle();
        expect(
          repo.passthroughCalls
              .where((c) => c.path == '/Docs/flaky.png')
              .length,
          2,
        );
        expect(find.byType(Image), findsOneWidget);
      },
    );

    testWidgets(
      'Android TV mode excludes interactive controls from focus and preserves D-pad scrolling',
      (tester) async {
        final longMd = StringBuffer('# TV Scroll Test\n\n');
        longMd.writeln('![Remote](https://example.com/banner.png)\n');
        longMd.writeln('```dart\nfinal tv = true;\n```\n');
        for (var i = 0; i < 40; i++) {
          longMd.writeln('Line item $i with enough text to fill the viewport.');
          longMd.writeln();
        }

        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            nativeAndroidTvProvider.overrideWithValue(true),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(
          _StringFakeHttpClient.utf8(longMd.toString()),
        );
        addTearDown(() => HttpClientFactory.override(previousClient));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: const TextPreviewPage(
                remotePath: '/TV/readme.md',
                displayName: 'readme.md',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        bool hasActiveExcludeFocusAncestor(Finder target) {
          final ancestors = find.ancestor(
            of: target,
            matching: find.byType(ExcludeFocus),
          );
          for (final element in ancestors.evaluate()) {
            final widget = element.widget as ExcludeFocus;
            if (widget.excluding) return true;
          }
          return false;
        }

        expect(
          hasActiveExcludeFocusAncestor(
            find.byKey(const ValueKey<String>('markdown-mode-toggle')),
          ),
          isTrue,
        );
        expect(
          hasActiveExcludeFocusAncestor(
            find.byKey(const ValueKey<String>('markdown-load-remote-images')),
          ),
          isTrue,
        );
        expect(
          hasActiveExcludeFocusAncestor(
            find.byKey(const ValueKey<String>('markdown-copy-code')),
          ),
          isTrue,
        );

        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('markdown-rendered-list')),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          ),
        );
        expect(scrollable.position.pixels, 0.0);

        // D-pad ArrowDown / ArrowUp must scroll cleanly without focus hijacking.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(scrollable.position.pixels, greaterThan(0.0));

        final afterDown = scrollable.position.pixels;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(scrollable.position.pixels, lessThan(afterDown));
      },
    );

    testWidgets(
      'Deeply nested Markdown (> 8 levels) and link-heavy scroll recycling dispose cleanly',
      (tester) async {
        final buf = StringBuffer();
        // 25 levels of nested blockquotes (exceeds kMaxMarkdownNestingDepth = 8).
        buf.writeln('${'> ' * 25}Deeply nested leaf text');
        buf.writeln();
        // 50 link-bearing paragraphs to force ListView.builder recycling.
        for (var i = 0; i < 50; i++) {
          buf.writeln(
            'Item $i: [**`link_$i`**](https://example.com/$i) and [second](mailto:ops@example.com).',
          );
          buf.writeln();
        }

        final parsed = parseMarkdownDocumentSync(
          buf.toString(),
          truncated: false,
        );
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final tappedLinks = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: OrbisMarkdownView(
                document: parsed,
                scrollController: controller,
                docPath: '/Docs/deep.md',
                serverId: 'srv-openlist',
                localRoots: const <LocalRootEntry>[],
                isAndroid: false,
                isTv: false,
                strings: const AppStrings(AppLanguage.en),
                resolvePassthroughUrl: (p) async => 'http://127.0.0.1/$p',
                onLinkTap: (href) async => tappedLinks.add(href),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Deeply nested leaf text'), findsOneWidget);

        // Scroll through the whole document and back to exercise widget/recognizer disposal.
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pump();
        controller.jumpTo(0);
        await tester.pump();

        // Replace tree to force full disposal of remaining _MarkdownRichText widgets.
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Link tap blocks unsafe schemes, copies external URL on launchUrl failure, and handles nested inline links',
      (tester) async {
        String? clipboardText;
        final launchedUrls = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardText =
                  (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
            }
            return null;
          },
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            if (call.method == 'launch') {
              final args = call.arguments as Map<dynamic, dynamic>;
              launchedUrls.add(args['url'] as String);
            }
            // Simulate platform without browser (e.g. Android TV).
            return false;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/url_launcher'),
            null,
          );
        });

        const sample = '''
[![SafeLink](https://example.com/badge.svg)](https://example.com/release)

[![EvilLink](https://example.com/bad.svg)](javascript:alert(1))

[![RelLink](https://example.com/doc.svg)](./sibling.md)
''';
        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(_StringFakeHttpClient.utf8(sample));
        addTearDown(() => HttpClientFactory.override(previousClient));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Docs/links.md',
                displayName: 'links.md',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap unsafe javascript: link -> blocked notice shown, never reaches url_launcher.
        await tester.tap(find.text('EvilLink'));
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
        expect(find.text('Blocked unsafe link'), findsOneWidget);
        expect(launchedUrls, isEmpty);
        expect(clipboardText, isNull);

        // Tap external link -> attempts launchUrl, falls back to copying URL when false.
        await tester.tap(find.text('SafeLink'));
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
        expect(launchedUrls, const <String>['https://example.com/release']);
        expect(find.text('Link copied to clipboard'), findsOneWidget);
        expect(clipboardText, 'https://example.com/release');

        // Tap relative Markdown link -> copies resolved virtual path (v1 policy).
        await tester.tap(find.text('RelLink'));
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
        expect(clipboardText, '/Docs/sibling.md');
        expect(launchedUrls, const <String>['https://example.com/release']);
      },
    );

    testWidgets(
      'Inline nested link [**`code`**](url) invokes TapGestureRecognizer cleanly',
      (tester) async {
        final tapped = <String>[];
        final parsed = parseMarkdownDocumentSync(
          '[**`nested_code`**](https://example.com/nested)',
          truncated: false,
        );
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: OrbisMarkdownView(
                document: parsed,
                scrollController: controller,
                docPath: '/Docs/inline.md',
                serverId: 'srv-openlist',
                localRoots: const <LocalRootEntry>[],
                isAndroid: false,
                isTv: false,
                strings: const AppStrings(AppLanguage.en),
                resolvePassthroughUrl: (p) async => 'http://127.0.0.1/$p',
                onLinkTap: (href) async => tapped.add(href),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final textFinder = find.textContaining(
          'nested_code',
          findRichText: true,
        );
        expect(textFinder, findsOneWidget);
        // Tap near the start of the rendered text where the inline span sits.
        final topLeft = tester.getTopLeft(textFinder);
        await tester.tapAt(topLeft + const Offset(20, 10));
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();

        expect(tapped, const <String>['https://example.com/nested']);
      },
    );

    testWidgets(
      'Copy-code button copies exact code block text and shows confirmation',
      (tester) async {
        String? clipboardText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardText =
                  (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          );
        });

        const sample = '```dart\nfinal answer = 42;\n```\n';
        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(_StringFakeHttpClient.utf8(sample));
        addTearDown(() => HttpClientFactory.override(previousClient));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.dark(),
              home: const TextPreviewPage(
                remotePath: '/Docs/snippet.mkd',
                displayName: 'snippet.mkd',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('DART'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('markdown-copy-code')),
        );
        await tester.pumpAndSettle();
        expect(clipboardText, 'final answer = 42;');
        expect(find.text('Code copied'), findsOneWidget);
      },
    );

    testWidgets(
      'Binary .md file falls back to binary banner and hides Markdown toggle',
      (tester) async {
        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(
          _StringFakeHttpClient(<int>[0x89, 0x50, 0x00, 0x4E, 0x47, 0x00]),
        );
        addTearDown(() => HttpClientFactory.override(previousClient));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Docs/corrupt.md',
                displayName: 'corrupt.md',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Binary content detected'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('markdown-mode-toggle')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Explicit serverId override resolves relative Markdown images on that server',
      (tester) async {
        final requestedUris = <Uri>[];
        debugNetworkImageHttpClientProvider = () =>
            _FakePngHttpClient(requestedUris);
        addTearDown(() => debugNetworkImageHttpClientProvider = null);

        const sample = '# Split Pane\n\n![Local](./thumb.png)\n';
        final repo = _TrackingImageRepository(
          roots: const <LocalRootEntry>[
            LocalRootEntry(name: 'Home', path: '/home/user', kind: 'home'),
          ],
        );
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.zh),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        HttpClientFactory.override(_StringFakeHttpClient.utf8(sample));
        addTearDown(() => HttpClientFactory.override(previousClient));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/home/user/docs/readme.md',
                displayName: 'readme.md',
                serverId: kLocalServerId,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          repo.passthroughCalls.any(
            (c) =>
                c.serverId == kLocalServerId &&
                c.path == '/home/user/docs/thumb.png',
          ),
          isTrue,
        );
        expect(container.read(activeServerIdProvider), 'srv-openlist');
        expect(find.byTooltip('源码视图'), findsOneWidget);
      },
    );
  });

  group('Markdown adversarial hardening & edge-case regressions', () {
    test('healTruncatedCodeFences never lets > ``` inside a fence prematurely close it', () {
      const unclosedWithQuoteFence = '```markdown\n> ```\nstill inside fence';
      expect(
        healTruncatedCodeFences(unclosedWithQuoteFence, truncated: true),
        '$unclosedWithQuoteFence\n```\n',
      );

      const closedWithQuoteFence =
          '```markdown\n> ```\n```\nNormal paragraph after.\n';
      expect(
        healTruncatedCodeFences(closedWithQuoteFence, truncated: true),
        closedWithQuoteFence,
      );

      const quotedWithDeeperQuoteFence =
          '> ```markdown\n> > ```\n> still inside quoted fence';
      expect(
        healTruncatedCodeFences(quotedWithDeeperQuoteFence, truncated: true),
        '$quotedWithDeeperQuoteFence\n> ```\n',
      );

      const quoteExitOpensNewFence =
          '> ```sh\n> echo hi\n```dart\nvoid main() {';
      expect(
        healTruncatedCodeFences(quoteExitOpensNewFence, truncated: true),
        '$quoteExitOpensNewFence\n```\n',
      );
    });

    test('resolveMarkdownTarget blocks percent-encoded schemes, null serverId, and Android system parents while preserving %23 filenames & raw UNC doc paths', () {
      for (final smuggled in const <String>[
        'javascript%3aalert(1)',
        'file%3a%2f%2f%2fetc%2fpasswd',
        'data%3atext/html,hi',
        'smb%3a%2f%2fnas%2fshare%2fx.png',
      ]) {
        expect(
          resolveMarkdownTarget(
            rawTarget: smuggled,
            currentDocPath: '/Docs/readme.md',
            serverId: 'srv-openlist',
            localRoots: const <LocalRootEntry>[],
            isAndroid: false,
          ).kind,
          MarkdownTargetKind.blocked,
          reason: 'Expected percent-encoded scheme $smuggled to be blocked',
        );
      }

      // Null serverId must reject relative/root-relative paths while still allowing external URLs.
      expect(
        resolveMarkdownTarget(
          rawTarget: '/etc/passwd',
          currentDocPath: '/Docs/readme.md',
          serverId: null,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );
      expect(
        resolveMarkdownTarget(
          rawTarget: 'https://example.com/docs',
          currentDocPath: '/Docs/readme.md',
          serverId: null,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.externalUrl,
      );

      // Filename containing literal `#` percent-encoded as `%23` stays a raster image.
      final encodedHash = resolveMarkdownTarget(
        rawTarget: './C%23_guide.png?raw=1#dark',
        currentDocPath: '/Docs/readme.md',
        serverId: 'srv-openlist',
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(encodedHash.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(encodedHash.virtualPath, '/Docs/C#_guide.png');
      expect(encodedHash.isRasterImage, isTrue);

      // Raw Windows UNC, extended `\\?\UNC\`, `\\?\C:\`, and uppercase `/__UNC__/`.
      final rawUnc = resolveMarkdownTarget(
        rawTarget: './cover.jpg',
        currentDocPath: r'\\nas\media\sub\a.md',
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(rawUnc.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(rawUnc.virtualPath, '/__unc__/nas/media/sub/cover.jpg');
      expect(
        resolveMarkdownTarget(
          rawTarget: '../../other/x.jpg',
          currentDocPath: r'\\nas\media\sub\a.md',
          serverId: kLocalServerId,
          localRoots: const <LocalRootEntry>[],
          isAndroid: false,
        ).kind,
        MarkdownTargetKind.blocked,
      );

      final extUnc = resolveMarkdownTarget(
        rawTarget: './cover.png',
        currentDocPath: r'\\?\UNC\nas\media\a.md',
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(extUnc.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(extUnc.virtualPath, '/__unc__/nas/media/cover.png');

      final extDrive = resolveMarkdownTarget(
        rawTarget: './cover.png',
        currentDocPath: r'\\?\C:\docs\a.md',
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(extDrive.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(extDrive.virtualPath, '/C:/docs/cover.png');

      final upperUnc = resolveMarkdownTarget(
        rawTarget: './cover.jpg',
        currentDocPath: '/__UNC__/nas/media/a.md',
        serverId: kLocalServerId,
        localRoots: const <LocalRootEntry>[],
        isAndroid: false,
      );
      expect(upperUnc.kind, MarkdownTargetKind.localOrRemoteRelative);
      expect(upperUnc.virtualPath, '/__unc__/nas/media/cover.jpg');

      // Unreadable Android parent dirs never become local ceilings.
      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: '/storage/emulated/a.md',
          localRoots: const <LocalRootEntry>[],
          isAndroid: true,
        ),
        isNull,
      );
      expect(
        resolveLocalMarkdownCeiling(
          currentDocPath: '/storage/a.md',
          localRoots: const <LocalRootEntry>[],
          isAndroid: true,
        ),
        isNull,
      );
    });

    test('remoteRasterImageCount matches actual renderable nesting limits', () {
      // Depth 7 (8th nesting level) still renders -> counted.
      final renderable = '${'> ' * 7}![Ok](https://example.com/ok.png)\n';
      expect(
        parseMarkdownDocumentSync(
          renderable,
          truncated: false,
        ).remoteRasterImageCount,
        1,
      );

      // Depth 8+ falls back to plain text -> NOT counted (prevents empty banner).
      final tooDeep = '${'> ' * 10}![Deep](https://example.com/deep.png)\n';
      expect(
        parseMarkdownDocumentSync(
          tooDeep,
          truncated: false,
        ).remoteRasterImageCount,
        0,
      );

      // Tight list item with linked remote raster image -> counted.
      const tightListLinked =
          '- [![Pic](https://example.com/badge.png)](https://example.com)\n';
      expect(
        parseMarkdownDocumentSync(
          tightListLinked,
          truncated: false,
        ).remoteRasterImageCount,
        1,
      );
    });

    testWidgets(
      'Alt unescaping, unterminated HTML comments, compact block pills, inline code fidelity, and localRoots updates all behave cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const sample = '''
# Visible Heading

Run `cargo test`.

![Don't "panic" <v2>](https://example.com/missing.svg)

Before ![Icon](../shared/icon.png) after.

<!--
Unterminated comment cut off at preview limit
''';
        final parsed = parseMarkdownDocumentSync(sample, truncated: true);
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final resolvedPaths = <String>[];

        Widget buildView(List<LocalRootEntry> roots) => MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: OrbisMarkdownView(
              document: parsed,
              scrollController: controller,
              docPath: '/home/user/docs/a.md',
              serverId: kLocalServerId,
              localRoots: roots,
              isAndroid: false,
              isTv: false,
              strings: const AppStrings(AppLanguage.en),
              resolvePassthroughUrl: (p) async {
                resolvedPaths.add(p);
                return 'http://127.0.0.1:45123$p';
              },
              onLinkTap: (_) async {},
            ),
          ),
        );

        await tester.pumpWidget(buildView(const <LocalRootEntry>[]));
        await tester.pumpAndSettle();

        // Unterminated HTML comment is stripped cleanly.
        expect(
          find.textContaining('Unterminated comment', findRichText: true),
          findsNothing,
        );

        // Escaped alt attribute entities are restored cleanly.
        final altFinder = find.text('Don\'t "panic" <v2>');
        expect(altFinder, findsOneWidget);

        // Block alt pill stays compact (not stretched to 860px measure).
        final pillBox = find
            .ancestor(of: altFinder, matching: find.byType(Container))
            .first;
        expect(tester.getSize(pillBox).width, lessThan(450));

        // Inline code preserves exact text without injected padding spaces.
        final codePara = tester.widget<RichText>(
          find.textContaining('cargo test', findRichText: true),
        );
        expect(codePara.text.toPlainText(), 'Run cargo test.');

        // With empty localRoots, ../shared/icon.png is blocked.
        expect(resolvedPaths, isEmpty);

        // Once localRoots provides /home/user, _MarkdownRichText updates inline images.
        await tester.pumpWidget(
          buildView(const <LocalRootEntry>[
            LocalRootEntry(name: 'Home', path: '/home/user', kind: 'home'),
          ]),
        );
        await tester.pumpAndSettle();
        expect(resolvedPaths, contains('/home/user/shared/icon.png'));
      },
    );

    testWidgets(
      'SelectionArea drag-selection, real loopback HTTP round-trip, tight-list block images, 404 image fallback, and scroll reset on mode toggle',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final server = await tester.runAsync(
          () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        );
        expect(server, isNotNull);
        addTearDown(() async {
          await tester.runAsync(() => server!.close(force: true));
        });

        final longBody = StringBuffer('''
# Live Loopback Markdown

Paragraph with **bold**, *italic*, ~~strike~~, `inline()`, ![badge](https://img.shields.io/badge/a-b-green), and [![linked](https://img.shields.io/badge/c-d-blue)](https://example.com)[^1].

- ![TightShot](./shot.png)
- ![Broken](./missing_404.png)
- [x] Done task
- [ ] Pending task

> - > - > - > - > - > - > - > - > - Alternating deep nesting

| Col A | Col B | Col C |
| :--- | :---: | ---: |
| Escaped \\| pipe | ![CellBadge](https://img.shields.io/badge/ok-1-green) | 100% |
| Short row |

```dart
final ok = true;
```

[^1]: Footnote body text.
''');
        for (var i = 0; i < 40; i++) {
          longBody.writeln('\nFiller paragraph $i for scroll-reset check.');
        }
        final mdBytes = utf8.encode(longBody.toString());

        final receivedUris = <Uri>[];
        server!.listen((req) async {
          receivedUris.add(req.uri);
          req.response.persistentConnection = false;
          if (req.uri.path == '/stream/doc') {
            req.response.statusCode = HttpStatus.ok;
            req.response.add(mdBytes);
          } else if (req.uri.path == '/stream/shot') {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType('image', 'png');
            req.response.add(_kTransparentPng);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
        });

        final repo = _LoopbackServerRepository(server.port);
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final realOverrides = _RealHttpOverrides();
        final createdImageClients = <HttpClient>[];
        debugNetworkImageHttpClientProvider = () {
          final c = realOverrides.createHttpClient(null);
          createdImageClients.add(c);
          return c;
        };
        addTearDown(() {
          debugNetworkImageHttpClientProvider = null;
          for (final c in createdImageClients) {
            c.close(force: true);
          }
        });

        await HttpOverrides.runWithHttpOverrides(() async {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                theme: AppTheme.dark(),
                home: const TextPreviewPage(
                  remotePath: '/Docs/live.md',
                  displayName: 'live.md',
                ),
              ),
            ),
          );
          // Let real loopback HTTP requests for both the Markdown document and
          // relative images (200 PNG + 404 fallback) complete outside FakeAsync.
          for (var attempt = 0; attempt < 40; attempt++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump();
            if (find.byType(RawImage).evaluate().isNotEmpty &&
                find
                    .byIcon(Icons.broken_image_outlined)
                    .evaluate()
                    .isNotEmpty) {
              break;
            }
          }
          await tester.pumpAndSettle();

          // Tight-list standalone image decoded & rendered as a block image (not squashed to maxHeight: 36).
          expect(
            receivedUris.any(
              (u) =>
                  u.path == '/stream/doc' &&
                  u.queryParameters['decode_text'] == '1',
            ),
            isTrue,
          );
          expect(receivedUris.any((u) => u.path == '/stream/shot'), isTrue);
          expect(receivedUris.any((u) => u.path == '/stream/missing'), isTrue);
          expect(find.byType(RawImage), findsOneWidget);
          final squashedInline = find.ancestor(
            of: find.byType(RawImage),
            matching: find.byWidgetPredicate(
              (w) => w is ConstrainedBox && w.constraints.maxHeight == 36,
            ),
          );
          expect(squashedInline, findsNothing);

          // 404 relative image degrades cleanly to broken-image pill with zero exceptions.
          expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Drag-select across headings, badges, lists, tables, and code card.
          final gesture = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await gesture.addPointer(location: const Offset(120, 120));
          await tester.pump();
          await gesture.down(const Offset(120, 120));
          await tester.pump();
          for (var y = 180.0; y <= 820.0; y += 80.0) {
            await gesture.moveTo(Offset(520, y));
            await tester.pump();
          }
          await gesture.up();
          await tester.pumpAndSettle();
          await gesture.removePointer();
          expect(tester.takeException(), isNull);

          // Scroll down, toggle to source, then toggle back -> scroll resets cleanly to 0.
          ScrollableState verticalScrollable(String listKey) =>
              tester.state<ScrollableState>(
                find.descendant(
                  of: find.byKey(ValueKey<String>(listKey)),
                  matching: find.byWidgetPredicate(
                    (w) =>
                        w is Scrollable &&
                        w.axisDirection == AxisDirection.down,
                  ),
                ),
              );

          verticalScrollable('markdown-rendered-list').position.jumpTo(400);
          await tester.pump();
          expect(
            verticalScrollable('markdown-rendered-list').position.pixels,
            greaterThan(0),
          );

          await tester.tap(
            find.byKey(const ValueKey<String>('markdown-mode-toggle')),
          );
          await tester.pumpAndSettle();
          expect(verticalScrollable('text-source-list').position.pixels, 0.0);

          await tester.tap(
            find.byKey(const ValueKey<String>('markdown-mode-toggle')),
          );
          await tester.pumpAndSettle();
          expect(
            verticalScrollable('markdown-rendered-list').position.pixels,
            0.0,
          );
        }, _RealHttpOverrides());
      },
    );

    testWidgets(
      'Empty, whitespace-only, and truncated multi-byte UTF-8 .md files render cleanly',
      (tester) async {
        final repo = _TrackingImageRepository();
        final container = ProviderContainer(
          overrides: [
            coreRepositoryProvider.overrideWithValue(repo),
            settingsStorageProvider.overrideWithValue(MemorySettingsStorage()),
            appStringsProvider.overrideWithValue(
              const AppStrings(AppLanguage.en),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(activeServerIdProvider.notifier).select('srv-openlist');

        final previousClient = HttpClientFactory.instance();
        addTearDown(() => HttpClientFactory.override(previousClient));

        // 1. Empty file.
        HttpClientFactory.override(_StringFakeHttpClient(const <int>[]));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Docs/empty.md',
                displayName: 'empty.md',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('markdown-rendered-list')),
          findsOneWidget,
        );

        // 2. Truncated mid-UTF-8 3-byte Chinese character inside unclosed fence.
        final prefix = utf8.encode('# UTF-8 Slice\n\n```txt\n你好');
        final truncatedBytes = <int>[
          ...prefix,
          ...List<int>.filled(maxTextPreviewBytes - prefix.length - 1, 0x61),
          0xE4, // Leading byte of a 3-byte UTF-8 sequence split at 256 KiB.
          0xBD,
          0xA0,
        ];
        HttpClientFactory.override(_StringFakeHttpClient(truncatedBytes));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              key: const ValueKey<String>('utf8-trunc'),
              theme: AppTheme.light(),
              home: const TextPreviewPage(
                remotePath: '/Docs/truncated.md',
                displayName: 'truncated.md',
              ),
            ),
          ),
        );
        // 256 KiB Markdown offloads to Isolate.run; let real isolate finish.
        for (var attempt = 0; attempt < 40; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey<String>('markdown-rendered-list'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('UTF-8 Slice', findRichText: true),
          findsOneWidget,
        );
      },
    );
  });
}

class _RealHttpOverrides extends HttpOverrides {}

class _LoopbackServerRepository extends FakeCoreRepository {
  _LoopbackServerRepository(this.port);

  final int port;

  @override
  Future<String> resolvePassthroughUrl({
    required String serverId,
    required String path,
    String? password,
  }) async {
    if (path == '/Docs/live.md') {
      return 'http://127.0.0.1:$port/stream/doc';
    }
    if (path == '/Docs/shot.png') {
      return 'http://127.0.0.1:$port/stream/shot';
    }
    return 'http://127.0.0.1:$port/stream/missing';
  }
}
