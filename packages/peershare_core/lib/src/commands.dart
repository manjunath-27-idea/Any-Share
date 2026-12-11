import 'dart:convert';
import 'dart:io';

import 'file_safety.dart';
import 'transfer.dart' show hashFile;

/// Raised when a command tries to cross the sandbox boundary.
///
/// The caller must treat this as a security event: disable commands for the
/// chat and require an explicit human re-enable. Ordinary mistakes (unknown
/// command, missing file) return a non-zero exit code instead.
class CommandViolation implements Exception {
  CommandViolation(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

class CommandResult {
  CommandResult({
    required this.exitCode,
    required this.output,
    this.isolated = false,
  });

  final int exitCode;
  final String output;
  final bool isolated;
}

/// A tiny, hermetic command interpreter.
///
/// There is no shell and no OS process is ever spawned. Commands operate only
/// on a per-chat directory, use an allow-list of built-ins, and refuse shell
/// metacharacters, absolute paths, `..` escapes, symlinks that leave the root,
/// and files that look executable. That makes "command execution" useful for
/// inspecting/sharing text inside a chat without inheriting the attack surface
/// of a real terminal.
class CommandSandbox {
  CommandSandbox({
    required this.root,
    required this.alias,
  });

  final String root;
  final String alias;

  static const int _maxInput = 512;
  static const int _maxOutput = 32 * 1024;
  static const int _maxRead = 256 * 1024;
  static const int _maxEntries = 200;

  static const Set<String> _allowed = {
    'help',
    'pwd',
    'ls',
    'cat',
    'mkdir',
    'rm',
    'echo',
    'sha256',
    'date',
    'whoami',
  };

  /// Commands that exist only to escape a sandbox. Attempting one is an
  /// immediate isolation event, not a typo.
  static const Set<String> _escapeAttempts = {
    'sh',
    'bash',
    'zsh',
    'fish',
    'cmd',
    'powershell',
    'pwsh',
    'python',
    'python3',
    'node',
    'ruby',
    'perl',
    'php',
    'exec',
    'eval',
    'system',
    'curl',
    'wget',
    'nc',
    'netcat',
    'ssh',
    'scp',
    'chmod',
    'chown',
    'sudo',
  };

  Future<String> _rootPath() async {
    final dir = Directory(root);
    await dir.create(recursive: true);
    final canonical = await dir.resolveSymbolicLinks();
    return _slashes(canonical);
  }

  static String _slashes(String path) => path.replaceAll('\\', '/');

  Future<CommandResult> execute(String input) async {
    final raw = input.trim();
    if (raw.isEmpty) {
      return CommandResult(exitCode: 1, output: 'Empty command.');
    }
    if (raw.length > _maxInput) {
      throw CommandViolation('command exceeds $_maxInput characters');
    }
    if (RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]').hasMatch(raw)) {
      throw CommandViolation('control characters are not allowed');
    }
    // Reject shell syntax outright. There is no shell to interpret it, so this
    // is purely an attempt to smuggle an escape past the allow-list.
    if (RegExp(r'[;&|<>`$]').hasMatch(raw) ||
        raw.contains('\n') ||
        raw.contains('\r')) {
      throw CommandViolation('shell metacharacters are not allowed');
    }

    final tokens = _tokenize(raw);
    if (tokens.isEmpty)
      return CommandResult(exitCode: 1, output: 'Empty command.');
    final name = tokens.first.toLowerCase();
    final args = tokens.sublist(1);

    if (_escapeAttempts.contains(name)) {
      throw CommandViolation('attempted to launch "$name" outside the sandbox');
    }
    if (!_allowed.contains(name)) {
      return CommandResult(
        exitCode: 1,
        output: 'Unknown command "$name". Type "help" for the allow-list.',
      );
    }
    final rootPath = await _rootPath();

    try {
      final output = await switch (name) {
        'help' => _help(),
        'pwd' => '/',
        'ls' => await _ls(rootPath, args),
        'cat' => await _cat(rootPath, args),
        'mkdir' => await _mkdir(rootPath, args),
        'rm' => await _rm(rootPath, args),
        'echo' => args.join(' '),
        'sha256' => await _sha256(rootPath, args),
        'date' => DateTime.now().toUtc().toIso8601String(),
        'whoami' => alias,
        _ => '',
      };
      return CommandResult(exitCode: 0, output: _truncate(output));
    } on CommandViolation {
      rethrow;
    } on FileSystemException catch (error) {
      return CommandResult(
        exitCode: 1,
        output:
            '${error.message}${error.path == null ? '' : ': ${_displayPath(rootPath, error.path!)}'}',
      );
    }
  }

  List<String> _tokenize(String input) {
    final tokens = <String>[];
    final current = StringBuffer();
    String? quote;
    var hasToken = false;
    for (final rune in input.runes) {
      final char = String.fromCharCode(rune);
      if (quote != null) {
        if (char == quote) {
          quote = null;
        } else {
          current.write(char);
        }
        hasToken = true;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
        hasToken = true;
        continue;
      }
      if (char == ' ' || char == '\t') {
        if (hasToken) {
          tokens.add(current.toString());
          current.clear();
          hasToken = false;
        }
        continue;
      }
      current.write(char);
      hasToken = true;
    }
    if (quote != null) throw CommandViolation('unclosed quote');
    if (hasToken) tokens.add(current.toString());
    return tokens;
  }

  Future<String> _resolve(String rootPath, String input,
      {bool mustExist = true}) async {
    final cleaned = input.replaceAll('\\', '/').trim();
    if (cleaned.isEmpty) throw CommandViolation('empty path');
    if (cleaned.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(cleaned) ||
        cleaned.startsWith('~')) {
      throw CommandViolation('absolute paths are not allowed');
    }
    final parts = cleaned.split('/');
    if (parts.any((part) => part == '..')) {
      throw CommandViolation('parent-directory traversal is not allowed');
    }
    final normalized =
        parts.where((part) => part.isNotEmpty && part != '.').join('/');
    if (normalized.isEmpty) {
      throw CommandViolation('empty path');
    }
    if (RegExp(r'[\x00-\x1f<>:"|?*]').hasMatch(normalized)) {
      throw CommandViolation('invalid path characters');
    }
    if (Platform.isWindows) {
      final leaf = normalized.split('/').last;
      if (RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?$',
              caseSensitive: false)
          .hasMatch(leaf)) {
        throw CommandViolation('reserved device names are not allowed');
      }
      if (leaf.endsWith('.') || leaf.endsWith(' ')) {
        throw CommandViolation('trailing dots/spaces are ambiguous on Windows');
      }
    }
    final candidate = '$rootPath/$normalized';
    if (mustExist) {
      final type = await FileSystemEntity.type(candidate, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return candidate;
      }
      final canonical = await _canonical(candidate, type);
      _assertInside(rootPath, canonical);
      return canonical;
    }
    // Validate the parent so a missing leaf cannot hide a traversal.
    final parent = candidate.substring(
        0, candidate.length - normalized.split('/').last.length - 1);
    final parentType = await FileSystemEntity.type(parent, followLinks: false);
    if (parentType != FileSystemEntityType.directory) {
      throw CommandViolation('parent directory does not exist');
    }
    _assertInside(rootPath, await _canonical(parent, parentType));
    return candidate;
  }

  Future<String> _canonical(String path, FileSystemEntityType type) async {
    try {
      if (type == FileSystemEntityType.directory) {
        return _slashes(await Directory(path).resolveSymbolicLinks());
      }
      return _slashes(await File(path).resolveSymbolicLinks());
    } on FileSystemException {
      // A broken symlink has no canonical target; refusing it is safest.
      throw CommandViolation('unresolvable symlink');
    }
  }

  void _assertInside(String rootPath, String candidate) {
    final rootKey = _key(rootPath);
    final candidateKey = _key(candidate);
    if (candidateKey != rootKey && !candidateKey.startsWith('$rootKey/')) {
      throw CommandViolation('path escapes the chat sandbox');
    }
  }

  String _key(String path) =>
      Platform.isWindows ? _slashes(path).toLowerCase() : _slashes(path);

  String _displayPath(String rootPath, String path) {
    final normalized = _slashes(path);
    final rootKey = _key(rootPath);
    if (_key(normalized).startsWith('$rootKey/')) {
      return '/${normalized.substring(rootPath.length + 1)}';
    }
    return normalized;
  }

  String _help() => '''
Safe commands (no shell, no OS processes):
  help                 show this list
  pwd                  print the chat sandbox root
  ls [path]            list files and folders
  cat <file>           print a text file (max 256 KiB)
  mkdir <dir>          create a folder
  rm [-r] <path>       delete a file, or a folder with -r
  echo <text>          print text
  sha256 <file>        print the SHA-256 of a file
  date                 UTC timestamp
  whoami               this device's alias

Everything runs inside this chat's private folder. Executables are refused.''';

  Future<String> _ls(String rootPath, List<String> args) async {
    if (args.length > 1) return 'usage: ls [path]';
    final path = args.isEmpty ? rootPath : await _resolve(rootPath, args.first);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return 'ls: not found';
    if (type != FileSystemEntityType.directory) {
      return _displayPath(rootPath, path);
    }
    final entries = await Directory(path)
        .list(followLinks: false)
        .take(_maxEntries + 1)
        .toList();
    if (entries.isEmpty) return '';
    entries
        .sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    final lines = <String>[];
    for (final entry in entries.take(_maxEntries)) {
      final name = entry.path.replaceAll('\\', '/').split('/').last;
      final entryType =
          await FileSystemEntity.type(entry.path, followLinks: false);
      if (entryType == FileSystemEntityType.directory) {
        lines.add('$name/');
      } else if (entryType == FileSystemEntityType.link) {
        lines.add('$name (link)');
      } else {
        final size = await File(entry.path).length();
        lines.add('$name  ($size B)');
      }
    }
    if (entries.length > _maxEntries) lines.add('… truncated');
    return lines.join('\n');
  }

  Future<String> _cat(String rootPath, List<String> args) async {
    if (args.length != 1) return 'usage: cat <file>';
    final path = await _resolve(rootPath, args.first);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.file) return 'cat: not a file';
    final risky = await riskyFileReason(path);
    if (risky != null) {
      throw CommandViolation('refused to read a risky file: $risky');
    }
    final file = File(path);
    final size = await file.length();
    if (size > _maxRead) return 'cat: file is larger than 256 KiB';
    return utf8.decode(await file.readAsBytes(), allowMalformed: true);
  }

  Future<String> _mkdir(String rootPath, List<String> args) async {
    if (args.length != 1) return 'usage: mkdir <dir>';
    final path = await _resolve(rootPath, args.first, mustExist: false);
    await Directory(path).create(recursive: false);
    return 'created ${_displayPath(rootPath, path)}';
  }

  Future<String> _rm(String rootPath, List<String> args) async {
    var recursive = false;
    final paths = <String>[];
    for (final arg in args) {
      if (arg == '-r' || arg == '-rf' || arg == '--recursive') {
        recursive = true;
      } else {
        paths.add(arg);
      }
    }
    if (paths.length != 1) return 'usage: rm [-r] <path>';
    final path = await _resolve(rootPath, paths.first);
    if (_key(path) == _key(rootPath)) {
      throw CommandViolation('refusing to delete the sandbox root');
    }
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return 'rm: not found';
    if (type == FileSystemEntityType.directory) {
      if (!recursive) return 'rm: is a directory (use -r)';
      await Directory(path).delete(recursive: true);
    } else {
      await File(path).delete();
    }
    return 'removed ${_displayPath(rootPath, path)}';
  }

  Future<String> _sha256(String rootPath, List<String> args) async {
    if (args.length != 1) return 'usage: sha256 <file>';
    final path = await _resolve(rootPath, args.first);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.file) return 'sha256: not a file';
    final risky = await riskyFileReason(path);
    if (risky != null) {
      throw CommandViolation('refused to hash a risky file: $risky');
    }
    return hashFile(path);
  }

  String _truncate(String value) => value.length <= _maxOutput
      ? value
      : '${value.substring(0, _maxOutput)}\n… truncated';
}
