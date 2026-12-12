import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:peershare_core/peershare_core.dart';

import '../app_controller.dart';
import '../main.dart';
import '../util/format.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.peerId});

  final String peerId;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _text = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _focus = FocusNode();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    AppScope.read(context).loadMessages(widget.peerId);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _scrollToBottom({bool animate = true}) {
    if (!_scroll.hasClients) return;
    final target = _scroll.position.maxScrollExtent;
    if (animate) {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  Future<void> _send(AppController controller) async {
    final value = _text.text.trimRight();
    if (value.trim().isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      _text.clear();
      await controller.sendText(widget.peerId, value);
      _scrollToBottom();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not send: $error')));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _attach(AppController controller) async {
    try {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Files',
            extensions: [
              'png',
              'jpg',
              'jpeg',
              'gif',
              'webp',
              'pdf',
              'txt',
              'md',
              'zip',
              'doc',
              'docx',
              'xls',
              'xlsx',
              'ppt',
              'pptx',
              'mp3',
              'mp4',
              'mov',
              'mkv',
              'apk',
              'json',
              'csv',
            ],
          ),
        ],
      );
      if (files.isEmpty) return;
      final paths = files.map((file) => file.path).toList();
      await controller.sendFiles(widget.peerId, paths);
      _scrollToBottom();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Attachment failed: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context);
    final contact = controller.contact(widget.peerId);
    final alias = contact?.alias ?? 'Device';
    final online = controller.isOnline(widget.peerId);
    final messages = controller.messagesFor(widget.peerId);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            CircleAvatar(
              radius: 17,
              child: Text(
                alias.isEmpty ? '?' : alias.characters.first.toUpperCase(),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(alias, overflow: TextOverflow.ellipsis),
                  Text(
                    online
                        ? 'Online · pinned TLS'
                        : contact == null
                        ? 'Unknown device'
                        : 'Offline · messages will queue',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (contact != null && !contact.sasConfirmed)
            IconButton(
              tooltip: 'Verify safety code',
              onPressed: () => _verify(context, controller, contact),
              icon: const Icon(Icons.verified_user_outlined),
            ),
          IconButton(
            tooltip: contact?.commandsEnabled == true
                ? 'Command execution is ON for this chat'
                : 'Command execution settings',
            onPressed: contact == null
                ? null
                : () => _configureCommands(context, controller, contact),
            color: contact?.commandsIsolated == true
                ? Theme.of(context).colorScheme.error
                : contact?.commandsEnabled == true
                ? Theme.of(context).colorScheme.primary
                : null,
            icon: Icon(
              contact?.commandsIsolated == true
                  ? Icons.gpp_bad_outlined
                  : Icons.terminal,
            ),
          ),
          IconButton(
            tooltip: 'Copy device id',
            onPressed: () {
              Clipboard.setData(ClipboardData(text: widget.peerId));
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('Device id copied')));
            },
            icon: const Icon(Icons.fingerprint),
          ),
        ],
      ),
      body: Column(
        children: [
          if (contact != null &&
              (contact.commandsEnabled || contact.commandsIsolated))
            _CommandBanner(
              contact: contact,
              onConfigure: () =>
                  _configureCommands(context, controller, contact),
            ),
          Expanded(
            child: messages.isEmpty
                ? _EmptyChat(alias: alias)
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final message = messages[index];
                      final previous = index == 0 ? null : messages[index - 1];
                      final showDay =
                          previous == null ||
                          !_sameDay(previous.createdAt, message.createdAt);
                      return Column(
                        children: [
                          if (showDay)
                            _DayDivider(milliseconds: message.createdAt),
                          _MessageBubble(
                            message: message,
                            quarantined: controller
                                .transferFileFor(message.attachment)
                                ?.quarantined,
                            onOpenPath: (path) => _showPath(context, path),
                          ),
                        ],
                      );
                    },
                  ),
          ),
          _Composer(
            controller: _text,
            focusNode: _focus,
            sending: _sending,
            commandsEnabled: contact?.commandsEnabled ?? false,
            onSend: () => _send(controller),
            onAttach: () => _attach(controller),
          ),
        ],
      ),
    );
  }

  Future<void> _configureCommands(
    BuildContext context,
    AppController controller,
    Contact contact,
  ) async {
    final enabled = contact.commandsEnabled;
    var acknowledged = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, setDialogState) => AlertDialog(
          title: Text(
            enabled
                ? 'Turn off command execution?'
                : 'Let ${contact.alias} run commands here?',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (contact.commandsIsolated) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(dialog).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Commands were isolated after a policy violation: '
                      '${contact.commandsIsolationReason ?? 'unknown reason'}. '
                      'They stay blocked until you re-enable them here.',
                      style: TextStyle(
                        color: Theme.of(dialog).colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (enabled)
                  const Text(
                    'The other device will no longer be able to run commands '
                    'in this chat. Normal messages and file transfer continue '
                    'to work.',
                  )
                else ...[
                  Text(
                    'This lets ${contact.alias} send /run commands that execute '
                    'inside a private per-chat sandbox on THIS device. It is '
                    'off by default and is not enabled by pairing.',
                  ),
                  const SizedBox(height: 10),
                  const Text('• No shell and no OS processes are started.'),
                  const Text(
                    '• Fixed allow-list: ls, cat, mkdir, rm, sha256, '
                    'echo, date, pwd, whoami, help.',
                  ),
                  const Text(
                    '• Absolute paths, .. traversal, symlink escapes, '
                    'shell syntax and executables are refused.',
                  ),
                  const Text(
                    '• Any violation immediately disables commands '
                    'and isolates the chat until you review it.',
                  ),
                  const SizedBox(height: 12),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: acknowledged,
                    onChanged: (value) =>
                        setDialogState(() => acknowledged = value ?? false),
                    title: const Text(
                      'I understand this gives this contact a way to run '
                      'allow-listed commands on this device.',
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: enabled || acknowledged
                  ? () => Navigator.of(dialog).pop(true)
                  : null,
              style: enabled
                  ? null
                  : FilledButton.styleFrom(
                      backgroundColor: Theme.of(dialog).colorScheme.error,
                      foregroundColor: Theme.of(dialog).colorScheme.onError,
                    ),
              child: Text(enabled ? 'Disable' : 'Enable for this chat'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await controller.setCommandsEnabled(
      contact.deviceId,
      !enabled,
      acknowledgeRisk: !enabled,
    );
  }

  Future<void> _verify(
    BuildContext context,
    AppController controller,
    Contact contact,
  ) async {
    final sas = pairingSas(controller.deviceId, contact.deviceId);
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Verify $alias'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Confirm this code matches the other device.'),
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
            child: const Text('Matches'),
          ),
        ],
      ),
    );
  }

  String get alias =>
      AppScope.read(context).contact(widget.peerId)?.alias ?? 'Device';

  static bool _sameDay(int a, int b) {
    final first = DateTime.fromMillisecondsSinceEpoch(a);
    final second = DateTime.fromMillisecondsSinceEpoch(b);
    return first.year == second.year &&
        first.month == second.month &&
        first.day == second.day;
  }

  void _showPath(BuildContext context, String path) {
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Attachment'),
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

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.sending,
    required this.commandsEnabled,
    required this.onSend,
    required this.onAttach,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sending;
  final bool commandsEnabled;
  final VoidCallback onSend;
  final VoidCallback onAttach;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          border: Border(
            top: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              tooltip: 'Attach file',
              onPressed: onAttach,
              icon: const Icon(Icons.attach_file),
            ),
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                minLines: 1,
                maxLines: 6,
                textCapitalization: TextCapitalization.sentences,
                keyboardType: TextInputType.multiline,
                decoration: InputDecoration(
                  hintText: commandsEnabled
                      ? 'Message… or /run help for the safe command list'
                      : 'Message, emoji or paste text…',
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest.withValues(
                    alpha: 0.6,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none,
                  ),
                  isDense: true,
                ),
                onSubmitted: (_) => onSend(),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: sending ? null : onSend,
              style: FilledButton.styleFrom(
                shape: const CircleBorder(),
                padding: const EdgeInsets.all(14),
              ),
              child: sending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send),
            ),
          ],
        ),
      ),
    );
  }
}

class _CommandBanner extends StatelessWidget {
  const _CommandBanner({required this.contact, required this.onConfigure});

  final Contact contact;
  final VoidCallback onConfigure;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isolated = contact.commandsIsolated;
    final background = isolated
        ? scheme.errorContainer
        : scheme.primaryContainer;
    final foreground = isolated
        ? scheme.onErrorContainer
        : scheme.onPrimaryContainer;
    return Material(
      color: background,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        child: Row(
          children: [
            Icon(
              isolated ? Icons.gpp_bad_outlined : Icons.terminal,
              size: 20,
              color: foreground,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isolated
                    ? 'Command execution is isolated: '
                          '${contact.commandsIsolationReason ?? 'policy violation'}'
                    : 'Command execution is ON for this chat. Sandboxed /run only.',
                style: TextStyle(color: foreground, fontSize: 12.5),
              ),
            ),
            TextButton(
              onPressed: onConfigure,
              child: Text(isolated ? 'Review' : 'Turn off'),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.quarantined,
    required this.onOpenPath,
  });

  final Message message;
  final bool? quarantined;
  final ValueChanged<String> onOpenPath;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mine = message.isOutgoing;
    final bubbleColor = mine
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(16),
      topRight: const Radius.circular(16),
      bottomLeft: Radius.circular(mine ? 16 : 4),
      bottomRight: Radius.circular(mine ? 4 : 16),
    );

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        decoration: BoxDecoration(color: bubbleColor, borderRadius: radius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (message.text.trim().isNotEmpty)
              SelectableText(
                message.text,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.35),
              ),
            if (message.attachment != null) ...[
              const SizedBox(height: 6),
              _AttachmentView(
                attachment: message.attachment!,
                quarantined: quarantined == true,
                onOpenPath: onOpenPath,
              ),
            ],
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _time(message.createdAt),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (mine) ...[
                  const SizedBox(width: 6),
                  _StatusIcon(status: message.status),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _time(int ms) {
    final date = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = date.hour.toString().padLeft(2, '0');
    final m = date.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.status});

  final MessageStatus status;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    switch (status) {
      case MessageStatus.queued:
      case MessageStatus.sending:
        return Icon(Icons.schedule, size: 13, color: color);
      case MessageStatus.sent:
        return Icon(Icons.check, size: 15, color: color);
      case MessageStatus.delivered:
        return const Icon(Icons.done_all, size: 15, color: Colors.green);
      case MessageStatus.failed:
        return Icon(
          Icons.error_outline,
          size: 15,
          color: Theme.of(context).colorScheme.error,
        );
    }
  }
}

class _AttachmentView extends StatelessWidget {
  const _AttachmentView({
    required this.attachment,
    required this.quarantined,
    required this.onOpenPath,
  });

  final Attachment attachment;
  final bool quarantined;
  final ValueChanged<String> onOpenPath;

  @override
  Widget build(BuildContext context) {
    final path = attachment.localPath;
    final isImage =
        !quarantined && path != null && _imageName(attachment.fileName);
    if (isImage && File(path).existsSync()) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 260),
          child: Image.file(File(path), fit: BoxFit.cover),
        ),
      );
    }
    final theme = Theme.of(context);
    return InkWell(
      onTap: path == null ? null : () => onOpenPath(path),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              quarantined
                  ? Icons.gpp_bad_outlined
                  : Icons.insert_drive_file_outlined,
              color: quarantined ? Theme.of(context).colorScheme.error : null,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    attachment.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    quarantined
                        ? '${formatBytes(attachment.size)} · quarantined, do not run'
                        : '${formatBytes(attachment.size)} · '
                              '${path == null ? 'transferring…' : 'saved'}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: quarantined ? theme.colorScheme.error : null,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static bool _imageName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif');
  }
}

class _DayDivider extends StatelessWidget {
  const _DayDivider({required this.milliseconds});

  final int milliseconds;

  @override
  Widget build(BuildContext context) {
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    final today = DateTime.now();
    final yesterday = today.subtract(const Duration(days: 1));
    var label = '${date.day}/${date.month}/${date.year}';
    if (date.year == today.year &&
        date.month == today.month &&
        date.day == today.day) {
      label = 'Today';
    } else if (date.year == yesterday.year &&
        date.month == yesterday.month &&
        date.day == yesterday.day) {
      label = 'Yesterday';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: Theme.of(context).colorScheme.outline),
      ),
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.alias});

  final String alias;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_outline,
              size: 48,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              'End-to-end LAN chat with $alias',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Messages and files travel directly over pinned TLS and never '
              'touch a server. Multiline text, emoji, images, GIFs and any '
              'file type are supported.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}
