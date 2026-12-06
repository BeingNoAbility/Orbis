import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/src/rust/models.dart';

/// Add/edit dialog for OpenList and WebDAV sites.
class ServerFormDialog extends ConsumerStatefulWidget {
  /// Creates the dialog.
  const ServerFormDialog({this.existing, super.key});

  /// Site being edited, or `null` when creating a new one.
  final ServerConfig? existing;

  /// Shows the dialog; resolves to the stored configuration or `null`.
  static Future<ServerConfig?> show(
    BuildContext context, {
    ServerConfig? existing,
  }) {
    return showDialog<ServerConfig>(
      context: context,
      builder: (context) => ServerFormDialog(existing: existing),
    );
  }

  @override
  ConsumerState<ServerFormDialog> createState() => _ServerFormDialogState();
}

class _ServerFormDialogState extends ConsumerState<ServerFormDialog> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _username;
  late final TextEditingController _password;
  late ServerType _type;
  late bool _allowInsecureTls;
  bool _passwordEdited = false;
  String? _testResult;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _baseUrl = TextEditingController(text: existing?.baseUrl ?? '');
    _username = TextEditingController(text: existing?.username ?? '');
    _password = TextEditingController(text: existing?.password ?? '');
    _type = existing?.serverType ?? ServerType.openList;
    _allowInsecureTls = existing?.allowInsecureTls ?? false;
    if (existing != null && existing.password.isEmpty) {
      unawaited(_hydratePasswordFromVault(existing.id));
    }
  }

  Future<void> _hydratePasswordFromVault(String serverId) async {
    final secret = await ref.read(secretStoreProvider).readPassword(serverId);
    if (!mounted || _passwordEdited || secret == null || secret.isEmpty) return;
    _password.text = secret;
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<ServerConfig> _buildResolvedConfig() async {
    final existing = widget.existing;
    var pwd = _password.text;
    if (existing != null && !_passwordEdited && pwd.isEmpty) {
      pwd = await ref.read(secretStoreProvider).readPassword(existing.id) ?? '';
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    return ServerConfig(
      id: existing?.id ?? '',
      name: _name.text.trim(),
      serverType: _type,
      baseUrl: _baseUrl.text.trim(),
      username: _username.text.trim(),
      password: pwd,
      rootPath: existing?.rootPath ?? '/',
      allowInsecureTls: _allowInsecureTls,
      maxConcurrency: existing?.maxConcurrency ?? 4,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
  }

  Future<void> _testConnection() async {
    setState(() {
      _busy = true;
      _testResult = null;
    });
    try {
      final config = await _buildResolvedConfig();
      final capabilities = await ref
          .read(coreRepositoryProvider)
          .testServerConnection(config);
      if (!mounted) return;
      setState(() {
        _testResult =
            'Connected. Search: ${capabilities.supportsServerSearch ? 'yes' : 'no'}, '
            'thumbnails: ${capabilities.supportsThumbnails ? 'yes' : 'no'}';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _testResult = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _baseUrl.text.trim().isEmpty) {
      setState(() => _testResult = 'Name and URL are required');
      return;
    }
    setState(() => _busy = true);
    try {
      final config = await _buildResolvedConfig();
      final stored = await ref.read(serverListProvider.notifier).save(config);
      if (!mounted) return;
      Navigator.of(context).pop(stored);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _testResult = error.toString();
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(appStringsProvider);
    return AlertDialog(
      title: Text(widget.existing == null ? strings.addSite : strings.editSite),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _name,
                decoration: InputDecoration(labelText: strings.displayName),
              ),
              const SizedBox(height: 10),
              SegmentedButton<ServerType>(
                segments: [
                  ButtonSegment<ServerType>(
                    value: ServerType.openList,
                    label: Text('OpenList'),
                  ),
                  ButtonSegment<ServerType>(
                    value: ServerType.webDav,
                    label: Text('WebDAV'),
                  ),
                ],
                selected: {_type},
                onSelectionChanged: (selection) =>
                    setState(() => _type = selection.first),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _baseUrl,
                decoration: InputDecoration(
                  labelText: strings.baseUrl,
                  hintText: 'http://192.168.1.10:5244',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _username,
                decoration: InputDecoration(labelText: strings.username),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _password,
                obscureText: true,
                onChanged: (_) => _passwordEdited = true,
                decoration: InputDecoration(labelText: strings.password),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                value: _allowInsecureTls,
                onChanged: (value) => setState(() => _allowInsecureTls = value),
                title: Text(strings.allowInsecureTls),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
              if (_testResult != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _testResult!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        TextButton(
          onPressed: _busy ? null : _testConnection,
          child: Text(strings.testConnection),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(strings.save),
        ),
      ],
    );
  }
}
