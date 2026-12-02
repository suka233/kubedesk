/// Formats a byte count such as `1.4 MB`: steps of 1024, three significant
/// digits (two decimals under 10, one under 100, none from 100 on).
String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  String text() {
    if (i == 0) return v.toStringAsFixed(0);
    var s = v.toStringAsFixed(v >= 100 ? 0 : (v >= 10 ? 1 : 2));
    // Rounding can reach the next band (9.999 is "10.00"): show it with the
    // digits of that band.
    final r = double.parse(s);
    if (r >= 100 && v < 100) s = v.toStringAsFixed(0);
    if (r >= 10 && v < 10) s = v.toStringAsFixed(1);
    return s;
  }

  // Rounding can also reach the next unit (1023.9 KB is "1024 KB").
  while (i < units.length - 1 && (v >= 1024 || double.parse(text()) >= 1024)) {
    v /= 1024;
    i++;
  }
  return '${text()} ${units[i]}';
}

/// Formats a transfer rate such as `3.2 MB/s`.
String formatRate(int bytesPerSecond) => '${formatBytes(bytesPerSecond)}/s';

/// Groups an identifier for display: `123456789` becomes `123 456 789`.
String groupDigits(String id) {
  if (!RegExp(r'^\d+$').hasMatch(id)) return id;
  final out = StringBuffer();
  for (var i = 0; i < id.length; i++) {
    if (i > 0 && (id.length - i) % 3 == 0) out.write(' ');
    out.write(id[i]);
  }
  return out.toString();
}
