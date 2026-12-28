import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/theme/orbis_palettes.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/features/preview/markdown_preview_view.dart';
import 'package:orbis/features/preview/syntax_highlighter.dart';
import 'package:orbis/features/preview/text_preview_page.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

class _MemoryPreviewHttpClient implements TextPreviewHttpClient {
  _MemoryPreviewHttpClient(String text) : _bytes = utf8.encode(text);

  final List<int> _bytes;

  @override
  Future<List<int>> getBytes(Uri uri, {required int maxBytes}) async {
    return _bytes.length > maxBytes ? _bytes.sublist(0, maxBytes) : _bytes;
  }
}

List<Color?> _spanColors(TextSpan span) {
  final out = <Color?>[];
  void walk(InlineSpan node) {
    if (node is TextSpan) {
      if (node.text != null && node.text!.isNotEmpty) {
        out.add(node.style?.color);
      }
      final children = node.children;
      if (children != null) {
        for (final child in children) {
          walk(child);
        }
      }
    }
  }

  walk(span);
  return out;
}

void main() {
  const baseStyle = TextStyle(fontFamily: 'monospace', fontSize: 13);

  group('resolveSyntaxLanguageForPath & ForFence', () {
    test(
      'excludes .ts file paths (MPEG-TS) while allowing ```ts Markdown fences',
      () {
        expect(resolveSyntaxLanguageForPath('/videos/movie.ts'), isNull);
        expect(resolveSyntaxLanguageForPath('/notes/readme.txt'), isNull);
        expect(resolveSyntaxLanguageForPath('/logs/app.log'), isNull);
        expect(resolveSyntaxLanguageForPath('/data/items.csv'), isNull);
        expect(resolveSyntaxLanguageForPath('/docs/guide.md'), isNull);

        expect(resolveSyntaxLanguageForPath('/src/main.dart'), isNotNull);
        expect(resolveSyntaxLanguageForPath('/src/lib.rs'), isNotNull);
        expect(resolveSyntaxLanguageForPath('/src/App.tsx'), isNotNull);
        expect(resolveSyntaxLanguageForPath('/Dockerfile'), isNotNull);
        expect(resolveSyntaxLanguageForPath('/Makefile'), isNotNull);
        expect(resolveSyntaxLanguageForPath('/Cargo.toml'), isNotNull);

        expect(resolveSyntaxLanguageForFence('ts'), isNotNull);
        expect(resolveSyntaxLanguageForFence('typescript'), isNotNull);
        expect(resolveSyntaxLanguageForFence('txt'), isNull);
        expect(resolveSyntaxLanguageForFence('text'), isNull);
        expect(resolveSyntaxLanguageForFence(''), isNull);
        expect(resolveSyntaxLanguageForFence(null), isNull);
      },
    );
  });

  group('exact plain-text fidelity & multi-line scanner invariants', () {
    test('toPlainText() == input across languages, Unicode/emoji & adversarial edges', () {
      const samples = <(String, String)>[
        (
          'main.dart',
          "@override\nFuture<void> main() async {\n  // 中文注释 🚀\n  final msg = 'it\\'s \\\\ ok';\n  /* multi\n     line */ return;\n}",
        ),
        (
          'lib.rs',
          "pub fn borrow<'a>(s: &'a str, ch: char) -> &'static str {\n  let c = '\\n'; // emoji 🎉\n  \"unterminated",
        ),
        (
          'script.py',
          '"""doc\nstring"""\ndef run(x=42):\n    # comment\n    return \'hello\' + "世界"',
        ),
        (
          'config.json',
          '{\n  "host": "example.com",\n  "port": 443,\n  "tls": true,\n  "extra": null\n}',
        ),
        (
          'index.html',
          '<!-- multi\nline -->\n<div class="hero" data-id=\'1\'>Hello 世界</div>',
        ),
        (
          'query.sql',
          '-- fetch rows\nSELECT id, name FROM files WHERE size > 100; /* ok */',
        ),
        ('change.diff', '@@ -1,2 +1,2 @@\n-old line\n+new line\n context'),
        (
          'Cargo.toml',
          '[package]\nname = "orbis"\nversion = "3.2.0" # semver\r\n',
        ),
      ];

      for (final (fileName, source) in samples) {
        final lang = resolveSyntaxLanguageForPath(fileName)!;
        final blockSpan = highlightSyntaxBlock(
          source,
          language: lang,
          baseStyle: baseStyle,
          brightness: Brightness.dark,
        );
        expect(blockSpan.toPlainText(), source, reason: 'block: $fileName');

        final lines = const LineSplitter().convert(source);
        final states = computeSyntaxLineStates(lines, lang);
        for (var i = 0; i < lines.length; i++) {
          final lineSpan = highlightSyntaxLine(
            lines[i],
            language: lang,
            baseStyle: baseStyle,
            brightness: Brightness.light,
            startState: states[i],
          );
          final expected = lines[i].isEmpty ? ' ' : lines[i];
          expect(lineSpan.toPlainText(), expected, reason: '$fileName:$i');
        }
      }
    });

    test('multi-line block comments and Python triple quotes carry state across lines', () {
      final dartLang = resolveSyntaxLanguageForPath('a.dart')!;
      final dartLines = <String>[
        '/* start',
        'middle keyword return 42',
        'end */ final x = 1;',
      ];
      final dartStates = computeSyntaxLineStates(dartLines, dartLang);
      expect(dartStates, <int>[
        kSyntaxStateNormal,
        kSyntaxStateBlockComment,
        kSyntaxStateBlockComment,
      ]);
      final midSpan = highlightSyntaxLine(
        dartLines[1],
        language: dartLang,
        baseStyle: baseStyle,
        brightness: Brightness.dark,
        startState: dartStates[1],
      );
      expect(_spanColors(midSpan), <Color?>[SyntaxPalette.commentDark]);

      final pyLang = resolveSyntaxLanguageForPath('a.py')!;
      final pyLines = <String>[
        's = """hello',
        'def not_a_keyword',
        'world""" + 1',
      ];
      final pyStates = computeSyntaxLineStates(pyLines, pyLang);
      expect(pyStates, <int>[
        kSyntaxStateNormal,
        kSyntaxStateTripleDouble,
        kSyntaxStateTripleDouble,
      ]);
      final pyMidSpan = highlightSyntaxLine(
        pyLines[1],
        language: pyLang,
        baseStyle: baseStyle,
        brightness: Brightness.light,
        startState: pyStates[1],
      );
      expect(_spanColors(pyMidSpan), <Color?>[SyntaxPalette.stringLight]);
    });

    test(
      'JSON distinguishes keys from string values and Rust preserves lifetimes',
      () {
        final jsonLang = resolveSyntaxLanguageForPath('a.json')!;
        final jsonSpan = highlightSyntaxLine(
          '  "name": "orbis",',
          language: jsonLang,
          baseStyle: baseStyle,
          brightness: Brightness.dark,
        );
        final colors = _spanColors(jsonSpan);
        expect(colors, contains(SyntaxPalette.typeOrKeyDark));
        expect(colors, contains(SyntaxPalette.stringDark));

        final rustLang = resolveSyntaxLanguageForPath('lib.rs')!;
        final rustSpan = highlightSyntaxLine(
          "fn get<'a>(v: &'static str) -> usize { 42 }",
          language: rustLang,
          baseStyle: baseStyle,
          brightness: Brightness.dark,
        );
        final rustColors = _spanColors(rustSpan);
        expect(rustColors, contains(SyntaxPalette.metaTagDark));
        expect(rustColors, contains(SyntaxPalette.numberDark));
        expect(rustColors, isNot(contains(SyntaxPalette.stringDark)));

        final dockerLang = resolveSyntaxLanguageForPath('Dockerfile')!;
        final dockerSpan = highlightSyntaxBlock(
          'FROM ubuntu:24.04 AS builder\nWORKDIR /app\nRUN echo "ok"\nCOPY . .\nCMD ["./orbis"]',
          language: dockerLang,
          baseStyle: baseStyle,
          brightness: Brightness.dark,
        );
        expect(
          dockerSpan.toPlainText(),
          'FROM ubuntu:24.04 AS builder\nWORKDIR /app\nRUN echo "ok"\nCOPY . .\nCMD ["./orbis"]',
        );
        final dockerColors = _spanColors(dockerSpan);
        expect(dockerColors, contains(SyntaxPalette.keywordDark));
        expect(dockerColors, contains(SyntaxPalette.stringDark));
      },
    );

    test('oversized single lines & oversized Markdown blocks bypass highlighting cleanly', () {
      final lang = resolveSyntaxLanguageForPath('minified.js')!;
      final longLine = 'const a = 1; ' * 200; // > 2048 chars
      expect(longLine.length, greaterThan(kMaxHighlightLineLength));
      final lineSpan = highlightSyntaxLine(
        longLine,
        language: lang,
        baseStyle: baseStyle,
        brightness: Brightness.dark,
      );
      expect(lineSpan.children, isNull);
      expect(lineSpan.text, longLine);

      final longBlock = 'const x = 42;\n' * 2600; // > 32 KiB
      expect(longBlock.length, greaterThan(kMaxHighlightBlockLength));
      final blockSpan = highlightSyntaxBlock(
        longBlock,
        language: lang,
        baseStyle: baseStyle,
        brightness: Brightness.dark,
      );
      expect(blockSpan.children, isNull);
      expect(blockSpan.text, longBlock);
    });
  });

  group('TextPreviewPage & OrbisMarkdownView highlighting integration', () {
    testWidgets('TextPreviewPage highlights .dart files and keeps .txt plain', (
      tester,
    ) async {
      final prevClient = HttpClientFactory.instance();
      addTearDown(() => HttpClientFactory.override(prevClient));
      HttpClientFactory.override(
        _MemoryPreviewHttpClient('final count = 42;\n// hello'),
      );

      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [coreRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(repo.dispose);
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: TextPreviewPage(
              serverId: kLocalServerId,
              remotePath: '/src/main.dart',
              displayName: 'main.dart',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dartTextWidget = tester.widget<Text>(
        find.text('final count = 42;'),
      );
      expect(dartTextWidget.textSpan, isNotNull);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: TextPreviewPage(
              serverId: kLocalServerId,
              remotePath: '/notes/plain.txt',
              displayName: 'plain.txt',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final plainTextWidget = tester.widget<Text>(
        find.text('final count = 42;'),
      );
      expect(plainTextWidget.textSpan, isNull);
      expect(plainTextWidget.data, 'final count = 42;');
    });

    testWidgets(
      'OrbisMarkdownView highlights ```ts fences and keeps ```txt plain',
      (tester) async {
        final doc = await parseMarkdownDocument(
          '```ts\nconst ok = true;\n```\n\n```txt\nconst plain = true;\n```',
          truncated: false,
        );
        final scroll = ScrollController();
        addTearDown(scroll.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: OrbisMarkdownView(
                document: doc,
                scrollController: scroll,
                docPath: '/README.md',
                serverId: kLocalServerId,
                localRoots: const <LocalRootEntry>[],
                isAndroid: false,
                isTv: false,
                strings: l10nForLocale(const Locale('en')),
                resolvePassthroughUrl: (_) async => '',
                onLinkTap: (_) async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final tsWidget = tester.widget<Text>(
          find.textContaining('const ok = true;'),
        );
        expect(tsWidget.textSpan, isNotNull);

        final txtWidget = tester.widget<Text>(
          find.textContaining('const plain = true;'),
        );
        expect(txtWidget.textSpan, isNull);
      },
    );
  });
}
