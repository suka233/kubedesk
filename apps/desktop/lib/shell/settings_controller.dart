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

  Future<void> load({AppSettings? initial}) async {
    final previous = _value;
    final loaded = initial ?? await _client.loadSettings();
    if (identical(previous, _value)) {
      _value = loaded;
      notifyListeners();
    }
  }

  /// Applies [change] and persists the result.
  Future<void> update(AppSettings Function(AppSettings current) change) async {
    final next = change(_value);
    await _client.saveSettings(next);
    _value = next;
    notifyListeners();
  }
}
