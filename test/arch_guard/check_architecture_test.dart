import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/arch_guard/check_architecture.dart';

bool _hasRule(List<GuardViolation> violations, String ruleId) =>
    violations.any((v) => v.ruleId == ruleId);

void main() {
  group('OG-01..OG-17 Dart lib AST guardrails (synthetic fail + clean pass)', () {
    // OG-01: File / part cluster / build() / method LOC ceilings
    test('OG-01 FAIL: oversized file, part cluster, build(), and method', () {
      final oversizedFile = List<String>.filled(
        1205,
        'const int a = 1;',
      ).join('\n');
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/x/big.dart',
            content: oversizedFile,
          ),
          'OG-01',
        ),
        isTrue,
      );

      final partA =
          "part 'b.dart';\n${List<String>.filled(650, '// line').join('\n')}";
      final partB =
          "part of 'a.dart';\n${List<String>.filled(600, '// line').join('\n')}";
      expect(
        _hasRule(
          checkPartClusterForTesting(<String, String>{
            'lib/features/x/a.dart': partA,
            'lib/features/x/b.dart': partB,
          }),
          'OG-01',
        ),
        isTrue,
      );

      final bigBuild =
          'class W {\n  Widget build(BuildContext context) {\n'
          '${List<String>.filled(205, '    final x = 1;').join('\n')}\n'
          '    return const SizedBox();\n  }\n}\n';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/x/w.dart',
            content: bigBuild,
          ),
          'OG-01',
        ),
        isTrue,
      );

      final bigMethod =
          'class S {\n  void work() {\n'
          '${List<String>.filled(145, '    var x = 1;').join('\n')}\n  }\n}\n';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/x/s.dart',
            content: bigMethod,
          ),
          'OG-01',
        ),
        isTrue,
      );
    });

    test('OG-01 PASS: compact file and pure switch carve-out', () {
      final pureSwitch =
          'String mapCode(int n) {\n  return switch (n) {\n'
          '${List<String>.generate(155, (i) => "    $i => 'v$i',").join('\n')}\n'
          "    _ => 'other',\n  };\n}\n";
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/x/clean.dart',
            content: pureSwitch,
          ),
          'OG-01',
        ),
        isFalse,
      );
    });

    // OG-02: _FooBase dummy shells & archaeology comments
    test('OG-02 FAIL: _FooBase class and archaeology comments', () {
      const bad = '''
// Phase 2 workaround for Root Cause #7
abstract class _ShellBase {}
''';
      final violations = checkLibSourceForTesting(
        path: 'lib/features/x/shell.dart',
        content: bad,
      );
      expect(
        violations.where((v) => v.ruleId == 'OG-02').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-02 PASS: pure export barrel and technical version comments', () {
      const good = '''
// OpenList v3 uses enc:v2: over HTTP/1.1 with TLS 1.3.
export 'sub/part_one.dart';
export 'sub/part_two.dart';
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/x/barrel.dart',
            content: good,
          ),
          'OG-02',
        ),
        isFalse,
      );
    });

    // OG-03: Layering boundaries
    test(
      'OG-03 FAIL: core importing features and feature importing rust/api',
      () {
        const coreToFeat = "import 'package:orbis/features/browser/a.dart';\n";
        const featToRust =
            "import 'package:orbis/src/rust/api/core_api.dart';\n";
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/core/util.dart',
              content: coreToFeat,
            ),
            'OG-03',
          ),
          isTrue,
        );
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/features/browser/page.dart',
              content: featToRust,
            ),
            'OG-03',
          ),
          isTrue,
        );
      },
    );

    test('OG-03 PASS: app_router importing features and feature importing CoreRepository', () {
      const routerToFeat =
          "import 'package:orbis/features/browser/page.dart';\n";
      const featToRepo =
          "import 'package:orbis/core/bridge/core_repository.dart';\n";
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/router/app_router.dart',
            content: routerToFeat,
          ),
          'OG-03',
        ),
        isFalse,
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/page.dart',
            content: featToRepo,
          ),
          'OG-03',
        ),
        isFalse,
      );
    });

    // OG-04: Zero test runtime sniffing in lib/
    test('OG-04 FAIL: FLUTTER_TEST sniffing and flutter_test import', () {
      const bad = '''
import 'package:flutter_test/flutter_test.dart';
bool isTest(Map<String, String> env) => env.containsKey('FLUTTER_TEST');
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/core/platform/x.dart',
          content: bad,
        ).where((v) => v.ruleId == 'OG-04').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-04 PASS: clean provider injection without test sniffing', () {
      const good = '''
bool isEnabled(bool overrideFlag) => overrideFlag;
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/platform/x.dart',
            content: good,
          ),
          'OG-04',
        ),
        isFalse,
      );
    });

    // OG-05: Credential isolation in app_settings_*.dart
    test('OG-05 FAIL: secret field in app_settings_state.dart', () {
      const bad = '''
class AppSettingsState {
  const AppSettingsState({this.adminPassword = '', this.apiToken = ''});
  final String adminPassword;
  final String apiToken;
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/providers/app_settings_state.dart',
            content: bad,
          ),
          'OG-05',
        ),
        isTrue,
      );
    });

    test('OG-05 PASS: non-secret settings in app_settings_state.dart', () {
      const good = '''
class AppSettingsState {
  const AppSettingsState({this.uiFontScale = 1.0, this.externalPlayerPath = ''});
  final double uiFontScale;
  final String externalPlayerPath;
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/providers/app_settings_state.dart',
            content: good,
          ),
          'OG-05',
        ),
        isFalse,
      );
    });

    // OG-06: Ban Process.runSync & *Sync() FS IO in lib/
    test('OG-06 FAIL: Process.runSync and readAsStringSync in lib/', () {
      const bad = '''
void bad(File f) {
  Process.runSync('ls', <String>[]);
  f.readAsStringSync();
}
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/core/platform/io.dart',
          content: bad,
        ).where((v) => v.ruleId == 'OG-06').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-06 PASS: async Process.run and readAsString', () {
      const good = '''
Future<String> ok(File f) async {
  await Process.run('ls', <String>[]);
  return f.readAsString();
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/platform/io.dart',
            content: good,
          ),
          'OG-06',
        ),
        isFalse,
      );
    });

    // OG-07: Ban empty catch in core/controllers & raw error.toString() in UI
    test(
      'OG-07 FAIL: empty catch in core and raw error.toString() in SnackBar',
      () {
        const badCore = '''
void f() {
  try {
    doWork();
  } catch (_) {}
}
''';
        const badUi = '''
Widget snack(Object error) => SnackBar(content: Text(error.toString()));
''';
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/core/cache/c.dart',
              content: badCore,
            ),
            'OG-07',
          ),
          isTrue,
        );
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/features/browser/a.dart',
              content: badUi,
            ),
            'OG-07',
          ),
          isTrue,
        );
      },
    );

    test('OG-07 PASS: logged catch and formatCoreError in SnackBar', () {
      const goodCore = '''
void f() {
  try {
    doWork();
  } catch (error) {
    debugPrint('failed: \$error');
  }
}
''';
      const goodUi = '''
Widget snack(Object error, AppLocalizations l10n) =>
    SnackBar(content: Text(formatCoreError(error, l10n)));
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/cache/c.dart',
            content: goodCore,
          ),
          'OG-07',
        ),
        isFalse,
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/a.dart',
            content: goodUi,
          ),
          'OG-07',
        ),
        isFalse,
      );
    });

    // OG-08: Ban IPv6 .split(':').first & dynamic outside codec boundaries
    test('OG-08 FAIL: IPv6 host split and explicit dynamic', () {
      const bad = '''
String badHost(String host, dynamic extra) {
  return host.split(':').first;
}
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/features/servers/s.dart',
          content: bad,
        ).where((v) => v.ruleId == 'OG-08').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-08 PASS: Uri.parse host extraction and Object? typing', () {
      const good = '''
String goodHost(String url, Object? extra) => Uri.parse(url).host;
Map<String, dynamic> toJson() => <String, dynamic>{};
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/servers/s.dart',
            content: good,
          ),
          'OG-08',
        ),
        isFalse,
      );
    });

    // OG-09: Dialog local controller create+dispose UAF
    test('OG-09 FAIL: local TextEditingController created and disposed around showDialog', () {
      const bad = '''
Future<void> prompt(BuildContext context) async {
  final ctrl = TextEditingController();
  await showDialog<void>(context: context, builder: (ctx) => TextField(controller: ctrl));
  ctrl.dispose();
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/settings/d.dart',
            content: bad,
          ),
          'OG-09',
        ),
        isTrue,
      );
    });

    test('OG-09 PASS: StatefulWidget dialog owns controller lifecycle', () {
      const good = '''
Future<void> prompt(BuildContext context) async {
  await showDialog<void>(context: context, builder: (ctx) => const MyStatefulDialog());
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/settings/d.dart',
            content: good,
          ),
          'OG-09',
        ),
        isFalse,
      );
    });

    // OG-10: Dialog/sheet builder outer context capture
    test('OG-10 FAIL: dialog builder uses outer context for Navigator.of', () {
      const bad = '''
Future<void> prompt(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => TextButton(
      onPressed: () => Navigator.of(context).pop(),
      child: const Text('OK'),
    ),
  );
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/settings/d.dart',
            content: bad,
          ),
          'OG-10',
        ),
        isTrue,
      );
    });

    test('OG-10 PASS: dialog builder uses inner ctx', () {
      const good = '''
Future<void> prompt(BuildContext context) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => TextButton(
      onPressed: () => Navigator.of(ctx).pop(),
      child: const Text('OK'),
    ),
  );
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/settings/d.dart',
            content: good,
          ),
          'OG-10',
        ),
        isFalse,
      );
    });

    // OG-11: Lifecycle safety (sync setState in didUpdateWidget, post-await mounted, ref.onDispose)
    test('OG-11 FAIL: sync setState in didUpdateWidget, unguarded post-await, undisposed GoRouter', () {
      const badState = '''
class _S extends State<MyWidget> {
  @override
  void didUpdateWidget(covariant MyWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    setState(() {});
  }
  Future<void> load() async {
    await fetch();
    setState(() {});
  }
}
''';
      const badNotifier = '''
class N extends Notifier<int> {
  Future<void> inc() async {
    final v = await fetch();
    state = v;
  }
}
''';
      const badRouter = '''
final r = Provider<GoRouter>((ref) {
  return GoRouter(routes: const []);
});
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/features/x/s.dart',
          content: badState,
        ).where((v) => v.ruleId == 'OG-11').length,
        greaterThanOrEqualTo(2),
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/providers/n.dart',
            content: badNotifier,
          ),
          'OG-11',
        ),
        isTrue,
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/router/r.dart',
            content: badRouter,
          ),
          'OG-11',
        ),
        isTrue,
      );
    });

    test(
      'OG-11 PASS: guarded post-await, clean didUpdateWidget, ref.onDispose',
      () {
        const good = '''
class _S extends State<MyWidget> {
  int _v = 0;
  @override
  void didUpdateWidget(covariant MyWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    _v = 1;
  }
  Future<void> load() async {
    await fetch();
    if (!mounted) return;
    setState(() => _v = 2);
  }
}
class N extends Notifier<int> {
  Future<void> inc() async {
    final v = await fetch();
    if (!ref.mounted) return;
    state = v;
  }
}
final r = Provider<GoRouter>((ref) {
  final router = GoRouter(routes: const []);
  ref.onDispose(router.dispose);
  return router;
});
''';
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/core/router/r.dart',
              content: good,
            ),
            'OG-11',
          ),
          isFalse,
        );
      },
    );

    // OG-12: Ban broad MediaQuery.of outside lib/app.dart
    test('OG-12 FAIL: MediaQuery.of(context) in feature widget', () {
      const bad = '''
Widget build(BuildContext context) {
  final w = MediaQuery.of(context).size.width;
  return SizedBox(width: w);
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/b.dart',
            content: bad,
          ),
          'OG-12',
        ),
        isTrue,
      );
    });

    test(
      'OG-12 PASS: MediaQuery.sizeOf(context) and lib/app.dart exemption',
      () {
        const goodFeature = '''
Widget build(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  return SizedBox(width: w);
}
''';
        const goodApp = '''
Widget build(BuildContext context) {
  final mq = MediaQuery.of(context);
  return MediaQuery(data: mq, child: const SizedBox());
}
''';
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/features/browser/b.dart',
              content: goodFeature,
            ),
            'OG-12',
          ),
          isFalse,
        );
        expect(
          _hasRule(
            checkLibSourceForTesting(path: 'lib/app.dart', content: goodApp),
            'OG-12',
          ),
          isFalse,
        );
      },
    );

    // OG-13: fontSize < 11 and Transform.scale(Switch)
    test('OG-13 FAIL: tiny fontSize and Transform.scale wrapping Switch', () {
      const bad = '''
Widget build(BuildContext context) => Column(children: [
  const Text('tiny', style: TextStyle(fontSize: 9.5)),
  Transform.scale(scale: 0.8, child: Switch(value: true, onChanged: (_) {})),
]);
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/features/settings/s.dart',
          content: bad,
        ).where((v) => v.ruleId == 'OG-13').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-13 PASS: readable fontSize >= 11 and unscaled Switch', () {
      const good = '''
Widget build(BuildContext context) => Column(children: [
  const Text('ok', style: TextStyle(fontSize: 12.0)),
  Switch(value: true, onChanged: (_) {}),
]);
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/settings/s.dart',
            content: good,
          ),
          'OG-13',
        ),
        isFalse,
      );
    });

    // OG-14: Raw Color(0x...) & Colors.<hue> outside lib/core/theme/**
    test('OG-14 FAIL: raw Color hex and Colors.green outside theme/', () {
      const bad = '''
Widget build(BuildContext context) => Container(
  color: const Color(0xFF070C16),
  child: const Icon(Icons.check, color: Colors.green),
);
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/features/browser/b.dart',
          content: bad,
        ).where((v) => v.ruleId == 'OG-14').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-14 PASS: tokens inside lib/core/theme/ and semantic scheme outside', () {
      const themeFile = 'const Color tvBg = Color(0xFF070C16);\n';
      const featureFile =
          'Widget build(BuildContext context) => Container(color: OrbisPalettes.tv.background);\n';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/theme/orbis_palettes.dart',
            content: themeFile,
          ),
          'OG-14',
        ),
        isFalse,
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/b.dart',
            content: featureFile,
          ),
          'OG-14',
        ),
        isFalse,
      );
    });

    // OG-15: IconButton tooltip & mobile < 48dp touch targets
    test('OG-15 FAIL: IconButton missing tooltip and 40x40 mobile target', () {
      const bad = '''
Widget build(BuildContext context) => SizedBox(
  width: 40,
  height: 40,
  child: IconButton(icon: const Icon(Icons.close), onPressed: () {}),
);
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/features/browser/shells/mobile/mobile_sheets.dart',
          content: bad,
        ).where((v) => v.ruleId == 'OG-15').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-15 PASS: tooltipped IconButton with 48dp mobile target', () {
      const good = '''
Widget build(BuildContext context) => SizedBox(
  width: 48,
  height: 48,
  child: IconButton(tooltip: l10n.close, icon: const Icon(Icons.close), onPressed: () {}),
);
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/shells/mobile/mobile_sheets.dart',
            content: good,
          ),
          'OG-15',
        ),
        isFalse,
      );
    });

    // OG-16: Disabled-state contrast floor (alpha >= 0.38)
    test('OG-16 FAIL: disabled-state foreground alpha below 0.38', () {
      const bad = '''
Color fg(bool enabled, ColorScheme scheme) =>
    enabled ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.25);
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/widgets/m.dart',
            content: bad,
          ),
          'OG-16',
        ),
        isTrue,
      );
    });

    test('OG-16 PASS: disabled-state foreground alpha >= 0.38', () {
      const good = '''
Color fg(bool enabled, ColorScheme scheme) =>
    enabled ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.45);
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/widgets/m.dart',
            content: good,
          ),
          'OG-16',
        ),
        isFalse,
      );
    });

    // OG-17: Ban AppStrings / l10nFor / isZh / bare CJK outside exempted files
    test('OG-17 FAIL: AppStrings, isZh parameter, and bare CJK literal', () {
      const bad = '''
import 'package:orbis/core/l10n/app_strings.dart';
String label({required bool isZh}) => isZh ? '确定' : 'OK';
''';
      expect(
        checkLibSourceForTesting(
          path: 'lib/features/browser/dialog.dart',
          content: bad,
        ).where((v) => v.ruleId == 'OG-17').length,
        greaterThanOrEqualTo(3),
      );
    });

    test('OG-17 PASS: AppLocalizations in features and CJK in locale_autonyms.dart', () {
      const goodFeature = 'String label(AppLocalizations l10n) => l10n.ok;\n';
      const goodAutonym = "const String zhAutonym = '简体中文';\n";
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/dialog.dart',
            content: goodFeature,
          ),
          'OG-17',
        ),
        isFalse,
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/core/l10n/locale_autonyms.dart',
            content: goodAutonym,
          ),
          'OG-17',
        ),
        isFalse,
      );
    });
  });

  group('OG-18 ARB integrity (synthetic fail + clean pass)', () {
    test(
      'OG-18 FAIL: dead key, duplicate copy, {p0}, (s), missing @placeholders',
      () {
        final en = jsonEncode(<String, Object?>{
          '@@locale': 'en',
          'ok': 'OK',
          'ok2': 'OK',
          'unusedKey': 'Unused',
          'badPlural': 'Moved {p0} item(s)',
        });
        final zh = jsonEncode(<String, Object?>{
          '@@locale': 'zh',
          'ok': '确定',
          'ok2': '确定',
          'unusedKey': '未用',
          'badPlural': '已移动 {p0} 项',
        });
        final violations = checkArbPairForTesting(
          enJson: en,
          zhJson: zh,
          referencedIdentifiers: const <String>{'ok', 'ok2', 'badPlural'},
        );
        expect(
          violations.where((v) => v.ruleId == 'OG-18').length,
          greaterThanOrEqualTo(5),
        );
      },
    );

    test(
      'OG-18 PASS: clean EN/ZH pair with ICU plural and typed @placeholders',
      () {
        final en = jsonEncode(<String, Object?>{
          '@@locale': 'en',
          'ok': 'OK',
          'copiedItems': '{count, plural, =1{Copied 1 item to {target}} other{Copied {count} items to {target}}}',
          '@copiedItems': <String, Object?>{
            'placeholders': <String, Object?>{
              'count': <String, Object?>{'type': 'int'},
              'target': <String, Object?>{'type': 'String'},
            },
          },
        });
        final zh = jsonEncode(<String, Object?>{
          '@@locale': 'zh',
          'ok': '确定',
          'copiedItems': '已复制 {count} 项到 {target}',
        });
        expect(
          checkArbPairForTesting(
            enJson: en,
            zhJson: zh,
            referencedIdentifiers: const <String>{'ok', 'copiedItems'},
          ),
          isEmpty,
        );
      },
    );
  });

  group(
    'OG-T1..OG-T2 Test & mutation meta-honesty (synthetic fail + clean pass)',
    () {
      test('OG-T1 FAIL: evaluate().isNotEmpty, 0-assertion test, env skip, raw lib grep, eager MediaKit', () {
        const badTest = '''
void main() {
  testWidgets('hollow', (tester) async {
    if (Platform.environment['SKIP'] != null) return;
    if (find.text('x').evaluate().isNotEmpty) {
      await tester.tap(find.text('x'));
    }
  });
  test('grep', () {
    final s = File('lib/main.dart').readAsStringSync();
    expect(s, isNotEmpty);
  });
}
''';
        final testViolations = checkTestSourceForTesting(
          path: 'test/sample_test.dart',
          content: badTest,
        );
        expect(
          testViolations.where((v) => v.ruleId == 'OG-T1').length,
          greaterThanOrEqualTo(4),
        );

        const badMain = '''
void main() {
  MediaKit.ensureInitialized();
  runApp(const OrbisApp());
}
''';
        expect(
          _hasRule(
            checkLibSourceForTesting(path: 'lib/main.dart', content: badMain),
            'OG-T1',
          ),
          isTrue,
        );
      });

      test('OG-T1 PASS: unconditional assertions, contract static checks, lazy main.dart', () {
        const goodTest = '''
void main() {
  testWidgets('strict', (tester) async {
    expect(find.text('x'), findsOneWidget);
  });
}
''';
        expect(
          checkTestSourceForTesting(
            path: 'test/sample_test.dart',
            content: goodTest,
          ),
          isEmpty,
        );
        const goodMain = '''
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OrbisApp());
}
''';
        expect(
          _hasRule(
            checkLibSourceForTesting(path: 'lib/main.dart', content: goodMain),
            'OG-T1',
          ),
          isFalse,
        );
      });

      test('OG-T2 FAIL: missing runner or weakened compile-fail guard', () {
        expect(
          _hasRule(
            checkMutationRunnersForTesting(
              dartRunnerContent: null,
              rustRunnerContent: null,
            ),
            'OG-T2',
          ),
          isTrue,
        );
        expect(
          _hasRule(
            checkMutationRunnersForTesting(
              dartRunnerContent: 'void main() {}',
              rustRunnerContent: 'def main(): pass',
            ),
            'OG-T2',
          ),
          isTrue,
        );
      });

      test('OG-T2 PASS: both runners preserve preflight, baseline, and FATAL compile guard', () {
        const dartRunner = '''
// unique preflight: allMatches != 1
// BASELINE PASS gate
// Compilation failed -> FATAL
''';
        const rustRunner = '''
# unique preflight: .count( != 1
# BASELINE PASS gate
# could not compile / error[E -> FATAL; kill requires test result: FAILED
''';
        expect(
          checkMutationRunnersForTesting(
            dartRunnerContent: dartRunner,
            rustRunnerContent: rustRunner,
          ),
          isEmpty,
        );
      });
    },
  );

  group('OG-K1..OG-K6 Android Kotlin guardrails (synthetic fail + clean pass)', () {
    test('OG-K1 FAIL: file > 900 LOC and function > 120 LOC', () {
      final bigFile = List<String>.filled(905, 'val x = 1').join('\n');
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/Big.kt',
            content: bigFile,
          ),
          'OG-K1',
        ),
        isTrue,
      );
      final bigFn =
          'fun huge() {\n${List<String>.filled(125, '  val a = 1').join('\n')}\n}\n';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/Fn.kt',
            content: bigFn,
          ),
          'OG-K1',
        ),
        isTrue,
      );
    });

    test('OG-K1 PASS: compact Kotlin file and function', () {
      const good = 'class Small {\n  fun ok(): Int = 1\n}\n';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/Small.kt',
            content: good,
          ),
          'OG-K1',
        ),
        isFalse,
      );
    });

    test('OG-K2 FAIL: catch (_: Throwable) and empty catch', () {
      const bad = '''
fun f() {
  try { work() } catch (_: Throwable) { }
}
''';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/A.kt',
            content: bad,
          ),
          'OG-K2',
        ),
        isTrue,
      );
    });

    test('OG-K2 PASS: typed catch with logging', () {
      const good = '''
fun f() {
  try { work() } catch (e: IOException) { Log.w("Orbis", e.message ?: "io") }
}
''';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/A.kt',
            content: good,
          ),
          'OG-K2',
        ),
        isFalse,
      );
    });

    test(
      'OG-K3 FAIL: bare .lowercase() / .uppercase() without Locale.ROOT',
      () {
        const bad = 'fun ext(s: String) = s.lowercase()\n';
        expect(
          _hasRule(
            checkKotlinSourceForTesting(
              path: 'android/app/src/main/kotlin/A.kt',
              content: bad,
            ),
            'OG-K3',
          ),
          isTrue,
        );
      },
    );

    test('OG-K3 PASS: explicit Locale.ROOT', () {
      const good = 'fun ext(s: String) = s.lowercase(Locale.ROOT)\n';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/A.kt',
            content: good,
          ),
          'OG-K3',
        ),
        isFalse,
      );
    });

    test('OG-K4 FAIL: @Suppress("UNCHECKED_CAST")', () {
      const bad =
          '@Suppress("UNCHECKED_CAST")\nfun cast(x: Any) = x as Map<String, Any>\n';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/A.kt',
            content: bad,
          ),
          'OG-K4',
        ),
        isTrue,
      );
    });

    test(
      'OG-K4 PASS: safe map validation without unchecked cast suppression',
      () {
        const good = 'fun cast(x: Any?): Map<*, *>? = x as? Map<*, *>\n';
        expect(
          _hasRule(
            checkKotlinSourceForTesting(
              path: 'android/app/src/main/kotlin/A.kt',
              content: good,
            ),
            'OG-K4',
          ),
          isFalse,
        );
      },
    );

    test('OG-K5 FAIL: hardcoded semver fallback string', () {
      const bad = 'val ua = "Orbis/\${version ?: "3.0.4"}"\n';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/A.kt',
            content: bad,
          ),
          'OG-K5',
        ),
        isTrue,
      );
    });

    test('OG-K5 PASS: BuildConfig.VERSION_NAME', () {
      const good = 'val ua = "Orbis/\${BuildConfig.VERSION_NAME}"\n';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/A.kt',
            content: good,
          ),
          'OG-K5',
        ),
        isFalse,
      );
    });

    test('OG-K6 FAIL: isZh branching and bare CJK UI strings', () {
      const bad = '''
val isZh = Locale.getDefault().language == "zh"
val label = if (isZh) "正在传输" else "Transferring"
''';
      expect(
        checkKotlinSourceForTesting(
          path: 'android/app/src/main/kotlin/T.kt',
          content: bad,
        ).where((v) => v.ruleId == 'OG-K6').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('OG-K6 PASS: neutral locale-independent fallback', () {
      const good = 'val fallback = "\$activeCount · \$progress%"\n';
      expect(
        _hasRule(
          checkKotlinSourceForTesting(
            path: 'android/app/src/main/kotlin/T.kt',
            content: good,
          ),
          'OG-K6',
        ),
        isFalse,
      );
    });
  });

  group('OG-19: Cross-pane provider & unified menu dispatcher invariants', () {
    test(
      'OG-19 FAIL: pane-agnostic transfer helper hardcodes browserProvider',
      () {
        const bad = '''
void run(dynamic ref) {
  final n = ref.read(browserProvider.notifier);
}
''';
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/features/browser/controllers/browser_transfer_actions.dart',
              content: bad,
            ),
            'OG-19',
          ),
          isTrue,
        );
      },
    );

    test(
      'OG-19 PASS: pane-agnostic helper reads directoryPaneProvider(paneId)',
      () {
        const good = '''
void run(Object ref, Object paneId) {
  final _ = directoryPaneProvider(paneId);
}
''';
        expect(
          _hasRule(
            checkLibSourceForTesting(
              path: 'lib/features/browser/controllers/browser_transfer_actions.dart',
              content: good,
            ),
            'OG-19',
          ),
          isFalse,
        );
      },
    );

    test('OG-19 FAIL: direct or prefixed showDesktopEntryContextMenu outside dispatcher & browser_download_helper hardcode', () {
      const badDirect = '''
Future<void> openMenu() async {
  await showDesktopEntryContextMenu();
}
''';
      const badPrefixed = '''
Future<void> openMenu() async {
  await menus.showDesktopBlankContextMenu();
}
''';
      const badDownloadHelper = '''
String path(Object ref) => browserProvider.toString();
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/shells/desktop_shell.dart',
            content: badDirect,
          ),
          'OG-19',
        ),
        isTrue,
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/shells/desktop_shell.dart',
            content: badPrefixed,
          ),
          'OG-19',
        ),
        isTrue,
      );
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path:
                'lib/features/browser/controllers/browser_download_helper.dart',
            content: badDownloadHelper,
          ),
          'OG-19',
        ),
        isTrue,
      );
    });

    test('OG-19 PASS: showDesktopEntryContextMenu allowed inside unified dispatcher', () {
      const good = '''
Future<void> openMenu() async {
  await showDesktopEntryContextMenu();
}
''';
      expect(
        _hasRule(
          checkLibSourceForTesting(
            path: 'lib/features/browser/shells/desktop/desktop_pane_menu_dispatcher.dart',
            content: good,
          ),
          'OG-19',
        ),
        isFalse,
      );
    });
  });
}
