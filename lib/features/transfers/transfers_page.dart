import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';

/// Full-screen transfer queue (mobile/TV route target) styled in 2B Modern Frosted.
class TransfersPage extends ConsumerWidget {
  /// Creates the page.
  const TransfersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(appStringsProvider);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(title: Text(strings.transfersTitle)),
      body: AppTheme.micaBackdrop(
        context,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppTheme.gutter),
            child: AppTheme.frostedPanel(
              context,
              borderRadius: AppTheme.radiusLg,
              child: const TransfersPanel(),
            ),
          ),
        ),
      ),
    );
  }
}
