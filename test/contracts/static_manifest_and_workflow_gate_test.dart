import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbis/core/providers/core_providers.dart';

String _readRepoFile(String relPath) {
  final file = File(relPath);
  expect(
    file.existsSync(),
    isTrue,
    reason: 'Required repository contract file `$relPath` is missing.',
  );
  return file.readAsStringSync();
}

String _extractMatch(String content, RegExp pattern, String description) {
  final match = pattern.firstMatch(content);
  expect(
    match,
    isNotNull,
    reason: 'Failed to locate $description with pattern ${pattern.pattern}.',
  );
  return match!.group(1)!;
}

void main() {
  group('Static Manifest, Parity & Native Build Gates', () {
    test('semver parity across pubspec.yaml, rust/Cargo.toml, and kAppFallbackVersion', () {
      final pubspec = _readRepoFile('pubspec.yaml');
      final cargoToml = _readRepoFile('rust/Cargo.toml');

      final pubspecVersion = _extractMatch(
        pubspec,
        RegExp(
          r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+[0-9]+)?\s*$',
          multiLine: true,
        ),
        'pubspec.yaml version',
      );
      final cargoVersion = _extractMatch(
        cargoToml,
        RegExp(
          r'^version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"\s*$',
          multiLine: true,
        ),
        'rust/Cargo.toml version',
      );

      expect(cargoVersion, pubspecVersion);
      expect(kAppFallbackVersion, pubspecVersion);
    });

    test('flutter_rust_bridge version parity across pubspec.yaml, rust/Cargo.toml, and frb_generated.dart', () {
      final pubspec = _readRepoFile('pubspec.yaml');
      final cargoToml = _readRepoFile('rust/Cargo.toml');
      final frbGenerated = _readRepoFile('lib/src/rust/frb_generated.dart');

      final pubFrb = _extractMatch(
        pubspec,
        RegExp(
          r'^\s*flutter_rust_bridge:\s*\^?([0-9]+\.[0-9]+\.[0-9]+)',
          multiLine: true,
        ),
        'pubspec flutter_rust_bridge version',
      );
      final cargoFrb = _extractMatch(
        cargoToml,
        RegExp(r'flutter_rust_bridge\s*=\s*"=?([0-9]+\.[0-9]+\.[0-9]+)"'),
        'Cargo.toml flutter_rust_bridge version',
      );
      final codegenFrb = _extractMatch(
        frbGenerated,
        RegExp(r"String get codegenVersion => '([0-9]+\.[0-9]+\.[0-9]+)';"),
        'frb_generated.dart codegenVersion',
      );

      expect(cargoFrb, pubFrb);
      expect(codegenFrb, pubFrb);
    });

    test('AndroidManifest.xml enforces backup, network security, storage, service, and FileProvider invariants', () {
      final manifest = _readRepoFile(
        'android/app/src/main/AndroidManifest.xml',
      );

      expect(manifest, contains('android:allowBackup="false"'));
      expect(
        manifest,
        contains('android:fullBackupContent="@xml/backup_rules"'),
      );
      expect(
        manifest,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );
      expect(
        manifest,
        contains(
          'android:networkSecurityConfig="@xml/network_security_config"',
        ),
      );
      expect(manifest, contains('android.permission.MANAGE_EXTERNAL_STORAGE'));
      expect(manifest, contains('android:name=".TransferForegroundService"'));
      expect(manifest, contains('android:foregroundServiceType="dataSync"'));
      expect(manifest, contains('androidx.core.content.FileProvider'));
      expect(
        RegExp(
          r'<service[^>]*android:name="\.TransferForegroundService"[^>]*android:exported="false"',
          dotAll: true,
        ).hasMatch(manifest),
        isTrue,
      );
      expect(
        RegExp(
          r'<provider[^>]*androidx\.core\.content\.FileProvider[^>]*android:exported="false"',
          dotAll: true,
        ).hasMatch(manifest),
        isTrue,
      );

      // Inbound share filters must accept ACTION_SEND / ACTION_SEND_MULTIPLE
      // with DEFAULT category ONLY (never BROWSABLE).
      expect(manifest, isNot(contains('android.intent.category.BROWSABLE')));
      final sendFilter = RegExp(
        r'<intent-filter>\s*<action android:name="android\.intent\.action\.SEND"\s*/>\s*<category android:name="android\.intent\.category\.DEFAULT"\s*/>\s*<data android:mimeType="\*/\*"\s*/>\s*</intent-filter>',
        dotAll: true,
      );
      final sendMultipleFilter = RegExp(
        r'<intent-filter>\s*<action android:name="android\.intent\.action\.SEND_MULTIPLE"\s*/>\s*<category android:name="android\.intent\.category\.DEFAULT"\s*/>\s*<data android:mimeType="\*/\*"\s*/>\s*</intent-filter>',
        dotAll: true,
      );
      expect(
        sendFilter.hasMatch(manifest),
        isTrue,
        reason: 'AndroidManifest.xml must register ACTION_SEND with DEFAULT category only.',
      );
      expect(
        sendMultipleFilter.hasMatch(manifest),
        isTrue,
        reason: 'AndroidManifest.xml must register ACTION_SEND_MULTIPLE with DEFAULT category only.',
      );
    });

    test('Android XML security & FileProvider rules exclude databases and allow LAN/user CA', () {
      final dataRules = _readRepoFile(
        'android/app/src/main/res/xml/data_extraction_rules.xml',
      );
      final backupRules = _readRepoFile(
        'android/app/src/main/res/xml/backup_rules.xml',
      );
      final netSec = _readRepoFile(
        'android/app/src/main/res/xml/network_security_config.xml',
      );
      final filePaths = _readRepoFile(
        'android/app/src/main/res/xml/file_paths.xml',
      );

      for (final domain in const <String>[
        'root',
        'file',
        'database',
        'sharedpref',
        'external',
      ]) {
        expect(dataRules, contains('domain="$domain"'));
        expect(backupRules, contains('domain="$domain"'));
      }
      expect(netSec, contains('cleartextTrafficPermitted="true"'));
      expect(netSec, contains('src="system"'));
      expect(netSec, contains('src="user"'));

      final filePathsNoComments = filePaths.replaceAll(
        RegExp(r'<!--[\s\S]*?-->'),
        '',
      );
      expect(filePathsNoComments, contains('path="exports/"'));
      expect(filePathsNoComments, contains('path="storage/"'));
      expect(
        filePathsNoComments,
        isNot(contains('<files-path name="files" path="."')),
      );
      expect(filePathsNoComments, isNot(contains('databases')));
    });

    test('android/app/build.gradle.kts locks strict lint, 16KB packaging, signing isolation, and ABI stripping', () {
      final gradle = _readRepoFile('android/app/build.gradle.kts');

      expect(gradle, contains('buildConfig = true'));
      expect(gradle, contains('useLegacyPackaging = false'));
      expect(gradle, contains('isReturnDefaultValues = true'));
      expect(gradle, contains('allWarningsAsErrors.set(true)'));
      expect(gradle, contains('abortOnError = true'));
      expect(gradle, contains('warningsAsErrors = true'));
      expect(gradle, isNot(contains('baseline =')));
      for (final allowedLintId in const <String>[
        '"GradleDependency"',
        '"AndroidGradlePluginVersion"',
        '"NewerVersionAvailable"',
        '"OldTargetApi"',
        '"ScopedStorage"',
        '"InsecureBaseConfiguration"',
      ]) {
        expect(gradle, contains(allowedLintId));
      }
      expect(gradle, contains('isMinifyEnabled = true'));
      expect(gradle, contains('isShrinkResources = true'));
      expect(gradle, contains('debugSymbolLevel = "SYMBOL_TABLE"'));
      expect(gradle, contains('"lib/x86/**"'));
      expect(gradle, contains('"lib/x86_64/**"'));
      expect(gradle, contains('val media3Version = "'));
      expect(
        gradle,
        contains('io.github.anilbeesetti:nextlib-media3ext:\$media3Version'),
      );
      expect(gradle, contains('Play Upload Keystore is required'));
      expect(
        gradle,
        contains('release keystore is required for tagged CI releases'),
      );

      // Fail-closed Play Store update-check BuildConfig lock.
      expect(
        RegExp(
          r'create\("play"\)\s*\{[^}]*buildConfigField\("boolean",\s*"ALLOW_MANUAL_UPDATE_CHECK",\s*"false"\)',
          dotAll: true,
        ).hasMatch(gradle),
        isTrue,
        reason: 'play flavor MUST set ALLOW_MANUAL_UPDATE_CHECK = false.',
      );
      expect(
        RegExp(
          r'create\("github"\)\s*\{[^}]*buildConfigField\("boolean",\s*"ALLOW_MANUAL_UPDATE_CHECK",\s*"true"\)',
          dotAll: true,
        ).hasMatch(gradle),
        isTrue,
        reason: 'github flavor MUST set ALLOW_MANUAL_UPDATE_CHECK = true.',
      );
    });

    test('macOS Runner Xcode project registers DesktopDropAndTrash.swift in Sources', () {
      final pbxproj = _readRepoFile('macos/Runner.xcodeproj/project.pbxproj');

      expect(
        pbxproj,
        contains(
          'DesktopDropAndTrash.swift in Sources */ = {isa = PBXBuildFile;',
        ),
      );
      expect(
        pbxproj,
        contains(
          'DesktopDropAndTrash.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DesktopDropAndTrash.swift;',
        ),
      );
      expect(
        RegExp(
          r'isa = PBXSourcesBuildPhase;[\s\S]*?DesktopDropAndTrash\.swift in Sources',
        ).hasMatch(pbxproj),
        isTrue,
      );
    });

    test('rust_builder, rust/.cargo/config.toml, and proguard-rules.pro lock 16KB/Java17/keep rules', () {
      final rustBuilderGradle = _readRepoFile(
        'rust_builder/android/build.gradle',
      );
      final cargoConfig = _readRepoFile('rust/.cargo/config.toml');
      final proguard = _readRepoFile('android/app/proguard-rules.pro');

      expect(rustBuilderGradle, contains('JavaVersion.VERSION_17'));
      expect(rustBuilderGradle, contains('minSdkVersion 24'));

      expect(cargoConfig, contains('[target.aarch64-linux-android]'));
      expect(cargoConfig, contains('[target.x86_64-linux-android]'));
      expect(cargoConfig, contains('max-page-size=16384'));

      expect(proguard, contains('-keep class com.orbis.orbis.MainActivity'));
      expect(
        proguard,
        contains('-keep class com.orbis.orbis.TransferForegroundService'),
      );
      expect(
        proguard,
        contains('-keep class io.github.anilbeesetti.nextlib.**'),
      );
      expect(proguard, contains('-keep class androidx.media3.effect.**'));
      expect(proguard, contains('-keep class jp.espresso3389.pdfrx.**'));
      expect(
        proguard,
        contains('-keep class com.it_nomads.fluttersecurestorage.**'),
      );
    });
  });

  group('Workflow CI/Release Gates', () {
    test('reusable_verify_gates.yml, ci.yml, and release.yml enforce unified blocking gates', () {
      final reusable = _readRepoFile(
        '.github/workflows/reusable_verify_gates.yml',
      );
      final ci = _readRepoFile('.github/workflows/ci.yml');
      final release = _readRepoFile('.github/workflows/release.yml');

      // Reusable verify gates must define all 6 jobs with pinned toolchain versions and zero allowlists.
      expect(reusable, contains('workflow_call:'));
      for (final job in const <String>[
        'supply-chain:',
        'rust-core-linux:',
        'flutter-verify:',
        'android-verify:',
        'windows-verify:',
        'macos-verify:',
      ]) {
        expect(reusable, contains(job));
      }
      expect(reusable, contains('check_architecture.dart'));
      expect(reusable, contains('run_mutations.dart'));
      expect(reusable, contains('run_rust_mutations.py'));
      expect(reusable, isNot(contains('continue-on-error: true')));

      // ci.yml calls reusable_verify_gates.yml
      expect(ci, contains('./.github/workflows/reusable_verify_gates.yml'));
      expect(ci, isNot(contains('continue-on-error: true')));

      // release.yml blocks packaging on verify_gates, rejects debug signing & duplicate RUSTFLAGS,
      // checks all 4 APKs + Play AAB for 16KB alignment and Play != GitHub signing separation.
      expect(
        release,
        contains('./.github/workflows/reusable_verify_gates.yml'),
      );
      expect(release, contains('needs: [verify_gates]'));
      expect(release, isNot(contains('continue-on-error: true')));
      expect(
        release,
        isNot(
          RegExp(r'^\s*RUSTFLAGS:', multiLine: true).hasMatch(release)
              ? 'RUSTFLAGS:'
              : '__NEVER__',
        ),
      );
      expect(
        RegExp(r'^\s*RUSTFLAGS:', multiLine: true).hasMatch(release),
        isFalse,
        reason: 'release.yml must not declare duplicate RUSTFLAGS env vars (overriding rust/.cargo/config.toml).',
      );
      expect(release, contains('CN=Android Debug'));
      expect(release, contains('verify_android_16kb.py'));
      expect(release, contains('apksigner'));
      expect(release, contains('jarsigner'));
      expect(release, contains('play-store-aab'));
      expect(
        RegExp(
          r'flutter build appbundle --release --flavor play[^\n]*\\\s*\n\s*--dart-define=ORBIS_FLAVOR=play',
        ).hasMatch(release),
        isTrue,
        reason: 'release.yml Play AAB build MUST pass --dart-define=ORBIS_FLAVOR=play.',
      );
    });

    test('composite Android setup action, dependabot.yml, and thin AGENTS.md exist', () {
      final setupAction = _readRepoFile(
        '.github/actions/setup-android-build/action.yml',
      );
      final dependabot = _readRepoFile('.github/dependabot.yml');
      final agentsMd = _readRepoFile('AGENTS.md');

      expect(setupAction, contains('CC_aarch64_linux_android'));
      expect(setupAction, contains('CC_armv7_linux_androideabi'));
      expect(dependabot, contains('github-actions'));
      expect(dependabot, contains('cargo'));
      expect(dependabot, contains('pub'));
      expect(dependabot, contains('gradle'));

      final agentsLines = agentsMd
          .split('\n')
          .where((l) => l.isNotEmpty)
          .length;
      expect(agentsLines, lessThanOrEqualTo(30));
    });
  });
}
