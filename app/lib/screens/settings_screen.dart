import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_controller.dart';
import '../main.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _alias;
  bool _discovery = false;
  bool _stealth = false;
  double _parallel = 4;
  bool _initialized = false;
  bool _savingAlias = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    final controller = AppScope.read(context);
    _alias = TextEditingController(text: controller.alias);
    _discovery = controller.core?.store.settings.discoveryEnabled ?? false;
    _stealth = controller.core?.store.settings.stealthAlias ?? false;
    _parallel = (controller.core?.maxParallelChunks ?? 4).toDouble();
    _initialized = true;
  }

  @override
  void dispose() {
    _alias.dispose();
    super.dispose();
  }

  Future<void> _saveAlias(AppController controller) async {
    final value = _alias.text.trim();
    if (value.isEmpty || value == controller.alias) return;
    setState(() => _savingAlias = true);
    try {
      await controller.setAlias(value);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Display name updated')));
    } finally {
      if (mounted) setState(() => _savingAlias = false);
    }
  }

  Future<void> _pickDownloads(AppController controller) async {
    final path = await getDirectoryPath(confirmButtonText: 'Use this folder');
    if (path == null) return;
    await controller.setDownloads(path);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Downloads: $path')));
  }

  Future<void> _disableAllCommands(AppController controller) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Disable command execution everywhere?'),
        content: const Text(
          'Every chat loses the permission immediately. You can re-enable a '
          'specific chat later with its confirmation dialog.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('Disable all'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await controller.disableAllCommands();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Command execution disabled for every chat'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final theme = Theme.of(context);
    final core = controller.core;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: core == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                _Section(title: 'This device'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: _alias,
                          maxLength: 48,
                          decoration: InputDecoration(
                            labelText: 'Display name',
                            helperText: 'Shown to paired contacts; only in beacons if Visible on LAN is on',
                            suffixIcon: _savingAlias
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : IconButton(
                                    tooltip: 'Save',
                                    onPressed: () => _saveAlias(controller),
                                    icon: const Icon(Icons.check),
                                  ),
                          ),
                          onSubmitted: (_) => _saveAlias(controller),
                        ),
                        const SizedBox(height: 6),
                        _KeyValue(
                          label: 'Device ID',
                          value: controller.deviceId,
                        ),
                        const SizedBox(height: 6),
                        _KeyValue(
                          label: 'HTTPS port',
                          value: '${controller.port} (TLS 1.3, pinned)',
                        ),
                        const SizedBox(height: 6),
                        _KeyValue(
                          label: 'Discovery',
                          value: controller.discoveryStatus,
                        ),
                      ],
                    ),
                  ),
                ),
                _Section(title: 'Transfers'),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: const Text('Downloads folder'),
                        subtitle: Text(
                          core.downloadsDir,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: TextButton(
                          onPressed: () => _pickDownloads(controller),
                          child: const Text('Change'),
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Row(
                          children: [
                            const Icon(Icons.speed),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Parallel chunks: ${_parallel.round()}'),
                                  Text(
                                    'More connections use more memory but can '
                                    'hide TLS latency on fast links.',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Slider(
                        value: _parallel,
                        min: 1,
                        max: 16,
                        divisions: 15,
                        label: '${_parallel.round()}',
                        onChanged: (value) => setState(() => _parallel = value),
                        onChangeEnd: (value) =>
                            controller.setMaxParallelChunks(value.round()),
                      ),
                    ],
                  ),
                ),
                _Section(title: 'Visibility & privacy'),
                Card(
                  child: Column(
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.wifi_tethering),
                        title: const Text('Visible on LAN'),
                        subtitle: const Text(
                          'Off by default. When on, this device sends LAN '
                          'beacons and answers mDNS so nearby devices can find '
                          'it. Pairing by code, QR or address always works.',
                        ),
                        value: _discovery,
                        onChanged: (value) async {
                          setState(() => _discovery = value);
                          await controller.setDiscoveryEnabled(value);
                        },
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.visibility_off_outlined),
                        title: const Text('Hide my name in beacons'),
                        subtitle: const Text(
                          'Only used while Visible on LAN is on. Paired contacts '
                          'still recognise your rotating tag; unpaired devices '
                          'only see "Any-Share device".',
                        ),
                        value: _stealth,
                        onChanged: _discovery
                            ? (value) async {
                                setState(() => _stealth = value);
                                await controller.setStealthAlias(value);
                              }
                            : null,
                      ),
                      const Divider(height: 1),
                      const ListTile(
                        leading: Icon(Icons.lock_outline),
                        title: Text('No unsolicited traffic when off'),
                        subtitle: Text(
                          'With Visible on LAN off, Any-Share opens no '
                          'multicast or broadcast sockets. Returning sessions '
                          'reconnect only to addresses you already paired with.',
                        ),
                      ),
                    ],
                  ),
                ),
                _Section(title: 'Command execution'),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.terminal),
                        title: const Text('Off by default, per chat'),
                        subtitle: Text(
                          controller.chatsWithCommands == 0
                              ? 'No chat can run commands. Enable it from the '
                                    'shield/terminal button inside a specific chat.'
                              : '${controller.chatsWithCommands} chat'
                                    '${controller.chatsWithCommands == 1 ? '' : 's'} '
                                    'can run sandboxed commands. Each chat is an '
                                    'independent allow-list sandbox.',
                        ),
                      ),
                      if (controller.chatsWithCommands > 0) ...[
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.stop_circle_outlined),
                          title: const Text(
                            'Disable command execution everywhere',
                          ),
                          subtitle: const Text(
                            'Emergency stop. Does not delete chats or files.',
                          ),
                          trailing: FilledButton.tonal(
                            onPressed: () => _disableAllCommands(controller),
                            child: const Text('Disable all'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                _Section(title: 'Security'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.shield_outlined),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Long-term P-256 identity, self-signed '
                                'certificate, per-contact pinning',
                                style: theme.textTheme.titleSmall,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Private keys never leave this device. Every request '
                          'except the hello and pairing handshakes is signed and '
                          'replay-protected. Bulk data relies on TLS 1.3 AEAD '
                          'for integrity to avoid double-hashing large files.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: controller.deviceId),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Device ID copied')),
                            );
                          },
                          icon: const Icon(Icons.copy, size: 18),
                          label: const Text('Copy device ID'),
                        ),
                      ],
                    ),
                  ),
                ),
                _Section(title: 'About'),
                Card(
                  child: const Column(
                    children: [
                      ListTile(
                        leading: Icon(Icons.info_outline),
                        title: Text('Any-Share'),
                        subtitle: Text(
                          'Offline-first LAN chat and large-file transfer. '
                          'No cloud, no accounts, no internet.',
                        ),
                      ),
                      ListTile(
                        leading: Icon(Icons.devices),
                        title: Text('Platforms'),
                        subtitle: Text(
                          'Windows · macOS · Linux · Android · iOS',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Text(
        title.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          letterSpacing: 1.1,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

class _KeyValue extends StatelessWidget {
  const _KeyValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 88,
          child: Text(label, style: Theme.of(context).textTheme.bodySmall),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontFamily: 'monospace'),
          ),
        ),
      ],
    );
  }
}
