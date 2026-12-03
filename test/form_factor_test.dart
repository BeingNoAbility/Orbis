import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orbis/core/platform/form_factor.dart';

void main() {
  group('resolveFormFactor', () {
    test('an explicit TV flag always wins', () {
      for (final platform in TargetPlatform.values) {
        expect(
          resolveFormFactor(width: 390, isTv: true, platform: platform),
          AppFormFactor.tv,
        );
        expect(
          resolveFormFactor(width: 1920, isTv: true, platform: platform),
          AppFormFactor.tv,
        );
      }
    });

    test('desktop platforms are desktop at any width', () {
      for (final platform in <TargetPlatform>[
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.macOS,
      ]) {
        expect(
          resolveFormFactor(width: 390, isTv: false, platform: platform),
          AppFormFactor.desktop,
        );
      }
    });

    test('mobile platforms switch to desktop at 900 logical pixels', () {
      expect(
        resolveFormFactor(
          width: 899.9,
          isTv: false,
          platform: TargetPlatform.android,
        ),
        AppFormFactor.mobile,
      );
      expect(
        resolveFormFactor(
          width: 900,
          isTv: false,
          platform: TargetPlatform.android,
        ),
        AppFormFactor.desktop,
      );
      expect(
        resolveFormFactor(
          width: 390,
          isTv: false,
          platform: TargetPlatform.iOS,
        ),
        AppFormFactor.mobile,
      );
    });

    test('the documented viewports map to the expected shells', () {
      expect(
        resolveFormFactor(
          width: 1280,
          isTv: false,
          platform: TargetPlatform.linux,
        ),
        AppFormFactor.desktop,
      );
      expect(
        resolveFormFactor(
          width: 390,
          isTv: false,
          platform: TargetPlatform.android,
        ),
        AppFormFactor.mobile,
      );
      expect(
        resolveFormFactor(
          width: 1920,
          isTv: true,
          platform: TargetPlatform.android,
        ),
        AppFormFactor.tv,
      );
    });
  });
}
