import 'dart:io';

/// Runs a command without a shell. Tests can replace it to inspect the arguments.
Future<ProcessResult> Function(String executable, List<String> arguments) desktopProcess =
    Process.run;
