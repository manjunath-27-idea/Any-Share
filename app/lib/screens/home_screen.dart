import 'package:flutter/material.dart';
import 'package:peershare_core/peershare_core.dart';

import '../app_controller.dart';
import '../main.dart';
import '../util/format.dart';
import '../widgets/pairing_dialogs.dart';
import 'chat_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Icon(Icons.hub_outlined),
            SizedBox(width: 10),
            Text('Any-Share'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Retry queued work',
            onPressed: controller.running ? controller.retry : null,
            icon: const Icon(Icons.sync),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: _body(context, controller),
      floatingActionButton: controller.running
          ? FloatingActionButton.extended(
              onPressed: () => showMyCodeDialog(context),
              icon: const Icon(Icons.qr_code_2),
              label: const Text('My code'),
            )
          : null,
    );
  }

  Widget _body(BuildContext context, AppController controller) {
    if (controller.starting) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Starting local service…'),
          ],
        ),
      );
    }
    if (controller.fatalError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                'Any-Share could not start',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(controller.fatalError!, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(
                'If the port is already in use, change it in Settings on the '
                'other instance, or close the conflicting app. Windows users '
                'may need to allow the app through the firewall.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
    }

    final contacts = controller.contacts;
    final nearby = controller.nearby;
    final transfers = controller.transfers.take(6).toList();

    return RefreshIndicator(
      onRefresh: controller.retry,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: [
          _IdentityCard(controller: controller),
          if (controller.lastNotice != null) ...[
            const SizedBox(height: 12),
            _NoticeCard(
              text: controller.lastNotice!,
              onDismiss: controller.clearNotice,
            ),
          ],
          if (controller.isolationSuspected) ...[
            const SizedBox(height: 12),
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(Icons.wifi_off_outlined),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'No peers found yet. Many guest/enterprise Wi-Fi networks '
                        'block multicast. Try a hotspot or add a device by address.',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 22),
          _SectionHeader(
            title: 'Contacts',
            subtitle: contacts.isEmpty
                ? 'Pair a device to start chatting'
                : '${contacts.length} trusted device${contacts.length == 1 ? '' : 's'}',
            action: TextButton.icon(
              onPressed: () => showPairDeviceDialog(context),
              icon: const Icon(Icons.add_link),
              label: const Text('Pair'),
            ),
          ),
          if (contacts.isEmpty)
            const _EmptyCard(
              icon: Icons.people_outline,
              text: 'No contacts yet. Show your code or pair with a nearby device.',
            )
          else
            ...contacts.map(
              (contact) =>
                  _ContactTile(controller: controller, contact: contact),
            ),
          const SizedBox(height: 22),
          _SectionHeader(
            title: 'Nearby',
            subtitle: !controller.discoveryEnabled
                ? 'Visible on LAN is off'
                : nearby.isEmpty
                ? 'Listening for announcements'
                : 'Devices visible on this network',
            action: IconButton(
              tooltip: 'Add by address',
              onPressed: () => showManualAddDialog(context),
              icon: const Icon(Icons.add),
            ),
          ),
          if (nearby.isEmpty)
            _EmptyCard(
              icon: controller.discoveryEnabled
                  ? Icons.radar
                  : Icons.wifi_off_outlined,
              text: controller.discoveryEnabled
                  ? 'Searching for Any-Share devices on this LAN…'
                  : 'Turn on “Visible on LAN” in Settings, or add a device '
                        'by address with +.',
            )
          else
            ...nearby.map((peer) => _NearbyTile(peer: peer)),
          if (transfers.isNotEmpty) ...[
            const SizedBox(height: 22),
            _SectionHeader(title: 'Transfers', subtitle: 'Recent and active'),
            ...transfers.map(
              (job) => _TransferTile(
                job: job,
                peerAlias: controller.contact(job.peerId)?.alias ?? 'Device',
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _IdentityCard extends StatelessWidget {
  const _IdentityCard({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [scheme.primaryContainer, scheme.surfaceContainerHighest],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: scheme.primary,
                  child: Text(
                    controller.alias.isEmpty
                        ? '?'
                        : controller.alias.characters.first.toUpperCase(),
                    style: TextStyle(color: scheme.onPrimary, fontSize: 22),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        controller.alias.isEmpty
                            ? 'This device'
                            : controller.alias,
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Device ${controller.shortDeviceId} · port ${controller.port}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                _StatusPill(
                  label: controller.running ? 'Online' : 'Stopped',
                  color: controller.running ? Colors.green : Colors.orange,
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: () => showMyCodeDialog(context),
                  icon: const Icon(Icons.qr_code_2),
                  label: const Text('Show pairing code'),
                ),
                OutlinedButton.icon(
                  onPressed: () => showPairDeviceDialog(context),
                  icon: const Icon(Icons.link),
                  label: const Text('Pair device'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '${controller.discoveryEnabled ? 'Visible on LAN: ${controller.discoveryStatus}' : 'Visible on LAN: off'} · '
              'TLS 1.3 pinned · no internet required',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 9, color: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 12, color: color)),
        ],
      ),
    );
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.text, required this.onDismiss});

  final String text;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: ListTile(
        leading: const Icon(Icons.info_outline),
        title: Text(text),
        trailing: IconButton(
          tooltip: 'Dismiss',
          onPressed: onDismiss,
          icon: const Icon(Icons.close),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.subtitle, this.action});

  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                if (subtitle != null)
                  Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.surfaceContainerHighest
          .withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            Icon(icon, color: Theme.of(context).colorScheme.outline),
            const SizedBox(width: 14),
            Expanded(
              child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactTile extends StatelessWidget {
  const _ContactTile({required this.controller, required this.contact});

  final AppController controller;
  final Contact contact;

  @override
  Widget build(BuildContext context) {
    final online = controller.isOnline(contact.deviceId);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Stack(
          clipBehavior: Clip.none,
          children: [
            CircleAvatar(
              child: Text(
                contact.alias.isEmpty
                    ? '?'
                    : contact.alias.characters.first.toUpperCase(),
              ),
            ),
            Positioned(
              right: -2,
              bottom: -2,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: online ? Colors.green : Colors.grey,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Theme.of(context).cardColor,
                    width: 2,
                  ),
                ),
              ),
            ),
          ],
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(contact.alias, overflow: TextOverflow.ellipsis),
            ),
            if (contact.sasConfirmed) ...[
              const SizedBox(width: 6),
              const Icon(Icons.verified_user, size: 15, color: Colors.green),
            ],
            if (contact.commandsEnabled || contact.commandsIsolated) ...[
              const SizedBox(width: 6),
              Icon(
                contact.commandsIsolated ? Icons.gpp_bad : Icons.terminal,
                size: 15,
                color: contact.commandsIsolated
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.primary,
              ),
            ],
          ],
        ),
        subtitle: Text(
          '${online ? 'Online' : 'Last seen ${relativeTime(contact.lastSeen)}'} · '
          'device ${shortId(contact.deviceId)}',
        ),
        trailing: PopupMenuButton<String>(
          onSelected: (value) async {
            if (value == 'chat') {
              await _openChat(context, controller, contact);
            } else if (value == 'verify') {
              await _showVerify(context, controller, contact);
            } else if (value == 'forget') {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                  title: Text('Forget ${contact.alias}?'),
                  content: const Text(
                    'The pinned key and local chat history for this device will '
                    'be deleted. You will need the pairing code again to reconnect.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialog).pop(false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(dialog).pop(true),
                      child: const Text('Forget'),
                    ),
                  ],
                ),
              );
              if (confirmed == true) {
                await controller.forget(contact.deviceId);
              }
            }
          },
          itemBuilder: (context) => const [
            PopupMenuItem(value: 'chat', child: Text('Open chat')),
            PopupMenuItem(value: 'verify', child: Text('Verify safety code')),
            PopupMenuItem(value: 'forget', child: Text('Forget device')),
          ],
        ),
        onTap: () => _openChat(context, controller, contact),
      ),
    );
  }

  static Future<void> _openChat(
    BuildContext context,
    AppController controller,
    Contact contact,
  ) async {
    await controller.loadMessages(contact.deviceId);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ChatScreen(peerId: contact.deviceId)),
    );
  }

  static Future<void> _showVerify(
    BuildContext context,
    AppController controller,
    Contact contact,
  ) async {
    final sas = pairingSas(controller.deviceId, contact.deviceId);
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Verify ${contact.alias}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Compare this safety code with the other device. It is derived '
              'from both pinned keys and never changes.',
            ),
            const SizedBox(height: 16),
            SelectableText(
              sas,
              style: Theme.of(dialog).textTheme.displaySmall
                  ?.copyWith(letterSpacing: 8, fontWeight: FontWeight.w700),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () async {
              await controller.confirmSas(contact.deviceId);
              if (dialog.mounted) Navigator.of(dialog).pop();
            },
            child: const Text('Mark verified'),
          ),
        ],
      ),
    );
  }
}

class _NearbyTile extends StatelessWidget {
  const _NearbyTile({required this.peer});

  final DiscoveredPeer peer;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      child: ListTile(
        leading: const CircleAvatar(child: Icon(Icons.devices_other)),
        title: Text(peer.alias),
        subtitle: Text(
          peer.trusted
              ? 'Known device · ${peer.host}:${peer.port}'
              : 'Not paired · ${peer.host}:${peer.port}',
        ),
        trailing: FilledButton.tonal(
          onPressed: () => showPairDeviceDialog(context, peer: peer),
          child: Text(peer.trusted ? 'Open' : 'Pair'),
        ),
      ),
    );
  }
}

class _TransferTile extends StatelessWidget {
  const _TransferTile({required this.job, required this.peerAlias});

  final TransferJob job;
  final String peerAlias;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final done = job.status == TransferStatus.completed;
    final failed = job.status == TransferStatus.failed;
    final active =
        job.status == TransferStatus.transferring ||
        job.status == TransferStatus.preparing ||
        job.status == TransferStatus.queued;
    final progress = done ? 1.0 : job.progress;

    IconData icon;
    Color color;
    if (done) {
      icon = Icons.check_circle;
      color = Colors.green;
    } else if (failed) {
      icon = Icons.error;
      color = theme.colorScheme.error;
    } else if (job.direction == TransferDirection.outgoing) {
      icon = Icons.upload;
      color = theme.colorScheme.primary;
    } else {
      icon = Icons.download;
      color = theme.colorScheme.tertiary;
    }

    final title = job.files.length == 1
        ? job.files.first.name
        : '${job.files.length} files';
    final speed = active && job.transferredBytes > 0
        ? '${formatBytes(job.transferredBytes)} of ${formatBytes(job.totalBytes)}'
        : '${formatBytes(job.totalBytes)} · ${job.status.name}';

    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      Text(
                        '${job.direction == TransferDirection.outgoing ? 'To' : 'From'} '
                        '$peerAlias · $speed',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                if (done)
                  TextButton(
                    onPressed: job.files.first.localPath == null
                        ? null
                        : () => _copyPath(context, job.files.first.localPath!),
                    child: const Text('Path'),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                color: color,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
              ),
            ),
            if (failed && job.error != null) ...[
              const SizedBox(height: 6),
              Text(
                job.error!,
                style: theme.textTheme.bodySmall?.copyWith(color: color),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _copyPath(BuildContext context, String path) {
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Saved file'),
        content: SelectableText(path),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}
