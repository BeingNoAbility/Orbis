import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/servers/server_form_dialog.dart';
import 'package:orbis/src/rust/models.dart';

/// Site management, playback engine selection, keychain status, and app info.
class SettingsPage extends ConsumerWidget {
  /// Creates the page.
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final servers = ref.watch(serverListProvider);
    final engine = ref.watch(playerEnginePreferenceProvider);
    final secretStore = ref.watch(secretStoreProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const _SectionHeader('Sites'),
          servers.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, _) => ListTile(title: Text(error.toString())),
            data: (list) => Column(
              children: [
                for (final server in list)
                  ListTile(
                    leading: Icon(
                      server.serverType == ServerType.openList
                          ? Icons.cloud_outlined
                          : Icons.dns_outlined,
                    ),
                    title: Text(server.name),
                    subtitle: Text(server.baseUrl),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Edit',
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () =>
                              ServerFormDialog.show(context, existing: server),
                        ),
                        IconButton(
                          tooltip: 'Delete',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => ref
                              .read(serverListProvider.notifier)
                              .remove(server.id),
                        ),
                      ],
                    ),
                  ),
                ListTile(
                  leading: const Icon(Icons.add),
                  title: const Text('Add site'),
                  onTap: () => ServerFormDialog.show(context),
                ),
              ],
            ),
          ),
          const Divider(),
          const _SectionHeader('Playback & Decoding'),
          ListTile(
            leading: const Icon(Icons.video_settings_outlined),
            title: const Text('Player Engine'),
            subtitle: Text(switch (engine) {
              PlayerEnginePreference.auto =>
                'Auto (libmpv primary · Media3 TV hardware fallback)',
              PlayerEnginePreference.mediaKit => 'media_kit (libmpv)',
              PlayerEnginePreference.media3 =>
                'AndroidX Media3 (TV Hardware Decode)',
            }),
            trailing: SegmentedButton<PlayerEnginePreference>(
              segments: const <ButtonSegment<PlayerEnginePreference>>[
                ButtonSegment<PlayerEnginePreference>(
                  value: PlayerEnginePreference.auto,
                  label: Text('Auto'),
                ),
                ButtonSegment<PlayerEnginePreference>(
                  value: PlayerEnginePreference.mediaKit,
                  label: Text('libmpv'),
                ),
                ButtonSegment<PlayerEnginePreference>(
                  value: PlayerEnginePreference.media3,
                  label: Text('Media3'),
                ),
              ],
              selected: <PlayerEnginePreference>{engine},
              onSelectionChanged: (selected) {
                ref
                    .read(playerEnginePreferenceProvider.notifier)
                    .select(selected.first);
              },
            ),
          ),
          const Divider(),
          const _SectionHeader('Security & Streaming'),
          ListTile(
            leading: const Icon(Icons.key_outlined),
            title: const Text('Credential Storage'),
            subtitle: Text(secretStore.backendLabel),
          ),
          const ListTile(
            leading: Icon(Icons.speed_outlined),
            title: Text('Local Streaming Proxy'),
            subtitle: Text(
              'Sliding-window RingBuffer read-ahead · 403 auto-refresh · 302 header preservation',
            ),
          ),
          const Divider(),
          const _SectionHeader('About'),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('Orbis'),
            subtitle: Text(
              'High-Performance OpenList & WebDAV Client · GPL-3.0',
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
