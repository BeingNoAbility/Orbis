import 'package:flutter/foundation.dart';

/// Which of the three shipped shells should be used.
enum AppFormFactor {
  /// Mouse + keyboard, wide window.
  desktop,

  /// Touch, narrow viewport.
  mobile,

  /// Android TV, D-pad driven, 10-foot UI.
  tv,
}

/// Resolves the shell to use.
///
/// Pure function so it can be unit-tested without a widget tree:
/// * an explicit `isTv` flag always wins;
/// * desktop platforms (or any viewport at least 900 logical pixels wide) get
///   the desktop shell;
/// * everything else is mobile.
AppFormFactor resolveFormFactor({
  required double width,
  required bool isTv,
  required TargetPlatform platform,
}) {
  if (isTv) return AppFormFactor.tv;
  const desktopPlatforms = {
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  };
  if (desktopPlatforms.contains(platform)) return AppFormFactor.desktop;
  if (width >= 900) return AppFormFactor.desktop;
  return AppFormFactor.mobile;
}
