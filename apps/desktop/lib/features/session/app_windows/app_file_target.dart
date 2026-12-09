import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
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
    api!.files.addListener(_syncPolling);
    _permissionsChanged = assistanceOf(session)?.permissionChanges.listen((grants) {
      if (!grants.containsAll({
        SessionPermission.input,
        SessionPermission.fileWrite,
        SessionPermission.clipboardWrite,
      })) {
        _upload = false;
        unawaited(_configure());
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

  void update({required int view, required int? display, required bool live}) {
    if (api == null || _disposed) return;
    final next = display == null ? null : view;
    if (_view == next && _display == display && _live == live) return;
    if (_view != next) _unbind();
    _display = display;
    _view = next;
    _live = live;
    if (next != null) {
      _targets[next] = this;
      if (!live) {
        _upload = _download = false;
        unawaited(_configure());
      }
      unawaited(_refresh());
    }
    _syncPolling();
  }

  void _unbind() {
    final view = _view;
    if (view != null && identical(_targets[view], this)) {
      _targets.remove(view);
      unawaited(_invoke<bool>('configure', {'viewId': view, 'registered': false}));
    }
  }

  Future<void> _refresh() async {
    final view = _view;
    if (view == null) return;
    final revision = ++_revision;
    try {
      final permissions = await api!.filePermissions();
      if (_disposed || revision != _revision || view != _view) return;
      _upload = _live && permissions.upload;
      _download = _live && permissions.download;
    } catch (_) {
      if (_disposed || revision != _revision || view != _view) return;
      _upload = _download = false;
    }
    _syncPolling();
    await _configure();
  }

  Future<void> _configure() async {
    if (_view case final view?) {
      await _invoke<bool>('configure', {
        'viewId': view,
        'registered': true,
        'accept': _upload && _phase != _DropPhase.uploading,
      });
    }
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
    if (view == null || offer == null || _checking || _native) return;
    _checking = true;
    try {
      final outside = await _invoke<bool>('pressedOutside', {'viewId': view}) ?? false;
      if (_disposed ||
          !outside ||
          _view != view ||
          _display != offer.displayId ||
          _pointer == null ||
          !_download ||
          !_live ||
          api?.files.value != offer) {
        return;
      }
      _native = true;
      _attempted = offer.id;
      _syncPolling();
      try {
        final drag = await api!.takeFileDrag(offer.id);
        _forgetPress();
        if (!_disposed && _view == view && _display == offer.displayId) {
          _promiseSources[view] = api!;
          await _invoke<bool>('startDrag', {
            'viewId': view,
            'token': drag.token,
            'id': offer.id,
            'files': [
              for (final file in drag.files) {'name': file.name, 'directory': file.directory},
            ],
          });
        }
      } catch (_) {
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

  static Future<T?> _invoke<T>(String method, Map<String, Object?> args) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static void _installHandler() {
    if (_installed) return;
    _installed = true;
    _channel.setMethodCallHandler((call) async {
      final args = (call.arguments as Map).cast<String, Object?>();
      final view = args['viewId'] as int;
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
    if (!_live || !_upload || display == null || paths.isEmpty || _phase == _DropPhase.uploading) {
      return;
    }
    final position = _dropPoint(local);
    if (position == null) {
      _show(_DropPhase.failed);
      return;
    }
    _show(_DropPhase.uploading);
    unawaited(_configure());
    try {
      await api!.dropFiles(display, position, paths);
      if (!_disposed) _show(_DropPhase.done);
    } catch (_) {
      if (!_disposed) _show(_DropPhase.failed);
    } finally {
      if (!_disposed) unawaited(_configure());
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

  Widget hint(BuildContext context) {
    final strings = context.l10n;
    final hover = _hover;
    final text = switch (_phase) {
      _DropPhase.hover when hover?.allowed == true => strings.appFilesDropCount(hover!.count),
      _DropPhase.hover => strings.appFilesDropDenied,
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
    api?.files.removeListener(_syncPolling);
    unawaited(_permissionsChanged?.cancel());
    super.dispose();
  }
}
