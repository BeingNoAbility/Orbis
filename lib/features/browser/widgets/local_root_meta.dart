import 'package:material_ui/material_ui.dart';
import 'package:orbis/src/rust/models.dart';

/// Returns the localized display label for a host [LocalRootEntry].
String localRootLabel(LocalRootEntry root, {required bool isZh}) {
  if (!isZh) {
    return root.name == 'Home' ? 'Home Folder' : root.name;
  }
  return switch (root.name) {
    'Home' => '主目录',
    'Desktop' => '桌面',
    'Downloads' || 'Download' => '下载',
    'Documents' => '文档',
    'Internal Storage' => '本机内部存储',
    'DCIM' => '相册 (DCIM)',
    'Movies' => '视频',
    '/' => '根目录 (/)',
    _ => root.name,
  };
}

/// Returns the semantic Material icon for a [LocalRootEntry.kind].
IconData localRootIcon(String kind, {bool rounded = false}) {
  if (rounded) {
    return switch (kind) {
      'home' => Icons.home_rounded,
      'desktop' => Icons.desktop_windows_rounded,
      'downloads' => Icons.download_rounded,
      'documents' => Icons.description_rounded,
      'dcim' => Icons.photo_library_rounded,
      'drive' || 'volume' => Icons.storage_rounded,
      _ => Icons.folder_rounded,
    };
  }
  return switch (kind) {
    'home' => Icons.home_outlined,
    'desktop' => Icons.desktop_windows_outlined,
    'downloads' => Icons.download_outlined,
    'documents' => Icons.description_outlined,
    'dcim' => Icons.photo_library_outlined,
    'drive' || 'volume' => Icons.storage_rounded,
    _ => Icons.folder_outlined,
  };
}
