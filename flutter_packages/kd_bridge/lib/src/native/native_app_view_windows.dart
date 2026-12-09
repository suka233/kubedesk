import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../kd_bridge.dart';
import 'native_features.dart';

/// The windows of the remote application one by one, and the input that goes to
/// them, over the session's JSON feature channel.
class NativeAppViewWindows {
  NativeAppViewWindows(this._call);

  final FeatureCall _call;
  final _changes = StreamController<AppViewWindows?>.broadcast();
  final _drags = StreamController<AppViewDrag>.broadcast();
  AppViewWindows? _current;
  Uint8List? _icon;

  AppViewWindows? get current => _current;
  Stream<AppViewWindows?> get changes => _changes.stream;
  Stream<AppViewDrag> get drags => _drags.stream;

  /// Takes the `app_view_windows` event: the whole list each time, `null` when the
  /// application ended. The icon comes with the first list only; it is kept.
  void receive(String text) {
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic>) {
      reset();
      return;
    }
    final icon = value['icon_png'];
    if (icon is String) _icon = icon.isEmpty ? null : Uint8List.fromList(base64Decode(icon));
    final windows = [
      for (final window in (value['windows'] as List<dynamic>? ?? const []))
        AppViewWindow.fromJson((window as Map).cast<String, dynamic>()),
    ];
    _set(
      AppViewWindows(
        displayId: value['display_id'] as int? ?? 0,
        windows: windows,
        subscribedDisplayIds: [
          for (final id in (value['subscribed_display_ids'] as List<dynamic>? ?? const []))
            id as int,
        ],
        iconPng: _icon,
      ),
    );
  }

  /// Takes the `app_view_drag` event.
  void receiveDrag(String text) {
    final value = jsonDecode(text) as Map<String, dynamic>;
    final phase = AppViewDragPhase.fromWire(value['phase']);
    if (phase == null || _drags.isClosed) return;
    _drags.add(
      AppViewDrag(
        windowId: value['window_id'] as int,
        streamId: value['stream_id'] as int,
        phase: phase,
        dxPoints: (value['dx_points'] as num?)?.toDouble() ?? 0,
        dyPoints: (value['dy_points'] as num?)?.toDouble() ?? 0,
      ),
    );
  }

  /// No application any more: it ended, or the session reconnected.
  void reset() {
    _icon = null;
    if (_current != null) {
      _current = null;
      if (!_changes.isClosed) _changes.add(null);
    }
  }

  void _set(AppViewWindows next) {
    _current = next;
    if (!_changes.isClosed) _changes.add(next);
  }

  Future<AppViewWindow?> operate(
    int windowId,
    AppViewWindowAction action, {
    int? widthPx,
    int? heightPx,
  }) async {
    final reply = await _call({
      'kind': 'app_view_window_operation',
      'window_id': windowId,
      'action': action.name,
      'width_px': ?widthPx,
      'height_px': ?heightPx,
    });
    return reply is Map<String, dynamic> ? AppViewWindow.fromJson(reply) : null;
  }

  Future<void> reportVisibility(int windowId, int streamId, bool visible) async {
    await _call({
      'kind': 'report_app_view_window_visibility',
      'window_id': windowId,
      'stream_id': streamId,
      'visible': visible,
    });
  }

  Future<bool> probeDrag(int streamId, int x, int y) async {
    final reply = await _call({
      'kind': 'probe_app_view_drag',
      'stream_id': streamId,
      'x': x,
      'y': y,
    });
    return reply is Map<String, dynamic> && (reply['native_drag'] as bool? ?? false);
  }

  Future<void> sendPointer(int streamId, int x, int y, AppViewPointerEvent event) async {
    await _call({
      'kind': 'send_app_view_pointer',
      'stream_id': streamId,
      'x': x,
      'y': y,
      'event': switch (event) {
        AppViewPointerMove() => {'kind': 'move'},
        AppViewPointerButton(:final button, :final down) => {
          'kind': 'button',
          'button': button.index,
          'down': down,
        },
        AppViewPointerWheel(:final dx, :final dy, :final pixels) => {
          'kind': 'wheel',
          'dx': dx,
          'dy': dy,
          'pixels': pixels,
        },
      },
    });
  }

  Future<void> dispose() async {
    await _changes.close();
    await _drags.close();
  }
}
