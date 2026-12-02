import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../shell/settings_controller.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';

/// Saves a change of the app settings. A change that the settings lock covers
/// asks for the PIN first. False when the user cancelled that; a failure is
/// thrown after the controller was re-read, because it shows a new value before
/// the core has accepted it.
Future<bool> writeSettings(
  BuildContext context,
  AppSettings Function(AppSettings current) change,
) async {
  final settings = SettingsController.instance;
  final guarded = protectedSettingsChanged(settings.value, change(settings.value));
  try {
    if (!guarded) {
      await settings.update(change);
      return true;
    }
    return await runUnlocked(context, () => settings.update(change));
  } on KdError {
    await settings.load();
    rethrow;
  }
}

/// [writeSettings] for switches and choices: a failure becomes a short message.
Future<void> writeSettingsQuietly(
  BuildContext context,
  AppSettings Function(AppSettings current) change,
) async {
  try {
    await writeSettings(context, change);
  } on KdError catch (e) {
    if (context.mounted) showSettingsError(context, e);
  }
}
