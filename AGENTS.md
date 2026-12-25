# Orbis Verification Commands

## Rust Core (`rust/`)
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test --all-targets
cargo deny check advisories licenses bans sources
cargo machete .
cargo clippy --lib --target aarch64-linux-android --target armv7-linux-androideabi -- -D warnings
cargo check --target x86_64-pc-windows-gnu

## Dart / Flutter (repo root)
flutter gen-l10n && git diff --exit-code lib/l10n/
dart format --output=none --set-exit-if-changed lib test integration_test tool
flutter analyze
dart run tool/arch_guard/check_architecture.dart
flutter build linux --debug
ORBIS_RUST_LIB_PATH=build/linux/x64/debug/bundle/lib/librust_lib_orbis.so flutter test

## Curated Mutation Suites (45/45 real kills)
python3 tool/mutation_test/run_rust_mutations.py
dart run tool/mutation_test/run_mutations.dart --jobs=4

## Android & Release Scripts
flutter build apk --config-only --flavor github && (cd android && ./gradlew :app:compileGithubReleaseKotlin :app:compilePlayReleaseKotlin :app:lintGithubRelease :app:lintPlayRelease :app:testGithubDebugUnitTest :app:testPlayDebugUnitTest -x :rust_lib_orbis:cargokitCargoBuildRust_lib_orbisRelease -x :rust_lib_orbis:cargokitCargoBuildRust_lib_orbisDebug --no-daemon)
python3 -m unittest discover -s scripts -p 'test_*.py'
python3 scripts/verify_android_16kb.py <apk-or-aab...>
