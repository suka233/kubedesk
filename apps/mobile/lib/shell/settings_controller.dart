import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Holds the persisted [AppSettings] and notifies when they change.
class SettingsController extends ChangeNotifier {
  SettingsController(this._client);

  /// Process-wide instance, created at start-up (or by tests).
  static late SettingsController instance;

  final KubeDeskClient _client;
  AppSettings _value = const AppSettings();

  AppSettings get value => _value;

  Future<void> load() async {
    _value = await _client.loadSettings();
    notifyListeners();
  }

  /// Applies [change] and persists the result. The value changes only after
  /// the save succeeded; when it fails the error is thrown and the value stays.
  Future<void> update(AppSettings Function(AppSettings current) change) async {
    final next = change(_value);
    await _client.saveSettings(next);
    _value = next;
    notifyListeners();
  }
}
