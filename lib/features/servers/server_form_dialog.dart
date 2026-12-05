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
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  ServerConfig _buildConfig() {
    final existing = widget.existing;
    final now = DateTime.now().millisecondsSinceEpoch;
    return ServerConfig(
      id: existing?.id ?? '',
      name: _name.text.trim(),
      serverType: _type,
      baseUrl: _baseUrl.text.trim(),
      username: _username.text.trim(),
      password: _password.text,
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
      final capabilities = await ref
          .read(coreRepositoryProvider)
          .testServerConnection(_buildConfig());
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
      final stored = await ref
          .read(serverListProvider.notifier)
          .save(_buildConfig());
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
                  ButtonSegment<ServerType>(
                    value: ServerType.smb,
                    label: Text(strings.smbBetaLabel),
                  ),
                ],
                selected: {_type},
                onSelectionChanged: (selection) =>
                    setState(() => _type = selection.first),
              ),
              const SizedBox(height: 10),
              if (_type == ServerType.smb) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    strings.smbExperimentalHint,
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: _baseUrl,
                decoration: InputDecoration(
                  labelText: _type == ServerType.smb
                      ? strings.smbShareUrl
                      : strings.baseUrl,
                  hintText: _type == ServerType.smb
                      ? r'smb://192.168.1.10/Movies or \192.168.1.10\Movies'
                      : 'http://192.168.1.10:5244',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _username,
                decoration: InputDecoration(
                  labelText: _type == ServerType.smb
                      ? strings.smbUsername
                      : strings.username,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _password,
                obscureText: true,
                decoration: InputDecoration(labelText: strings.password),
              ),
              const SizedBox(height: 6),
              if (_type != ServerType.smb)
                SwitchListTile(
                  value: _allowInsecureTls,
                  onChanged: (value) =>
                      setState(() => _allowInsecureTls = value),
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
