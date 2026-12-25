import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/preview/markdown_document.dart';
import 'package:orbis/src/rust/models.dart';

/// Maximum distinct relative/local images resolved through the loopback proxy
/// for a single Markdown document (protects Rust's passthrough session table).
const int kMaxMarkdownLocalImagesPerDoc = 48;

/// Sandboxed Markdown image widget supporting:
/// - Same-server/local relative raster images via Orbis's loopback proxy
///   (capped at [kMaxMarkdownLocalImagesPerDoc] per document),
/// - Opt-in `https://` remote raster images (never `http://`, never `.svg`),
/// - Memory-bounded `cacheWidth` decoding and graceful alt-pill fallbacks.
class MarkdownImageWidget extends StatelessWidget {
  /// Creates a sandboxed Markdown image widget.
  const MarkdownImageWidget({
    required this.src,
    required this.alt,
    required this.linkHref,
    required this.isBlock,
    required this.docPath,
    required this.serverId,
    required this.localRoots,
    required this.isAndroid,
    required this.isTv,
    required this.allowRemoteImages,
    required this.resolveLocalImage,
    required this.onLinkTap,
    super.key,
  });

  final String src;
  final String alt;
  final String? linkHref;
  final bool isBlock;
  final String docPath;
  final String? serverId;
  final List<LocalRootEntry> localRoots;
  final bool isAndroid;
  final bool isTv;
  final bool allowRemoteImages;
  final Future<String>? Function(String virtualPath) resolveLocalImage;
  final Future<void> Function(String rawHref) onLinkTap;

  @override
  Widget build(BuildContext context) {
    final resolution = resolveMarkdownTarget(
      rawTarget: src,
      currentDocPath: docPath,
      serverId: serverId,
      localRoots: localRoots,
      isAndroid: isAndroid,
    );

    final Widget child = switch (resolution.kind) {
      MarkdownTargetKind.blocked => _buildAltPill(
        context,
        icon: Icons.broken_image_outlined,
      ),
      MarkdownTargetKind.localOrRemoteRelative =>
        !resolution.isRasterImage
            ? _buildAltPill(context, icon: Icons.image_outlined)
            : _buildRelativeImage(context, resolution.virtualPath!),
      MarkdownTargetKind.externalUrl => _buildExternalImage(
        context,
        uri: resolution.externalUri!,
        isRaster: resolution.isRasterImage,
      ),
    };

    Widget result = child;
    if (linkHref != null && linkHref!.trim().isNotEmpty) {
      final radius = BorderRadius.circular(
        isBlock ? AppTheme.radiusMd : AppTheme.radiusSm,
      );
      result = SelectionContainer.disabled(
        child: ExcludeFocus(
          excluding: isTv,
          child: InkWell(
            borderRadius: radius,
            onTap: () => unawaited(onLinkTap(linkHref!)),
            child: child,
          ),
        ),
      );
    }
    if (isBlock) {
      return Align(alignment: Alignment.centerLeft, child: result);
    }
    return result;
  }

  Widget _buildRelativeImage(BuildContext context, String virtualPath) {
    final urlFuture = resolveLocalImage(virtualPath);
    if (urlFuture == null) {
      return _buildAltPill(context, icon: Icons.image_outlined);
    }
    return FutureBuilder<String>(
      future: urlFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _buildLoadingPlaceholder(context);
        }
        final resolvedUrl = snapshot.data;
        if (snapshot.hasError || resolvedUrl == null || resolvedUrl.isEmpty) {
          return _buildAltPill(context, icon: Icons.broken_image_outlined);
        }
        return _buildNetworkImage(context, resolvedUrl);
      },
    );
  }

  Widget _buildExternalImage(
    BuildContext context, {
    required Uri uri,
    required bool isRaster,
  }) {
    if (uri.scheme.toLowerCase() != 'https' || !isRaster) {
      return _buildAltPill(context, icon: Icons.image_outlined);
    }
    if (!allowRemoteImages) {
      return _buildAltPill(context, icon: Icons.cloud_off_outlined);
    }
    return _buildNetworkImage(context, uri.toString());
  }

  Widget _buildNetworkImage(BuildContext context, String url) {
    final logicalWidth = MediaQuery.sizeOf(context).width.clamp(240.0, 860.0);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final targetPx = isBlock
        ? (logicalWidth * dpr).round().clamp(240, 1600)
        : (240 * dpr).round().clamp(120, 480);

    final image = Image.network(
      url,
      fit: BoxFit.contain,
      cacheWidth: targetPx,
      loadingBuilder: (context, child, loadingProgress) {
        if (loadingProgress == null) return child;
        return _buildLoadingPlaceholder(context);
      },
      errorBuilder: (context, _, _) =>
          _buildAltPill(context, icon: Icons.broken_image_outlined),
    );

    if (!isBlock) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 36, maxWidth: 220),
        child: ClipRRect(borderRadius: BorderRadius.circular(4), child: image),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 420),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        child: image,
      ),
    );
  }

  Widget _buildLoadingPlaceholder(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fill = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : MicaPalette.lightInkDark.withValues(alpha: 0.05);
    return SelectionContainer.disabled(
      child: Container(
        width: isBlock ? 180 : 64,
        height: isBlock ? 96 : 22,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(
            isBlock ? AppTheme.radiusMd : AppTheme.radiusSm,
          ),
          border: Border.all(color: AppTheme.hairline(context)),
        ),
        child: Icon(
          Icons.image_outlined,
          size: isBlock ? 22 : 14,
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
        ),
      ),
    );
  }

  Widget _buildAltPill(BuildContext context, {required IconData icon}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final label = alt.trim().isNotEmpty ? alt.trim() : _fallbackLabelFromSrc();
    return SelectionContainer.disabled(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: isBlock ? double.infinity : 260),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : MicaPalette.lightInkDark.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            border: Border.all(color: AppTheme.hairline(context)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fallbackLabelFromSrc() {
    var clean = src.trim();
    final hashIdx = clean.indexOf('#');
    if (hashIdx >= 0) clean = clean.substring(0, hashIdx);
    final queryIdx = clean.indexOf('?');
    if (queryIdx >= 0) clean = clean.substring(0, queryIdx);
    final parts = clean
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (parts.isNotEmpty) return parts.last;
    return 'image';
  }
}
