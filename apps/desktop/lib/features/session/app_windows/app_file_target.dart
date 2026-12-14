import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart' show NativeKubeDeskClient;
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../session_assist.dart' show assistanceOf;

enum _DropPhase { hover, uploading, done, failed }

/// Connects a remote application surface to the window's native file drag and drop.
class AppFileTarget extends ChangeNotifier {
  AppFileTarget(this.session, this._forgetPress, this._dropPoint)
    : api = session.appViewInputDetails {
    if (api == null) return;
    _installHandler();
    api!.files.addListener(_filesChanged);
    _permissionsChanged = assistanceOf(session)?.permissionChanges.listen((grants) {
      if (!grants.containsAll({
        SessionPermission.view,
        SessionPermission.input,
        SessionPermission.fileWrite,
        SessionPermission.clipboardWrite,
      })) {
        _upload = false;
        unawaited(_configure(_view));
      }
      if (!grants.containsAll({
        SessionPermission.view,
        SessionPermission.input,
        SessionPermission.fileRead,
        SessionPermission.clipboardRead,
      })) {
        _download = false;
        _syncPolling();
      }
      unawaited(_refresh());
    });
  }

  static const _channel = MethodChannel('kubedesk/app-view-files');
  static final _targets = <int, AppFileTarget>{};
  static final _promiseSources = <int, AppViewInputDetails>{};
  static bool _installed = false;

  final RemoteSession session;
  final AppViewInputDetails? api;
  final VoidCallback _forgetPress;
  final (int, int)? Function(Offset) _dropPoint;
  StreamSubscription<Set<SessionPermission>>? _permissionsChanged;
  int? _view;
  int? _display;
  int? _windowId;
  int? _pointer;
  int? _attempted;
  bool _live = false;
  bool _upload = false;
  bool _download = false;
  bool _checking = false;
  bool _native = false;
  bool _disposed = false;
  int _revision = 0;
  Timer? _poll;
  Timer? _clear;
  _DropPhase? _phase;
  ({Offset position, int count, bool allowed})? _hover;

  void update({required int view, required int? display, required bool live, int? windowId}) {
    if (api == null || _disposed) return;
    final next = display == null ? null : view;
    if (_view == next && _display == display && _windowId == windowId && _live == live) return;
    if (_view != next) {
      _unbind();
      _upload = _download = false;
    }
    _display = display;
    _windowId = windowId;
    _view = next;
    _live = live;
    if (next != null) {
      _targets[next] = this;
      if (!live) _upload = _download = false;
      unawaited(_configure(next));
      unawaited(_refresh());
    }
    _syncPolling();
  }

  void _unbind() {
    final view = _view;
    if (view != null && identical(_targets[view], this)) {
      _targets.remove(view);
      unawaited(_configure(view, registered: false));
    }
  }

  Future<void> _refresh() async {
    final view = _view;
    if (view == null) return;
    final revision = ++_revision;
    var status = 'checked';
    try {
      final permissions = await api!.filePermissions();
      if (_disposed || revision != _revision || view != _view) return;
      _upload = _live && permissions.upload;
      _download = _live && permissions.download;
    } catch (error) {
      if (_disposed || revision != _revision || view != _view) return;
      _upload = _download = false;
      status = 'failed error_code=${_errorCode(error)}';
    }
    final grants = assistanceOf(session)?.grantedPermissions;
    NativeKubeDeskClient.logAppView(
      'event=app_file_permissions status=$status live=$_live upload=$_upload download=$_download '
      'clipboard_read=${grants?.contains(SessionPermission.clipboardRead)} '
      'clipboard_write=${grants?.contains(SessionPermission.clipboardWrite)}',
    );
    _syncPolling();
    await _configure(view);
  }

  Future<void> _configure(int? view, {bool registered = true}) async {
    if (view == null) return;
    final accept = registered && _upload && _phase != _DropPhase.uploading;
    await _invokeLogged(
      'configure',
      {
        'viewId': view,
        'registered': registered,
        'accept': accept,
      },
      'event=app_file_target registered=$registered accept=$accept',
      success: registered ? 'configured' : 'removed',
      failure: 'failed',
    );
  }

  /// Tracks the physical mouse press and consumes Flutter's events during a native drag.
  bool pointer(PointerEvent event) {
    if (api == null) return false;
    if (event is PointerDownEvent &&
        event.kind == PointerDeviceKind.mouse &&
        event.buttons == kPrimaryButton &&
        _live) {
      _pointer = event.pointer;
    } else if (event.pointer == _pointer &&
        (event is PointerUpEvent ||
            event is PointerCancelEvent ||
            event.buttons & kPrimaryButton == 0)) {
      _pointer = null;
    }
    _syncPolling();
    return _native;
  }

  void _filesChanged() {
    final offer = api?.files.value;
    if (offer != null && offer.displayId == _display && offer.windowId == _windowId) {
      NativeKubeDeskClient.logAppView('event=app_file_offer status=received');
    }
    _syncPolling();
  }

  void _syncPolling() {
    final offer = api?.files.value;
    if (offer == null) _attempted = null;
    if (_disposed ||
        !_download ||
        !_live ||
        _native ||
        _pointer == null ||
        offer == null ||
        offer.displayId != _display ||
        offer.windowId != _windowId ||
        offer.id == _attempted) {
      _poll?.cancel();
      _poll = null;
    } else {
      _poll ??= Timer.periodic(const Duration(milliseconds: 16), (_) => unawaited(_checkExit()));
    }
  }

  Future<void> _checkExit() async {
    final view = _view;
    final offer = api?.files.value;
    final pointer = _pointer;
    if (view == null || offer == null || pointer == null || _checking || _native) return;
    _checking = true;
    try {
      final outside = await _pressedOutside(view);
      if (_disposed ||
          !outside ||
          _view != view ||
          _display != offer.displayId ||
          _windowId != offer.windowId ||
          _pointer != pointer ||
          !_download ||
          !_live ||
          api?.files.value != offer) {
        return;
      }
      _native = true;
      _attempted = offer.id;
      _syncPolling();
      NativeKubeDeskClient.logAppView('event=app_file_handoff status=requested');
      try {
        final drag = await api!.takeFileDrag(offer.id);
        _forgetPress();
        final count = drag.files.length;
        NativeKubeDeskClient.logAppView('event=app_file_handoff status=ready count=$count');
        if (!_disposed &&
            _view == view &&
            _display == offer.displayId &&
            _windowId == offer.windowId &&
            _pointer == pointer &&
            _live &&
            _download) {
          _promiseSources[view] = api!;
          await _invokeLogged(
            'startDrag',
            {
              'viewId': view,
              'token': drag.token,
              'id': offer.id,
              'files': [
                for (final file in drag.files) {'name': file.name, 'directory': file.directory},
              ],
            },
            'event=app_file_drag_start count=$count',
            success: 'dropped',
            failure: 'cancelled',
          );
        } else {
          NativeKubeDeskClient.logAppView(
            'event=app_file_drag_start status=stale_press count=$count',
          );
        }
      } catch (error) {
        NativeKubeDeskClient.logAppView(
          'event=app_file_handoff status=failed error_code=${_errorCode(error)}',
        );
        _forgetPress();
        unawaited(session.releaseAllKeys().catchError((Object _) {}));
      } finally {
        _promiseSources.remove(view);
        await api!.finishFileDrag(offer.id).catchError((Object _) {});
        _native = false;
        _pointer = null;
      }
    } finally {
      _checking = false;
      _syncPolling();
    }
  }

  static Future<bool> _pressedOutside(int view) async {
    try {
      return await _channel.invokeMethod<bool>('pressedOutside', {'viewId': view}) == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static String _errorCode(Object error) => switch (error) {
    KdError(:final code) || PlatformException(:final code) => code,
    MissingPluginException() => 'missing_plugin',
    _ => 'unknown',
  };

  static Future<void> _invokeLogged(
    String method,
    Map<String, Object?> args,
    String event, {
    required String success,
    required String failure,
  }) async {
    try {
      final result = await _channel.invokeMethod<Object>(method, args);
      final status = switch (result) {
        {'status': final String status} => status,
        true => success,
        _ => failure,
      };
      final codes = result is Map ? _nativeCodes(result) : '';
      NativeKubeDeskClient.logAppView('$event status=$status$codes');
    } catch (error) {
      NativeKubeDeskClient.logAppView('$event status=failed error_code=${_errorCode(error)}');
    }
  }

  static String _nativeCodes(Map<Object?, Object?> result) => [
    for (final field in const [
      'ole_hresult',
      'frame_hresult',
      'view_hresult',
      'hresult',
      'win32_error',
      'result_code',
    ])
      if (result[field] case final int code) ' $field=$code',
  ].join();

  static void _installHandler() {
    if (_installed) return;
    _installed = true;
    _channel.setMethodCallHandler((call) async {
      final args = (call.arguments as Map).cast<String, Object?>();
      final view = args['viewId'] as int;
      if (call.method == 'dragEnter' || call.method == 'dropResult') {
        final event = call.method == 'dragEnter' ? 'app_file_drag_enter' : 'app_file_drop';
        NativeKubeDeskClient.logAppView(
          'event=$event count=${args['count'] as int} accept=${args['accept'] == true}'
          '${_nativeCodes(args)}',
        );
        return null;
      }
      if (call.method == 'promise') {
        final api = _promiseSources[view];
        if (api == null) return null;
        return api.promisedFile(args['id'] as int, args['name'] as String);
      }
      final target = _targets[view];
      if (target == null) return null;
      Offset position() => Offset((args['x'] as num).toDouble(), (args['y'] as num).toDouble());
      switch (call.method) {
        case 'hover':
          target._hover = (
            position: position(),
            count: args['count'] as int,
            allowed: args['accept'] == true,
          );
          if (target._phase != _DropPhase.uploading) target._show(_DropPhase.hover);
        case 'leave':
          target._hover = null;
          if (target._phase == _DropPhase.hover) target._show(null);
        case 'drop':
          final paths = (args['paths'] as List).cast<String>();
          await target._drop(position(), paths);
      }
      return null;
    });
  }

  Future<void> _drop(Offset local, List<String> paths) async {
    final display = _display;
    final event = 'event=app_file_upload count=${paths.length}';
    if (!_live || !_upload || display == null || paths.isEmpty || _phase == _DropPhase.uploading) {
      NativeKubeDeskClient.logAppView('$event status=rejected');
      return;
    }
    final position = _dropPoint(local);
    if (position == null) {
      NativeKubeDeskClient.logAppView('$event status=outside_surface');
      _show(_DropPhase.failed);
      return;
    }
    _show(_DropPhase.uploading);
    unawaited(_configure(_view));
    NativeKubeDeskClient.logAppView('$event status=starting');
    try {
      await api!.dropFiles(display, position, paths, windowId: _windowId);
      NativeKubeDeskClient.logAppView('$event status=pasted');
      if (!_disposed) _show(_DropPhase.done);
    } catch (error) {
      NativeKubeDeskClient.logAppView('$event status=failed error_code=${_errorCode(error)}');
      if (!_disposed) _show(_DropPhase.failed);
    } finally {
      if (!_disposed) unawaited(_configure(_view));
    }
  }

  void _show(_DropPhase? value) {
    _clear?.cancel();
    _phase = value;
    notifyListeners();
    if (value == _DropPhase.done || value == _DropPhase.failed) {
      _clear = Timer(const Duration(seconds: 3), () => _show(null));
    }
  }

  /// Why the files cannot be dropped: which of the permissions that a drop needs the other
  /// computer has not given, where that is known.
  String _deniedText(AppLocalizations strings) {
    final granted = assistanceOf(session)?.grantedPermissions;
    final missing = [
      if (granted != null && !granted.contains(SessionPermission.input)) strings.permissionInput,
      if (granted != null && !granted.contains(SessionPermission.fileWrite)) strings.permissionFile,
      if (granted != null && !granted.contains(SessionPermission.clipboardWrite))
        strings.permissionClipboard,
    ];
    if (missing.isEmpty) return strings.appFilesDropDenied;
    return strings.appFilesDropMissing(missing.join(strings.appFilesDropJoin));
  }

  Widget hint(BuildContext context) {
    final strings = context.l10n;
    final hover = _hover;
    final text = switch (_phase) {
      _DropPhase.hover when hover?.allowed == true => strings.appFilesDropCount(hover!.count),
      _DropPhase.hover => _deniedText(strings),
      _DropPhase.uploading => strings.appFilesUploading,
      _DropPhase.done => strings.appFilesPasted,
      _DropPhase.failed => strings.appFilesDropFailed,
      null => null,
    };
    if (text == null) return const SizedBox.shrink();
    final colors = context.kd;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Semantics(
            liveRegion: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(text, textAlign: TextAlign.center),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _clear?.cancel();
    _unbind();
    api?.files.removeListener(_filesChanged);
    unawaited(_permissionsChanged?.cancel());
    super.dispose();
  }
}
