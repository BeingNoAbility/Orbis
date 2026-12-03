import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';

/// Full-screen transfer queue (mobile/TV route target).
class TransfersPage extends ConsumerWidget {
  /// Creates the page.
  const TransfersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(title: const Text('Transfers')),
      body: const TransfersPanel(),
    );
  }
}
