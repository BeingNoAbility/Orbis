import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbis/core/platform/path_normalizer.dart';

void main() {
  final raw = File('test/fixtures/canonical_path_vectors.json')
      .readAsStringSync();
  final data = jsonDecode(raw) as Map<String, Object?>;
  final virtualPaths = (data['virtual_paths']! as List<Object?>)
      .cast<Map<String, Object?>>();
  final localPaths = (data['local_paths']! as List<Object?>)
      .cast<Map<String, Object?>>();
  final entryNames = (data['entry_names']! as List<Object?>)
      .cast<Map<String, Object?>>();

  test('shared cross-language fixture contains all 73 canonical vectors', () {
    expect(virtualPaths.length + localPaths.length + entryNames.length, 73);
  });

  group('Layer 1: normalizeVirtualPath (D-PATH-01)', () {
    for (final vector in virtualPaths) {
      final name = vector['name']! as String;
      final input = vector['input']! as String;
      final expectErr = vector['expect_err']! as bool;
      final expected = vector['expected'] as String?;
      test(name, () {
        if (expectErr) {
          expect(() => normalizeVirtualPath(input), throwsArgumentError);
        } else {
          expect(normalizeVirtualPath(input), expected);
        }
      });
    }

    test('collapses parent traversal segments and clamps at virtual root', () {
      expect(normalizeVirtualPath('/a/b/../c'), '/a/c');
      expect(normalizeVirtualPath('/a/b/../../..'), '/');
      expect(normalizeVirtualPath(r'\a\.\b\..\c'), '/a/c');
      expect(() => normalizeVirtualPath('/bad\x00path'), throwsArgumentError);
    });
  });

  group('Layer 2: normalizeLocalVirtualPath (D-PATH-02, D-PATH-03)', () {
    for (final vector in localPaths) {
      final name = vector['name']! as String;
      final input = vector['input']! as String;
      final platform = vector['platform']! as String;
      final expectErr = vector['expect_err']! as bool;
      final expected = vector['expected'] as String?;
      final isAndroid = platform == 'android';
      test(name, () {
        if (expectErr) {
          expect(
            () => normalizeLocalVirtualPath(input, isAndroid: isAndroid),
            throwsArgumentError,
          );
        } else {
          expect(
            normalizeLocalVirtualPath(input, isAndroid: isAndroid),
            expected,
          );
        }
      });
    }

    test(
      'preserves Windows UNC share root and clamps traversal inside share',
      () {
        expect(
          normalizeLocalVirtualPath(r'\\nas\media\movies\..\shows'),
          '/__unc__/nas/media/shows',
        );
        expect(
          normalizeLocalVirtualPath(r'\\?\UNC\nas\media\..\..\outside'),
          '/__unc__/nas/media/outside',
        );
        expect(normalizeLocalVirtualPath(r'\\nas\media'), '/__unc__/nas/media');
      },
    );

    test(
      'maps Android /sdcard and /storage/self/primary on segment boundary only',
      () {
        expect(
          normalizeLocalVirtualPath('/sdcard/Download', isAndroid: true),
          '/storage/emulated/0/Download',
        );
        expect(
          normalizeLocalVirtualPath('/sdcard', isAndroid: true),
          '/storage/emulated/0',
        );
        expect(
          normalizeLocalVirtualPath(
            '/storage/self/primary/DCIM',
            isAndroid: true,
          ),
          '/storage/emulated/0/DCIM',
        );
        expect(
          normalizeLocalVirtualPath('/sdcard2/DCIM', isAndroid: true),
          '/sdcard2/DCIM',
        );
        expect(
          normalizeLocalVirtualPath('/sdcard/Download', isAndroid: false),
          '/sdcard/Download',
        );
      },
    );
  });

  group('Boundary containment: isPathWithinBoundary (D-PATH-04)', () {
    test(
      'enforces strict path-segment boundary and rejects sibling prefixes',
      () {
        expect(
          isPathWithinBoundary('/storage/emulated/0', '/storage/emulated/0'),
          isTrue,
        );
        expect(
          isPathWithinBoundary(
            '/storage/emulated/0/Download',
            '/storage/emulated/0',
          ),
          isTrue,
        );
        expect(
          isPathWithinBoundary('/storage/emulated/00', '/storage/emulated/0'),
          isFalse,
        );
        expect(
          isPathWithinBoundary(
            '/storage/emulated/0_backup/file.txt',
            '/storage/emulated/0',
          ),
          isFalse,
        );
        expect(isPathWithinBoundary('/Movies2/a.mkv', '/Movies'), isFalse);
        expect(isPathWithinBoundary('/Movies/a.mkv', '/Movies'), isTrue);
        expect(isPathWithinBoundary('/anything', '/'), isTrue);
      },
    );
  });

  group('Entry name validation: isValidEntryName / validateEntryName', () {
    for (final vector in entryNames) {
      final name = vector['name']! as String;
      final input = vector['input']! as String;
      final valid = vector['valid']! as bool;
      test(name, () {
        expect(isValidEntryName(input), valid);
        if (valid) {
          expect(() => validateEntryName(input), returnsNormally);
        } else {
          expect(() => validateEntryName(input), throwsArgumentError);
        }
      });
    }
  });
}
