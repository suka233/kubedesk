import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../kd_bridge.dart';
import 'native_assistance.dart' show nativeAppViewDisplay;
import 'native_features.dart';

/// What the other computer says about showing one application, and the calls
/// that ask for it, over the session's JSON feature channel.
class NativeAppView {
  NativeAppView(this._call);

  final FeatureCall _call;
  final _changes = StreamController<AppViewState>.broadcast();
  AppViewState _state = const AppViewState();

  AppViewState get state => _state;
  Stream<AppViewState> get changes => _changes.stream;

  /// Takes the `app_view` event: the whole state each time.
  void receive(String text) {
    final value = jsonDecode(text) as Map<String, dynamic>;
    _set(
      AppViewState(
        supported: value['supported'] as bool? ?? false,
        windowsSupported: value['windows_supported'] as bool? ?? false,
        windowChoiceSupported: value['window_choice_supported'] == true,
        windowCatalogs: Map.unmodifiable({
          for (final entry
              in (value['window_catalogs'] as Map<String, dynamic>? ?? const {}).entries)
            int.parse(entry.key): _windowCatalog(entry.value as Map<String, dynamic>),
        }),
        quitApplicationSupported: value['quit_application_supported'] == true,
        multiSupported: value['multi_supported'] as bool? ?? false,
        views: Map.unmodifiable({
          for (final entry in (value['views'] as Map<String, dynamic>? ?? const {}).entries)
            int.parse(entry.key): _instance(entry.value as Map<String, dynamic>),
        }),
        available: value['available'] as bool? ?? false,
        display: nativeAppViewDisplay(value['display']),
        unavailableCode: value['unavailable_code'] as String?,
        failureCode: value['failure_code'] as String?,
        occupantParticipantId: value['occupant_participant_id'] as int?,
        takenOverByParticipantId: value['taken_over_by_participant_id'] as int?,
        endReason: _endReason(value['end_reason']),
        keyMapping: _keyMapping(value['key_mapping']),
        notice: _notice(value['notice']),
      ),
    );
  }

  /// Back to nothing: the session reconnected or ended.
  void reset() {
    if (_state.supported || _state.display != null) _set(const AppViewState());
  }

  void _set(AppViewState next) {
    _state = next;
    if (!_changes.isClosed) _changes.add(next);
  }

  static AppViewInstanceState _instance(Map<String, dynamic> value) => AppViewInstanceState(
    display: nativeAppViewDisplay(value['display']),
    failureCode: value['failure_code'] as String?,
    endReason: _endReason(value['end_reason']),
    takenOverByParticipantId: value['taken_over_by_participant_id'] as int?,
    keyMapping: _keyMapping(value['key_mapping']),
  );

  static AppViewEndReason? _endReason(Object? value) => switch (value) {
    'requested' => AppViewEndReason.requested,
    'taken_over' => AppViewEndReason.takenOver,
    'app_exited' => AppViewEndReason.appExited,
    'host_ended' => AppViewEndReason.hostEnded,
    'disconnected' => AppViewEndReason.disconnected,
    'failed' => AppViewEndReason.failed,
    _ => null,
  };

  static AppViewKeyMapping? _keyMapping(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    return AppViewKeyMapping(
      applies: value['applies'] as bool? ?? false,
      enabled: value['enabled'] as bool? ?? false,
      defaultEnabled: value['default'] as bool? ?? false,
    );
  }

  static AppViewNotice? _notice(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final kind = switch (value['kind']) {
      'input_blocked' => AppViewNoticeKind.inputBlocked,
      'foreground_changed' => AppViewNoticeKind.foregroundChanged,
      'system_window' => AppViewNoticeKind.systemWindow,
      _ => null,
    };
    final seq = value['seq'];
    if (kind == null || seq is! int) return null;
    return AppViewNotice(
      kind: kind,
      appViewId: value['app_view_id'] as int? ?? 0,
      seq: seq,
      appName: value['app_name'] as String?,
      owner: value['owner'] as String?,
    );
  }

  static Map<String, Object?> _size(MatchWindowSize size) => {
    'width': size.width,
    'height': size.height,
    'hi_dpi': size.hiDpi,
    'max_width': size.maxWidth,
    'max_height': size.maxHeight,
  };

  Future<List<WorkspaceApp>> listApps() async {
    final reply = await _call({'kind': 'list_app_view_apps'}) as Map<String, dynamic>;
    return [
      for (final app in (reply['apps'] as List<dynamic>).cast<Map<String, dynamic>>())
        WorkspaceApp(
          id: app['id'] as int,
          name: app['name'] as String,
          running: app['running'] as bool? ?? false,
          launchable: app['launchable'] as bool? ?? false,
          identifier: app['identifier'] as String?,
          iconPng: switch (app['icon_png']) {
            final String icon when icon.isNotEmpty => Uint8List.fromList(base64Decode(icon)),
            _ => null,
          },
        ),
    ];
  }

  static AppViewWindowCatalog _windowCatalog(Map<String, dynamic> value) => AppViewWindowCatalog(
    canOpenNewWindow: value['can_open_new_window'] == true,
    windows: List.unmodifiable([
      for (final entry in (value['windows'] as List<dynamic>).cast<Map<String, dynamic>>())
        AppViewWindowChoice(
          windowId: entry['window_id'] as int,
          title: entry['title'] as String,
          frontmost: entry['frontmost'] == true,
          thumbnailPng: switch (entry['thumbnail_png']) {
            final String png when png.isNotEmpty => base64Decode(png),
            _ => null,
          },
        ),
    ]),
  );

  static Map<String, Object> _selection(AppViewWindowSelection selection) => {
    if (selection.newWindow) 'new_window': true else 'window_ids': selection.windowIds,
  };

  Future<AppViewWindowCatalog> listChoices(int appId) async => _windowCatalog(
    await _call({'kind': 'list_app_view_choices', 'app_id': appId}) as Map<String, dynamic>,
  );

  Future<void> openWindows(int appViewId, AppViewWindowSelection selection) async {
    await _call({
      'kind': 'open_app_view_windows',
      'app_view_id': appViewId,
      'window_selection': _selection(selection),
    });
  }

  Future<AppViewDisplay> start(
    String kind,
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
    AppViewWindowSelection? selection,
  }) async => nativeAppViewDisplay(
    await _call({
      'kind': kind,
      'app_id': appId,
      'size': _size(size),
      if (seamless) 'seamless': true,
      if (selection != null) 'window_selection': _selection(selection),
    }),
  )!;

  Future<AppViewDisplay> resize(MatchWindowSize size, {int? appViewId}) async =>
      nativeAppViewDisplay(
        await _call({'kind': 'resize_app_view', 'size': _size(size), 'app_view_id': ?appViewId}),
      )!;

  Future<void> end({int? appViewId}) async {
    await _call({'kind': 'end_app_view', 'app_view_id': ?appViewId});
  }

  Future<void> focus(int? displayId) async {
    await _call({'kind': 'focus_app_view_display', 'display_id': displayId});
  }

  Future<AppViewKeyMapping?> setKeyMapping(bool enabled, {int? appViewId}) async {
    final reply = await _call({
      'kind': 'set_app_view_key_mapping',
      'enabled': enabled,
      'app_view_id': ?appViewId,
    });
    if (reply is! Map<String, dynamic>) return null;
    return AppViewKeyMapping(
      applies: reply['applies'] as bool? ?? _state.forView(appViewId).keyMapping?.applies ?? true,
      enabled: reply['enabled'] as bool? ?? enabled,
      defaultEnabled: reply['default'] as bool? ?? false,
    );
  }

  Future<void> dispose() => _changes.close();
}
