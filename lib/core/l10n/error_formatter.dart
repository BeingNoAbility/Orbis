import 'package:orbis/core/l10n/app_strings.dart';
import 'package:orbis/src/rust/models.dart';

/// Translates raw Rust FFI / network exception strings into concise, actionable
/// end-user messages in Simplified Chinese or English.
String formatCoreError(
  Object error,
  AppStrings strings, {
  ServerType? serverType,
}) {
  var raw = error.toString().trim();
  if (raw.startsWith('Exception:')) {
    raw = raw.substring('Exception:'.length).trim();
  }
  final lower = raw.toLowerCase();

  if (raw.startsWith('[PERMISSION_DENIED]') ||
      lower.contains('permission denied') ||
      lower.contains('refresh without permission')) {
    return strings.isZh
        ? '当前账号没有执行该操作的权限（可能是只读账号或受限目录）。'
        : 'Permission denied — this account does not have write access here.';
  }
  if (raw.startsWith('[CONFLICT]') ||
      lower.contains('already exists') ||
      (lower.contains('file [') && lower.contains('exists'))) {
    return strings.isZh
        ? '目标目录已存在同名文件或文件夹，请先重命名后再试。'
        : 'An item with the same name already exists at the destination.';
  }
  if (raw.startsWith('[AUTH]')) {
    return strings.isZh
        ? '身份认证失败或会话已过期，请检查站点账号与密码。'
        : 'Authentication failed or session expired. Check your site credentials.';
  }
  if (raw.startsWith('[PASSWORD_REQUIRED]')) {
    return strings.isZh
        ? '此文件夹受访问密码保护，请输入密码后继续。'
        : 'This folder is password-protected.';
  }
  if (raw.startsWith('[NOT_FOUND]')) {
    return strings.isZh
        ? '找不到目标文件或目录，可能已被移动或删除。'
        : 'Item not found — it may have been moved or deleted.';
  }
  if (raw.startsWith('[RATE_LIMITED]') || lower.contains('http 429')) {
    return strings.isZh
        ? '服务端限流（HTTP 429），请稍后重试。'
        : 'Rate limited by server (HTTP 429). Please retry shortly.';
  }
  if (raw.startsWith('[UNSUPPORTED]')) {
    return strings.isZh
        ? '当前存储协议或服务端不支持此操作。'
        : 'This operation is not supported by the active storage backend.';
  }
  if (lower.contains('413') || lower.contains('payload too large')) {
    return strings.isZh
        ? '上传文件体积超出服务端或反向代理限制（HTTP 413）。'
        : 'Upload rejected: file exceeds server or proxy size limit (HTTP 413).';
  }
  if (lower.contains('524')) {
    return strings.isZh
        ? '上传在反向代理处超时（HTTP 524），建议分批或改用直连地址。'
        : 'Upload timed out at reverse proxy (HTTP 524).';
  }
  if ((lower.contains('(500)') || lower.contains('http 500')) &&
      serverType == ServerType.webDav) {
    return strings.isZh
        ? 'WebDAV 服务端返回 500 错误并拒绝了该操作；若后端为 OpenList，建议改用 OpenList 原生协议连接。'
        : 'WebDAV server returned HTTP 500. If this backend is OpenList, switch to the native OpenList protocol.';
  }
  if (raw.startsWith('[ERROR]')) {
    raw = raw.substring('[ERROR]'.length).trim();
  }
  if (lower.contains('connection failed') || lower.contains('timed out')) {
    return strings.isZh
        ? '网络连接失败或超时，请检查站点地址与网络状态。'
        : 'Network connection failed or timed out. Check your server URL and connectivity.';
  }
  return raw.isEmpty
      ? (strings.isZh ? '操作失败，请稍后重试。' : 'Operation failed. Please retry.')
      : raw;
}
