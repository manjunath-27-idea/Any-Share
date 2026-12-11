import 'dart:io';
import 'dart:typed_data';

/// Conservative file-risk classifier used by the quarantine and command layers.
///
/// This is deliberately *not* an antivirus. It marks formats that can execute
/// code on a normal desktop or mobile device so PeerShare can keep them out of
/// the sandbox and out of any automatic "open" path. Unknown formats are
/// treated as data, never as executables.
const Set<String> riskyExtensions = {
  'exe',
  'dll',
  'sys',
  'scr',
  'com',
  'cpl',
  'msi',
  'msp',
  'msix',
  'appx',
  'bat',
  'cmd',
  'ps1',
  'psd1',
  'psm1',
  'vbs',
  'vbe',
  'js',
  'jse',
  'wsf',
  'wsh',
  'hta',
  'lnk',
  'chm',
  'jar',
  'apk',
  'aab',
  'app',
  'dmg',
  'pkg',
  'deb',
  'rpm',
  'sh',
  'bash',
  'zsh',
  'fish',
  'py',
  'pl',
  'rb',
  'php',
  'docm',
  'xlsm',
  'pptm',
  'xlam',
  'dotm',
  'potm',
};

/// Reasons a file is considered risky, or `null` when it looks like data.
///
/// Extension checks alone are not enough: an attacker can rename a PE file to
/// `.txt`. The first bytes are inspected for executable magic numbers too.
Future<String?> riskyFileReason(String path, {String? name}) async {
  final leaf = name ?? path.replaceAll('\\', '/').split('/').last;
  final dot = leaf.lastIndexOf('.');
  final ext = dot <= 0 ? '' : leaf.substring(dot + 1).toLowerCase();
  if (riskyExtensions.contains(ext)) {
    return 'executable or script extension (.$ext)';
  }
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    final handle = await file.open();
    Uint8List head;
    try {
      head = await handle.read(8);
    } finally {
      await handle.close();
    }
    if (head.isEmpty) return null;
    if (head.length >= 2 && head[0] == 0x4d && head[1] == 0x5a) {
      return 'Windows executable header (MZ)';
    }
    if (head.length >= 4 &&
        head[0] == 0x7f &&
        head[1] == 0x45 &&
        head[2] == 0x4c &&
        head[3] == 0x46) {
      return 'ELF executable header';
    }
    if (head.length >= 4) {
      final magic =
          (head[0] << 24) | (head[1] << 16) | (head[2] << 8) | head[3];
      if (magic == 0xfeedface ||
          magic == 0xfeedfacf ||
          magic == 0xcefaedfe ||
          magic == 0xcffaedfe) {
        return 'Mach-O executable header';
      }
      if (magic == 0xcafebabe) return 'universal binary header';
    }
    if (head.length >= 2 && head[0] == 0x23 && head[1] == 0x21) {
      return 'script interpreter header (#!)';
    }
  } catch (_) {
    // Unreadable files are not executable by definition here; callers still
    // refuse to run them because the command layer never spawns processes.
  }
  return null;
}

/// Extension-only variant for paths that do not exist yet.
bool riskyFileName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  return riskyExtensions.contains(name.substring(dot + 1).toLowerCase());
}
