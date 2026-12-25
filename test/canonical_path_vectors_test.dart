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

  test('fixture contains all 73 canonical vectors', () {
    expect(virtualPaths.length + localPaths.length + entryNames.length, 73);
  });

  group('Layer 1: normalizeVirtualPath', () {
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
  });

  group('Layer 2: normalizeLocalVirtualPath', () {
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
