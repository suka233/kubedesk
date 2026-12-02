/// How the user answered a sign-in request.
enum LoginOutcome { approved, rejected }

/// A countdown as `m:ss`; a time already past reads `0:00`.
String formatRemaining(Duration d) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  final m = total ~/ 60;
  final s = (total % 60).toString().padLeft(2, '0');
  return '$m:$s';
}
