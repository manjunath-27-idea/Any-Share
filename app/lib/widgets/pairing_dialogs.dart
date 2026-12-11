import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:peershare_core/peershare_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_controller.dart';
import '../main.dart';
import '../screens/scanner_screen.dart';

/// Shows this device's one-time pairing code, QR payload and SAS instructions.
Future<void> showMyCodeDialog(BuildContext context) async {
  final controller = AppScope.read(context);
  if (controller.core == null) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _MyCodeDialog(controller: controller),
  );
}

class _MyCodeDialog extends StatefulWidget {
  const _MyCodeDialog({required this.controller});

  final AppController controller;

  @override
  State<_MyCodeDialog> createState() => _MyCodeDialogState();
}

class _MyCodeDialogState extends State<_MyCodeDialog> {
  late Future<String> _payload;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _payload = widget.controller.qrPayload();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final code = widget.controller.pairingCode;
      if (code == null || code.isExpired) {
        _refresh();
      } else {
        setState(() {});
      }
    });
  }

  void _refresh() {
    widget.controller.refreshPairingCode();
    setState(() => _payload = widget.controller.qrPayload());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = widget.controller.pairingCode;
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Pair this device'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Have the other device scan this code, or type the six-digit '
                'code below. Codes expire after 60 seconds and only work once.',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 20),
              Center(
                child: FutureBuilder<String>(
                  future: _payload,
                  builder: (context, snapshot) {
                    if (!snapshot.hasData) {
                      return const SizedBox(
                        height: 220,
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    return Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: QrImageView(
                        data: snapshot.data!,
                        size: 220,
                        backgroundColor: Colors.white,
                        eyeStyle: const QrEyeStyle(
                          eyeShape: QrEyeShape.square,
                          color: Colors.black,
                        ),
                        dataModuleStyle: const QrDataModuleStyle(
                          dataModuleShape: QrDataModuleShape.square,
                          color: Colors.black,
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 18),
              Center(
                child: SelectableText(
                  code?.code ?? '------',
                  style: theme.textTheme.displaySmall?.copyWith(
                    letterSpacing: 10,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Center(
                child: Text(
                  code == null
                      ? ''
                      : code.isExpired
                      ? 'Expired — generating a new code'
                      : 'Valid for ${code.secondsRemaining}s',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: _refresh,
                icon: const Icon(Icons.refresh),
                label: const Text('New code'),
              ),
              const Divider(height: 32),
              Text(
                'Port ${widget.controller.port} · Device ${widget.controller.shortDeviceId}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 6),
              Text(
                'Compare the 6-digit safety code shown after pairing with the '
                'other device. If it differs, someone may be intercepting the '
                'connection — forget the contact immediately.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// Dialog for pairing with a discovered device (OTP) or a QR/deep link.
Future<void> showPairDeviceDialog(
  BuildContext screenContext, {
  DiscoveredPeer? peer,
}) async {
  final controller = AppScope.read(screenContext);
  final otp = TextEditingController();
  final host = TextEditingController(text: peer?.host ?? '');
  final port = TextEditingController(text: peer?.port.toString() ?? '53317');
  final link = TextEditingController();
  final formKey = GlobalKey<FormState>();
  var busy = false;
  String? error;

  await showDialog<void>(
    context: screenContext,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) {
        Future<void> submit(Future<PairResult> Function() action) async {
          setState(() {
            busy = true;
            error = null;
          });
          try {
            final result = await action();
            if (!dialogContext.mounted) return;
            Navigator.of(dialogContext).pop();
            if (screenContext.mounted) {
              await showSasDialog(screenContext, result);
            }
          } catch (e) {
            setState(() => error = _describe(e));
          } finally {
            if (dialogContext.mounted) setState(() => busy = false);
          }
        }

        Future<void> scan() async {
          final raw = await Navigator.of(context).push<String>(
            MaterialPageRoute(builder: (_) => const ScannerScreen()),
          );
          if (raw == null || !context.mounted) return;
          link.text = raw;
        }

        return AlertDialog(
          title: Text(
            peer == null ? 'Pair a device' : 'Pair with ${peer.alias}',
          ),
          content: SizedBox(
            width: 380,
            child: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (peer != null) ...[
                      Text(
                        'Ask the other device to open "My code" and type the '
                        'six-digit code below. Addresses are pre-filled from '
                        'discovery.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextFormField(
                      controller: host,
                      decoration: const InputDecoration(
                        labelText: 'Address',
                        hintText: '192.168.1.42',
                        prefixIcon: Icon(Icons.lan_outlined),
                      ),
                      validator: (value) =>
                          (value == null || value.trim().isEmpty)
                          ? 'Required'
                          : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: port,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        labelText: 'Port',
                        prefixIcon: Icon(Icons.settings_ethernet),
                      ),
                      validator: (value) {
                        final parsed = int.tryParse(value ?? '');
                        if (parsed == null || parsed < 1 || parsed > 65535) {
                          return 'Invalid port';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: otp,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      decoration: const InputDecoration(
                        labelText: 'Pairing code',
                        hintText: '123456',
                        prefixIcon: Icon(Icons.pin_outlined),
                      ),
                      validator: (value) =>
                          RegExp(r'^\d{6}$').hasMatch(value ?? '')
                          ? null
                          : 'Six digits',
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: busy
                                ? null
                                : () {
                                    if (!(formKey.currentState?.validate() ??
                                        false)) {
                                      return;
                                    }
                                    submit(
                                      () => controller.pair(
                                        host: host.text,
                                        port: int.parse(port.text),
                                        otp: otp.text,
                                        expectedDeviceId: peer?.deviceId,
                                      ),
                                    );
                                  },
                            icon: busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.link),
                            label: const Text('Pair'),
                          ),
                        ),
                        if (_canScan) ...[
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            onPressed: busy ? null : scan,
                            icon: const Icon(Icons.qr_code_scanner),
                            label: const Text('Scan'),
                          ),
                        ],
                      ],
                    ),
                    const Divider(height: 32),
                    TextFormField(
                      controller: link,
                      decoration: const InputDecoration(
                        labelText: 'Or paste a peershare:// link',
                        prefixIcon: Icon(Icons.qr_code_2),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: busy
                          ? null
                          : () => submit(
                              () => controller.pairFromLink(link.text),
                            ),
                      icon: const Icon(Icons.arrow_forward),
                      label: const Text('Pair from link'),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    ),
  );
}

bool get _canScan => Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

Future<void> showSasDialog(BuildContext context, PairResult result) async {
  final controller = AppScope.read(context);
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Compare safety codes'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Read this code aloud and confirm it matches the other device. '
              'It protects against a man-in-the-middle during pairing.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 18),
            SelectableText(
              result.sas,
              style: Theme.of(context).textTheme.displayMedium
                  ?.copyWith(letterSpacing: 12, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            Text(
              result.contact.alias,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('Codes differ — forget'),
        ),
        FilledButton(
          onPressed: () async {
            await controller.confirmSas(result.contact.deviceId);
            if (dialogContext.mounted) Navigator.of(dialogContext).pop();
          },
          child: const Text('They match'),
        ),
      ],
    ),
  );
}

Future<void> showManualAddDialog(BuildContext context) async {
  final controller = AppScope.read(context);
  final host = TextEditingController();
  final port = TextEditingController(text: '53317');
  var busy = false;
  String? error;

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Add by address'),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Use this when multicast discovery is blocked by the network. '
                'The device must be on the same LAN.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              TextField(
                controller: host,
                decoration: const InputDecoration(
                  labelText: 'Address',
                  hintText: '192.168.1.42',
                  prefixIcon: Icon(Icons.lan_outlined),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: port,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Port',
                  prefixIcon: Icon(Icons.settings_ethernet),
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 10),
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    final parsed = int.tryParse(port.text);
                    if (host.text.trim().isEmpty || parsed == null) {
                      setState(() => error = 'Enter an address and port');
                      return;
                    }
                    setState(() {
                      busy = true;
                      error = null;
                    });
                    try {
                      await controller.addManualPeer(host.text, parsed);
                      if (dialogContext.mounted) {
                        Navigator.of(dialogContext).pop();
                      }
                    } catch (e) {
                      setState(() => error = _describe(e));
                    } finally {
                      setState(() => busy = false);
                    }
                  },
            child: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Add'),
          ),
        ],
      ),
    ),
  );
}

String _describe(Object error) {
  if (error is ApiException) return error.message;
  if (error is FormatException) return error.message;
  if (error is SocketException) {
    return 'Could not reach that device: ${error.message}';
  }
  return error.toString();
}
