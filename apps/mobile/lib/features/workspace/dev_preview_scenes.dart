// Stand-in desktop for the window workspace in lib/dev_preview.dart: the mock
// desktop with names and icons that look like a real one. Not used by the app.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

/// A mock session whose desktop shows letter icons and, in Chinese, Chinese app
/// names (so that searching by pinyin has something to find). Choosing,
/// resizing, opening and the rest are the mock's.
class PreviewSession extends MockRemoteSession {
  PreviewSession({required this.chinese, super.options = const MockOptions()})
    : super(
        sessionId: 'preview-workspace',
        peerId: 'office-pc',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.macos,
      );

  final bool chinese;
  PreviewWorkspace? _preview;

  @override
  SessionWorkspace? get workspace {
    final real = super.workspace;
    if (real == null) return null;
    return _preview ??= PreviewWorkspace(real, chinese: chinese);
  }
}

class PreviewWorkspace implements SessionWorkspace {
  PreviewWorkspace(this._inner, {required this.chinese});

  final SessionWorkspace _inner;
  final bool chinese;
  final Map<int, Uint8List> _icons = {};

  static const _names = {1: '备忘录', 2: '终端', 3: '计算器', 4: '微信'};
  static const _colors = {
    1: Color(0xFFF5A623),
    2: Color(0xFF2B3340),
    3: Color(0xFF6B7280),
    4: Color(0xFF2DB84D),
  };

  /// A rounded square in the colour of the app with its first letter.
  Future<Uint8List> _icon(int id, String name) async {
    final known = _icons[id];
    if (known != null) return known;
    const size = 96.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final color = _colors[id] ?? const Color(0xFF3B4FE0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(0, 0, size, size), const Radius.circular(22)),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          const Offset(size, size),
          [Color.lerp(color, const Color(0xFFFFFFFF), 0.25)!, color],
        ),
    );
    final text =
        (ui.ParagraphBuilder(ui.ParagraphStyle(textAlign: TextAlign.center, fontSize: 52))
              ..pushStyle(ui.TextStyle(color: const Color(0xFFFFFFFF), fontWeight: FontWeight.w600))
              ..addText(String.fromCharCode(name.runes.first).toUpperCase()))
            .build()
          ..layout(const ui.ParagraphConstraints(width: size));
    canvas.drawParagraph(text, Offset(0, (size - text.height) / 2));
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.toInt(), size.toInt());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    return _icons[id] = data!.buffer.asUint8List();
  }

  @override
  Set<WorkspaceCapability> get capabilities => _inner.capabilities;

  @override
  WorkspaceTarget? get currentTarget => _inner.currentTarget;

  @override
  Stream<WorkspaceTarget?> get targetChanges => _inner.targetChanges;

  @override
  WorkspaceZoom get zoom => _inner.zoom;

  @override
  Future<WorkspaceResult> refresh() async {
    final result = await _inner.refresh();
    final catalog = result.catalog;
    if (catalog == null) return result;
    final apps = <WorkspaceApp>[];
    for (final app in catalog.apps) {
      final name = chinese ? (_names[app.id] ?? app.name) : app.name;
      apps.add(
        WorkspaceApp(
          id: app.id,
          name: name,
          running: app.running,
          launchable: app.launchable,
          iconPng: await _icon(app.id, name),
        ),
      );
    }
    return WorkspaceResult(
      result.status,
      catalog: WorkspaceCatalog(apps: apps, windows: catalog.windows),
    );
  }

  @override
  Future<WorkspaceResult> reportScreen(WorkspaceScreen screen) => _inner.reportScreen(screen);

  @override
  Future<WorkspaceResult> selectWindow(int windowId) => _inner.selectWindow(windowId);

  @override
  Future<WorkspaceResult> leave() => _inner.leave();

  @override
  Future<WorkspaceResult> openApp(int appId) => _inner.openApp(appId);

  @override
  Future<WorkspaceResult> newWindow(int appId) => _inner.newWindow(appId);

  @override
  Future<WorkspaceResult> closeWindow(int windowId) => _inner.closeWindow(windowId);

  @override
  Future<WorkspaceResult> quitApp(int appId, {required bool confirmed}) =>
      _inner.quitApp(appId, confirmed: confirmed);

  @override
  Future<WorkspaceResult> screenshot({bool toHostClipboard = false}) =>
      _inner.screenshot(toHostClipboard: toHostClipboard);
}
