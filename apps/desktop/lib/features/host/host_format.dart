import 'package:intl/intl.dart';

/// `mm:ss`, or `h:mm:ss` from one hour on. Negative durations show as zero.
String formatElapsed(Duration d) {
  final s = d.isNegative ? 0 : d.inSeconds;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// Wall-clock time of day, `14:05`.
String formatClock(DateTime time) => DateFormat('HH:mm').format(time);
