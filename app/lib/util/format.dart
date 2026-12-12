String formatBytes(num bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 10 ? 0 : 1)} ${units[unit]}';
}

String formatDuration(Duration duration) {
  if (duration.inSeconds < 60) return '${duration.inSeconds}s';
  if (duration.inMinutes < 60) return '${duration.inMinutes}m';
  return '${duration.inHours}h ${duration.inMinutes % 60}m';
}

String relativeTime(int? milliseconds) {
  if (milliseconds == null || milliseconds == 0) return 'never';
  final delta = DateTime.now().millisecondsSinceEpoch - milliseconds;
  if (delta < 0) return 'just now';
  final duration = Duration(milliseconds: delta);
  if (duration.inSeconds < 45) return 'just now';
  if (duration.inMinutes < 60) return '${duration.inMinutes}m ago';
  if (duration.inHours < 24) return '${duration.inHours}h ago';
  return '${duration.inDays}d ago';
}
