import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/generated/frb_generated.dart';
import 'package:kd_bridge/src/native/native_cast.dart';
import 'package:kd_bridge/src/native/native_session.dart';

class FakeApi implements KdRustApi {
  final commands = <rust.SessionCommand>[];
  final workspaceRequests = <Map<String, dynamic>>[];
  final assistanceRequests = <Map<String, dynamic>>[];
  final clipboardRequests = <(String, rust.ClipboardContentInfo)>[];
  String workspaceReply = '{"status":"success","resize_status":"system_denied"}';
  FutureOr<String> Function(Map<String, dynamic>)? workspaceReplyFor;
  rust.BridgeError? workspaceError;
  String videoCodecReply = '"sent"';
  final videoCodecRequests = <Map<String, dynamic>>[];
  final gameModeRequests = <(String, bool, int)>[];
  final appFileRequests = <Map<String, dynamic>>[];
  final appFileReplies = <String, Object?>{};
  Future<void> Function(rust.SessionCommand)? handle;
  Future<String> Function()? castReply;

  @override
  Future<String> crateApiClientAssistance({required String payload}) => castReply!();
  @override
  Future<void> crateApiSessionCommand({
    required String sessionId,
    required rust.SessionCommand command,
  }) async {
    commands.add(command);
    await handle?.call(command);
  }

  @override
  Future<void> crateApiSetGameMode({
    required String sessionId,
    required bool enabled,
    required int targetFps,
  }) async {
    gameModeRequests.add((sessionId, enabled, targetFps));
  }

  @override
  Future<String> crateApiFeatureCall({required String sessionId, required String payload}) async {
    final request = jsonDecode(payload) as Map<String, dynamic>;
    if (request['kind'] == 'set_preferred_video_codec') {
      videoCodecRequests.add(request);
      return videoCodecReply;
    }
    final kind = request['kind'] as String;
    if (kind.startsWith('app_files_')) {
      appFileRequests.add(request);
      return jsonEncode(appFileReplies[kind]);
    }
    workspaceRequests.add(request);
    if (workspaceError case final error?) throw error;
    return workspaceReplyFor?.call(request) ?? workspaceReply;
  }

  @override
  Future<void> crateApiAssistanceCall({required String sessionId, required String payload}) async {
    assistanceRequests.add(jsonDecode(payload) as Map<String, dynamic>);
  }

  @override
  Future<void> crateApiClipboardSend({
    required String sessionId,
    required rust.ClipboardContentInfo content,
  }) async {
    clipboardRequests.add((sessionId, content));
  }

  @override
  Future<rust.WorkspaceScreenshotInfo> crateApiWorkspaceScreenshot({
    required String sessionId,
    required bool clipboard,
  }) async =>
      rust.WorkspaceScreenshotInfo(status: 'success', png: Uint8List.fromList([137, 80, 78, 71]));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void appInputEvent(NativeRemoteSession session, String kind, Map<String, Object?> payload) {
  session.handleEvent(
    rust.NativeEvent(
      kind: kind,
      sessionId: session.sessionId,
      operationId: '',
      text: jsonEncode(payload),
      peerId: '',
      permissions: const [],
    ),
  );
}

void main() {
  late FakeApi api;
  setUp(() {
    api = FakeApi();
    KdRust.initMock(api: api);
  });
  tearDown(KdRust.dispose);

  NativeRemoteSession session({
    bool inputAllowed = true,
    bool supportsPen = false,
    bool cursorFollow = false,
    bool appManagedClipboard = false,
    bool macShortcutMapping = true,
    bool remoteInputMethod = false,
    KeyboardMode keyboardMode = KeyboardMode.mapped,
    String? peerPlatform,
    List<String> workspaceCapabilities = const [],
    bool? supportsMultipleDisplays,
    bool? canAddVirtualDisplay,
    String? directRoute,
    int? bytesSent,
    int? bytesReceived,
    rust.VideoCodecInfo? videoCodecs,
    rust.GameModeInfo? gameMode,
    int? nativeInputHandle,
  }) => NativeRemoteSession(
    rust.SessionInfo(
      sessionId: 'session-one',
      peerId: 'device-one',
      peerName: 'Example',
      peerPlatform: peerPlatform,
      sas: '123456',
      textureId: 41,
      inputAllowed: inputAllowed,
      passwordSaved: false,
      cursorFollow: cursorFollow,
      appManagedClipboard: appManagedClipboard,
      macShortcutMapping: macShortcutMapping,
      remoteInputMethod: remoteInputMethod,
      permissions: ['view', if (inputAllowed) 'input'],
      path: 'direct',
      directRoute: directRoute,
      bytesSent: bytesSent,
      bytesReceived: bytesReceived,
      workspaceCapabilities: workspaceCapabilities,
      supportsMultipleDisplays: supportsMultipleDisplays,
      canAddVirtualDisplay: canAddVirtualDisplay,
      videoCodecs: videoCodecs,
      gameMode: gameMode,
      nativeInputHandle: nativeInputHandle,
      displays: const [
        rust.DisplayInfo(
          id: 9,
          name: 'Display',
          width: 320,
          height: 180,
          scale: 1,
          primary: true,
        ),
      ],
    ),
    viewOnly: false,
    supportsPen: supportsPen,
    keyboardMode: keyboardMode,
  );

  test('port probes and forwards report the port and the live connections', () async {
    final viewer = session();
    api.workspaceReplyFor = (request) => switch (request['kind']) {
      'forward_probe' => request['remote_port'] == 3389 ? '"open"' : '"loginBound"',
      'forward_open' => '{"id":"forward-0","address":"127.0.0.1:53000"}',
      _ => 'null',
    };
    expect(await viewer.probePort(host: '127.0.0.1', port: 3389), RemotePortStatus.open);
    expect(await viewer.probePort(host: '127.0.0.1', port: 1), RemotePortStatus.loginBound);

    final forward = await viewer.openPortForward(remoteHost: '127.0.0.1', remotePort: 3389);
    expect(forward.localAddress, '127.0.0.1:53000');
    expect(forward.connections, 0);
    final changes = <int>[];
    final done = forward.connectionChanges.listen(changes.add).asFuture<void>();
    for (final (handle, connections) in [('forward-0', 2), ('forward-1', 5), ('forward-0', 1)]) {
      appInputEvent(viewer, 'forward', {'handle': handle, 'connections': connections});
    }
    await Future<void>.delayed(Duration.zero);
    expect(changes, [2, 1]);

    await viewer.disposeStreams();
    await done;
    expect(changes, [2, 1, 0]);
    expect(forward.connections, 0);
  });

  test('native cast publishes its current sending list, approval and replacement', () async {
    final cast = NativeCast(() => false, () => null);
    addTearDown(cast.dispose);
    final result = Completer<String>();
    api.castReply = () => result.future;
    const target = CastTarget(
      id: 'display',
      name: 'Display',
      platform: 'macos',
      reach: CastReach.lan,
      acceptsCasts: true,
      trusted: false,
    );
    const source = CastSource(
      kind: CastSourceKind.display,
      id: '1',
      name: 'Screen',
      width: 800,
      height: 600,
    );
    final active = cast.sending.firstWhere((items) => items.isNotEmpty);
    final attempt = cast.startCast(target, const CastOptions(source: source));
    final sending = cast.currentSending.single;
    expect((await active).single, same(sending));
    final approval = sending.state.firstWhere(
      (state) => state.phase == CastSendingPhase.waitingApproval,
    );
    cast.sendingEvent(sending.id, {'phase': 'waitingApproval', 'sas': '024681'});
    expect((await approval).sas, '024681');
    result.complete(
      '{"screen":{"pixel_width":800,"pixel_height":600,"scale":1.0,'
      '"refresh_hz":120.0,"platform":"macos","touch":false}}',
    );
    expect(await attempt.result, same(sending));
    cast.sendingEvent(sending.id, {'phase': 'live'});
    expect(sending.currentState.sas, isNull);
    cast.sendingEvent(sending.id, {'phase': 'ended', 'reason': 'replaced'});
    expect(sending.currentState.endReason, CastEndReason.replaced);
    expect(sending.currentState.reason, 'replaced');
    expect(cast.currentSending, isEmpty);
    expect(await cast.sending.first, isEmpty);
  });

  test('native incoming cast signals a presented texture and closure before a picture', () async {
    final cast = NativeCast(() => false, () => null);
    addTearDown(cast.dispose);
    final viewer = session();
    addTearDown(viewer.disposeStreams);
    cast.incoming(viewer, 'Screen', false);
    final incoming = cast.currentReceiverState.current!;
    final first = incoming.firstFrame;
    appInputEvent(viewer, 'first_frame', {'texture_id': 41, 'display_id': 9});
    expect(await first, isTrue);
    expect(await incoming.firstFrame, isTrue);
    cast.incoming(viewer, 'Screen', false);
    expect(await cast.currentReceiverState.current!.firstFrame, isTrue);

    final noPicture = session();
    cast.incoming(noPicture, 'Screen', false);
    final missing = cast.currentReceiverState.current!.firstFrame;
    await noPicture.disposeStreams();
    expect(await missing, isFalse);
  });

  test('native pen keeps contact boundaries and sends the latest waiting move', () async {
    final remote = session(supportsPen: true);
    addTearDown(remote.disposeStreams);
    final down = Completer<void>();
    api.handle = (command) async {
      if (command.code == PenPhase.down.index + 1) await down.future;
    };
    remote.sendPen(const PenSample(ui.Offset(6, 7), PenPhase.down, pressure: 0.3));
    await Future<void>.delayed(Duration.zero);
    remote.sendPen(const PenSample(ui.Offset(8, 9), PenPhase.move, pressure: 0.4));
    remote.sendPen(const PenSample(ui.Offset(10, 11), PenPhase.move, pressure: 0.5, tiltX: -12));
    remote.sendKey(0x700e1, true);
    remote.sendPen(const PenSample(ui.Offset(12, 13), PenPhase.move, pressure: 0.6));
    remote.sendPen(const PenSample(ui.Offset(10, 11), PenPhase.up));
    remote.sendPen(const PenSample(ui.Offset(20, 21), PenPhase.hover));
    down.complete();
    await Future<void>.delayed(Duration.zero);
    expect(
      api.commands.map(
        (command) => command.kind == 'pen' ? PenPhase.values[command.code - 1] : command.kind,
      ),
      [
        PenPhase.down,
        PenPhase.move,
        'key',
        PenPhase.move,
        PenPhase.up,
        PenPhase.hover,
      ],
    );
    expect(api.commands[1].x, 10);
    expect(jsonDecode(api.commands[1].text), [0.5, -12, null]);
  });

  test('game controls send typed commands and follow native session events', () async {
    const supported = rust.GameModeInfo(
      supported: true,
      suggested: false,
      enabled: false,
      targetFps: 0,
      maxBitrateKbps: 0,
      relativeMouseSupported: true,
    );
    final remote = session(gameMode: supported, nativeInputHandle: 67);
    addTearDown(remote.disposeStreams);
    expect(remote.gameMode.value.supported, isTrue);
    expect(remote.gameModeInputHandle, 67);
    await remote.setGameMode(true);
    expect(api.gameModeRequests, [('session-one', true, 60)]);
    expect(remote.gameMode.value.enabled, isFalse);
    remote.handleEvent(
      rust.NativeEvent(
        kind: 'game_mode',
        sessionId: remote.sessionId,
        operationId: '',
        text: '',
        peerId: '',
        permissions: const [],
        gameMode: const rust.GameModeInfo(
          supported: true,
          suggested: true,
          enabled: true,
          targetFps: 60,
          maxBitrateKbps: 50000,
          relativeMouseSupported: true,
        ),
      ),
    );
    expect(remote.gameMode.value.suggested, isTrue);
    expect(remote.gameMode.value.enabled, isTrue);
    expect(remote.gameMode.value.maxBitrateKbps, 50000);
    await remote.close();
    expect(remote.gameMode.value.enabled, isFalse);
    expect(remote.gameModeInputHandle, isNull);
  });

  test('first frames are remembered for the exact texture and cleared on reconnect', () async {
    final remote = session(supportsMultipleDisplays: true);
    addTearDown(remote.disposeStreams);
    expect(remote.hasPresentedFrame(), isFalse);

    void textures(int second) => appInputEvent(remote, 'display_textures', {
      'ids': [9, 10],
      'textures': {'9': 42, '10': second},
    });
    void frame(int display, int texture) => appInputEvent(remote, 'first_frame', {
      'display_id': display,
      'texture_id': texture,
    });
    textures(43);
    final notified = remote.framePresentationChanges.first;
    frame(10, 43);
    await notified;
    expect(remote.hasPresentedFrame(), isFalse);
    expect(remote.hasPresentedFrame(displayId: 9), isFalse);
    expect(remote.hasPresentedFrame(displayId: 10), isTrue);

    frame(9, 41);
    expect(remote.hasPresentedFrame(), isTrue);
    expect(remote.hasPresentedFrame(displayId: 9), isFalse);
    frame(9, 42);
    expect(remote.hasPresentedFrame(displayId: 9), isTrue);
    textures(44);
    frame(10, 43);
    expect(remote.hasPresentedFrame(displayId: 10), isFalse);
    frame(10, 44);
    expect(remote.hasPresentedFrame(displayId: 10), isTrue);

    remote.handleEvent(
      rust.NativeEvent(
        kind: 'reconnected',
        sessionId: remote.sessionId,
        operationId: '',
        text: '',
        peerId: '',
        permissions: const [],
        session: remote.info,
      ),
    );
    expect(remote.hasPresentedFrame(), isFalse);
    expect(remote.hasPresentedFrame(displayId: 9), isFalse);
    expect(remote.hasPresentedFrame(displayId: 10), isFalse);
  });

  test('only legacy native statistics opt in to the frame inference fallback', () {
    for (final reportsFirstFrame in [false, true]) {
      final remote = session();
      addTearDown(remote.disposeStreams);
      remote.handleEvent(
        rust.NativeEvent(
          kind: 'stats',
          sessionId: remote.sessionId,
          operationId: '',
          text: reportsFirstFrame ? '{"first_frame_events":true}' : '{}',
          peerId: '',
          permissions: const [],
          stats: const rust.StatsInfo(
            fps: 30,
            bitrateKbps: 2000,
            rttMs: 25,
            decodeMs: 3,
            codec: 'VP9',
            submittedFrames: 0,
            conversionMs: 1,
            submitMs: 1,
          ),
        ),
      );
      expect(remote.hasPresentedFrame(), reportsFirstFrame ? isFalse : isNull);
    }
  });

  test('the stage presentation shares its texture and disappears with the subscription', () {
    final remote = session();
    addTearDown(remote.disposeStreams);
    appInputEvent(remote, 'display_textures', {
      'ids': [9],
      'textures': {'9': 23},
    });
    final picture = {
      'display_id': 9,
      'texture_id': 23,
      'layout_generation': 4,
      'width': 400,
      'height': 150,
      'crops': {
        '41': [0, 24, 120, 100],
        '42': [128, 24, 120, 100],
      },
    };
    appInputEvent(remote, 'app_stage_frame', picture);
    final layout = remote.appStageFrame(9)!;
    expect(layout.textureId, 23);
    expect(layout.generation, 4);
    expect(layout.crops[42], const ui.Rect.fromLTWH(128, 24, 120, 100));
    appInputEvent(remote, 'display_textures', {'ids': [], 'textures': {}});
    appInputEvent(remote, 'app_stage_frame', picture);
    expect(remote.appStageFrame(9), isNull);
  });

  test('native caret events publish physical rectangles and clear the position', () {
    final remote = session();
    addTearDown(remote.disposeStreams);
    final caret = remote.appViewInputDetails!.caret;
    final seen = <AppViewCaret?>[];
    caret.addListener(() => seen.add(caret.value));
    appInputEvent(remote, 'app_view_caret', {
      'display': 902,
      'window': 51,
      'rect': [-5.5, 80, 0, 26.5],
    });
    appInputEvent(remote, 'app_view_caret', {'display': 0, 'window': 0, 'rect': null});
    expect(seen, [
      (displayId: 902, windowId: 51, rect: const ui.Rect.fromLTWH(-5.5, 80, 0, 26.5)),
      null,
    ]);
  });

  test('file offers follow their ids and app-view end clears both input events', () {
    final remote = session();
    addTearDown(remote.disposeStreams);
    final input = remote.appViewInputDetails!;
    final seen = <AppViewFileOffer?>[];
    input.files.addListener(() => seen.add(input.files.value));
    void offer(int id, int display) => appInputEvent(remote, 'app_view_files', {
      'id': id,
      'display': display,
      'offered': true,
      'files': [
        {'name': 'folder', 'size': 0},
      ],
    });
    void finish(int id) =>
        appInputEvent(remote, 'app_view_files', {'id': id, 'display': 0, 'offered': false});
    offer(11, 901);
    offer(13, 902);
    finish(11);
    expect(input.files.value, (id: 13, displayId: 902, windowId: null));
    finish(13);
    offer(15, 902);
    appInputEvent(remote, 'app_view_caret', {
      'display': 902,
      'window': 51,
      'rect': [4, 8, 2, 16],
    });
    appInputEvent(remote, 'app_view', {'supported': true, 'available': true, 'display': null});
    expect(seen, [
      (id: 11, displayId: 901, windowId: null),
      (id: 13, displayId: 902, windowId: null),
      null,
      (id: 15, displayId: 902, windowId: null),
      null,
    ]);
    expect(input.caret.value, isNull);
  });

  test('app file commands preserve ids, coordinates and promised directory types', () async {
    final remote = session();
    addTearDown(remote.disposeStreams);
    final input = remote.appViewInputDetails!;
    api.appFileReplies.addAll({
      'app_files_permissions': {'upload': true, 'download': false},
      'app_files_take': {
        'token': 32,
        'files': [
          {'name': 'folder', 'directory': true},
          {'name': 'note.txt', 'directory': false},
        ],
      },
      'app_files_promise': 'example/folder',
    });
    expect(await input.filePermissions(), (upload: true, download: false));
    await input.dropFiles(901, (75, 110), ['example/note.txt']);
    final drag = await input.takeFileDrag(11);
    expect(drag.token, 32);
    expect(drag.files, [(name: 'folder', directory: true), (name: 'note.txt', directory: false)]);
    expect(await input.promisedFile(11, 'folder'), 'example/folder');
    await input.finishFileDrag(11);
    expect(api.appFileRequests, [
      {'kind': 'app_files_permissions'},
      {
        'kind': 'app_files_upload',
        'display': 901,
        'paths': ['example/note.txt'],
        'x': 75,
        'y': 110,
      },
      {'kind': 'app_files_take', 'id': 11},
      {'kind': 'app_files_promise', 'id': 11, 'name': 'folder'},
      {'kind': 'app_files_finish', 'id': 11},
    ]);
  });

  test('codec metadata is refreshed on reconnect and actual codec comes from stats', () async {
    final remote = session(
      videoCodecs: const rust.VideoCodecInfo(
        available: ['h264', 'vp8', 'future', 'vp9', 'h264'],
        preferred: 'h264',
        supportsSwitch: true,
      ),
    );
    addTearDown(remote.disposeStreams);
    expect(remote.availableVideoCodecs, [VideoCodec.h264, VideoCodec.vp9]);
    expect(remote.preferredVideoCodec, VideoCodec.h264);
    expect(remote.supportsVideoCodecSwitch, isTrue);

    expect(await remote.setPreferredVideoCodec(VideoCodec.vp9), VideoCodecSwitchResult.sent);
    expect(api.videoCodecRequests.single, {'kind': 'set_preferred_video_codec', 'codec': 'vp9'});
    expect(remote.preferredVideoCodec, VideoCodec.vp9);
    expect(remote.currentStats.codec, isEmpty);
    remote.handleEvent(
      rust.NativeEvent(
        kind: 'stats',
        sessionId: remote.sessionId,
        operationId: '',
        text: '{"display_fps":{"11":12.5},"display_frame_sizes":{"11":[900,512],"12":[1440,900]}}',
        peerId: '',
        permissions: const [],
        stats: const rust.StatsInfo(
          fps: 30,
          bitrateKbps: 2000,
          rttMs: 25,
          decodeMs: 3,
          codec: 'VP9',
          submittedFrames: 1,
          conversionMs: 1,
          submitMs: 1,
        ),
      ),
    );
    expect(remote.currentStats.codec, 'VP9');
    expect(remote.currentStats.displayFps, {11: 12.5});
    expect(remote.currentStats.displayFrameSizes, {
      11: const ui.Size(900, 512),
      12: const ui.Size(1440, 900),
    });

    final newer = session(
      videoCodecs: const rust.VideoCodecInfo(
        available: ['hevc'],
        preferred: 'hevc',
        supportsSwitch: false,
      ),
    );
    addTearDown(newer.disposeStreams);
    remote.handleEvent(
      rust.NativeEvent(
        kind: 'reconnected',
        sessionId: remote.sessionId,
        operationId: '',
        text: '',
        peerId: '',
        permissions: const [],
        session: newer.info,
      ),
    );
    expect(remote.availableVideoCodecs, [VideoCodec.hevc]);
    expect(remote.preferredVideoCodec, VideoCodec.hevc);
    expect(remote.supportsVideoCodecSwitch, isFalse);
    api.videoCodecReply = '"next_connection"';
    expect(
      await remote.setPreferredVideoCodec(VideoCodec.auto),
      VideoCodecSwitchResult.nextConnection,
    );
    expect(api.videoCodecRequests.last['codec'], 'auto');
    expect(remote.preferredVideoCodec, VideoCodec.auto);
  });

  test('session info and stats carry live directional traffic and path changes', () {
    final remote = session(directRoute: 'overlay', bytesSent: 100, bytesReceived: 300);
    addTearDown(remote.disposeStreams);
    expect(remote.currentStats.path, LinkPath.direct);
    expect(remote.currentStats.directRoute, DirectRoute.overlay);
    expect(remote.currentStats.bytesSent, 100);
    expect(remote.currentStats.bytesReceived, 300);
    void sample({String? path, String? route, int? sent, int? received}) => remote.handleEvent(
      rust.NativeEvent(
        kind: 'stats',
        sessionId: remote.sessionId,
        operationId: '',
        text: '',
        peerId: '',
        permissions: const [],
        stats: rust.StatsInfo(
          fps: 30,
          bitrateKbps: 2000,
          rttMs: 25,
          decodeMs: 3,
          codec: 'VP9',
          submittedFrames: 1,
          conversionMs: 1,
          submitMs: 1,
          path: path,
          directRoute: route,
          bytesSent: sent,
          bytesReceived: received,
        ),
      ),
    );

    sample(path: 'direct', route: 'internet', sent: 120, received: 600);
    expect(remote.currentStats.directRoute, DirectRoute.internet);
    expect(remote.currentStats.bytesSent, 120);
    expect(remote.currentStats.bytesReceived, 600);
    sample();
    expect(remote.currentStats.directRoute, DirectRoute.internet);
    expect(remote.currentStats.bytesReceived, 600);
    sample(path: 'relay-quic', sent: 150, received: 800);
    expect(remote.currentStats.path, LinkPath.relayQuic);
    expect(remote.currentStats.directRoute, isNull);
    expect(remote.currentStats.bytesReceived, 800);
  });

  test('reads input preferences and the peer platform from native session info', () {
    final remote = session(
      peerPlatform: 'macos',
      macShortcutMapping: false,
      remoteInputMethod: true,
    );
    addTearDown(remote.disposeStreams);
    final RemoteSession viewer = remote;
    expect(viewer.peerPlatform, DevicePlatform.macos);
    expect(viewer.macShortcutMapping, isFalse);
    expect(viewer.inputMethodMode, InputMethodMode.remote);
    expect(api.commands, isEmpty);
  });

  test('treats a missing or unrecognized peer platform as unknown', () {
    for (final platform in [null, 'future-platform']) {
      final remote = session(peerPlatform: platform);
      addTearDown(remote.disposeStreams);
      expect(remote.peerPlatform, DevicePlatform.unknown);
    }
  });

  test('native clipboard summaries use the local preview for text only', () {
    final remote = session();
    addTearDown(remote.disposeStreams);
    void receive(String format, {String? preview}) => remote.handleEvent(
      rust.NativeEvent(
        kind: 'clipboard',
        sessionId: remote.sessionId,
        operationId: '',
        permissions: const [],
        peerId: '',
        text: jsonEncode({'format': format, 'received': true, 'preview': ?preview}),
      ),
    );

    receive('CLIPBOARD_FORMAT_TEXT', preview: '中文 😀 下一行');
    expect(remote.clipboard.last?.direction, ClipboardDirection.received);
    expect(remote.clipboard.last?.kind, ClipboardKind.text);
    expect(remote.clipboard.last?.summary, '中文 😀 下一行');
    receive('CLIPBOARD_FORMAT_HTML');
    expect(remote.clipboard.last?.summary, 'Text');
    receive('CLIPBOARD_FORMAT_PNG');
    expect(remote.clipboard.last?.summary, 'Image');
    receive('CLIPBOARD_FORMAT_FILES');
    expect(remote.clipboard.last?.summary, 'Files');
  });

  test('app-managed clipboard parses native content and skips unsupported items', () async {
    final remote = session(appManagedClipboard: true);
    addTearDown(remote.disposeStreams);
    final clipboard = remote.clipboard;
    expect(clipboard.appManaged, isTrue);
    final incoming = <ClipboardContent>[];
    final received = clipboard.incoming.listen(incoming.add);
    addTearDown(received.cancel);
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQ1cAAAAASUVORK5CYII=',
    );
    void receive(String format, rust.ClipboardContentInfo? content, {bool supported = true}) {
      remote.handleEvent(
        rust.NativeEvent(
          kind: 'clipboard',
          sessionId: remote.sessionId,
          operationId: '',
          permissions: const [],
          peerId: '',
          text: jsonEncode({'format': format, 'received': true, 'supported': supported}),
          clipboardContent: content,
        ),
      );
    }

    receive('CLIPBOARD_FORMAT_TEXT', const rust.ClipboardContentInfo(text: '整段文字\n🙂'));
    receive('CLIPBOARD_FORMAT_HTML', const rust.ClipboardContentInfo(text: 'plain & rich'));
    receive('CLIPBOARD_FORMAT_PNG', rust.ClipboardContentInfo(png: png));
    receive('CLIPBOARD_FORMAT_FILES', null, supported: false);
    expect(clipboard.last?.kind, ClipboardKind.files);
    expect(clipboard.last?.supported, isFalse);
    expect(clipboard.last?.summary, 'Unsupported content');
    await Future<void>.delayed(Duration.zero);
    expect(incoming, [
      const ClipboardContent.text('整段文字\n🙂'),
      const ClipboardContent.text('plain & rich'),
      ClipboardContent.png(png),
    ]);

    await clipboard.send(const ClipboardContent.text('send this'));
    await clipboard.send(ClipboardContent.png(png));
    expect(api.clipboardRequests.map((request) => request.$1), everyElement(remote.sessionId));
    expect(api.clipboardRequests.first.$2.text, 'send this');
    expect(api.clipboardRequests.last.$2.png, png);
  });

  test(
    'remote composition sends physical keys and drops committed text',
    () async {
      final remote = session(
        macShortcutMapping: false,
        keyboardMode: KeyboardMode.translate,
      );
      addTearDown(remote.disposeStreams);
      expect(remote.macShortcutMapping, isFalse);
      expect(remote.inputMethodMode, InputMethodMode.local);
      await remote.setInputMethodMode(InputMethodMode.remote);
      remote.sendText('本地组字');
      remote.sendKey(0x70004, true, character: 'a');
      remote.sendKey(0x70004, false);
      await remote.setMacShortcutMapping(true);
      await remote.switchRemoteInputSource();
      await remote.setInputMethodMode(InputMethodMode.local);
      remote.sendText('确认');
      await remote.command('release');
      expect(api.commands.map((command) => command.kind), [
        'input_method_mode',
        'key',
        'key',
        'mac_shortcut_mapping',
        'switch_input_source',
        'input_method_mode',
        'text',
        'release',
      ]);
      expect(api.commands.first.down, isTrue);
      expect(api.commands.singleWhere((command) => command.kind == 'text').text, '确认');
      expect(remote.macShortcutMapping, isTrue);
      expect(remote.inputMethodMode, InputMethodMode.local);
    },
  );

  test(
    'publishes the latest reported input source and closes the observation',
    () async {
      final remote = session(peerPlatform: 'macos');
      addTearDown(remote.disposeStreams);
      const expected = RemoteInputSource(id: 'abc', localizedName: 'ABC', asciiCapable: true);
      final changes = expectLater(
        remote.remoteInputSourceChanges,
        emitsInOrder([expected, isNull]),
      );
      const update = rust.NativeEvent(
        kind: 'input_source',
        sessionId: 'session-one',
        operationId: '',
        permissions: [],
        peerId: '',
        text: '{"id":"abc","localized_name":"ABC","ascii_capable":true}',
      );
      remote.handleEvent(update);
      remote.handleEvent(update);
      expect(remote.remoteInputSource, expected);
      await remote.close();
      expect(remote.remoteInputSource, isNull);
      await changes;
    },
  );

  test('early application window metadata keeps its own subscription slots', () async {
    final remote = session(supportsMultipleDisplays: true);
    addTearDown(remote.disposeStreams);
    remote.handleEvent(
      rust.NativeEvent(
        kind: 'displays',
        sessionId: remote.sessionId,
        operationId: '',
        permissions: const [],
        peerId: '',
        text: '{}',
        displays: [
          for (var id = 1; id <= 6; id++)
            rust.DisplayInfo(
              id: id,
              name: 'Display $id',
              width: 800,
              height: 600,
              scale: 1,
              primary: id == 1,
              kind: id == 6 ? 6 : 1,
            ),
        ],
      ),
    );
    remote.handleEvent(
      rust.NativeEvent(
        kind: 'app_view_windows',
        sessionId: remote.sessionId,
        operationId: '',
        permissions: const [],
        peerId: '',
        text:
            '{"display_id":8,"windows":[{"window_id":11,"stream_id":7}],'
            '"subscribed_display_ids":[1,6,7]}',
      ),
    );
    api.workspaceReply = 'null';
    await remote.subscribeDisplays([1, 2, 3, 4, 6, 7]);
    expect(api.workspaceRequests.last['ids'], [1, 2, 3, 4, 6, 7]);
    await expectLater(remote.subscribeDisplays([1, 2, 3, 4, 5, 6, 7]), throwsA(isA<KdError>()));
  });

  test('display events carry layout, independent textures and failures', () async {
    final remote = session(supportsMultipleDisplays: true, canAddVirtualDisplay: true);
    addTearDown(remote.disposeStreams);
    expect(remote.supportsMultipleDisplays, isTrue);
    expect(remote.canAddVirtualDisplay, isTrue);
    expect(remote.textureIdForDisplay(9), 41);
    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'displays',
        sessionId: 'session-one',
        operationId: '',
        permissions: [],
        peerId: '',
        text: '{"can_add_virtual_display":false}',
        displays: [
          rust.DisplayInfo(
            id: 9,
            name: 'Display',
            width: 320,
            height: 180,
            scale: 1,
            primary: true,
          ),
          rust.DisplayInfo(
            id: 11,
            name: 'Window Match',
            width: 800,
            height: 600,
            scale: 1,
            primary: false,
            isVirtual: true,
            kind: 2,
          ),
          rust.DisplayInfo(
            id: 10,
            name: 'Virtual',
            width: 640,
            height: 480,
            scale: 1,
            primary: false,
            x: -640,
            y: 20,
            logicalX: -640,
            logicalY: 20,
            isVirtual: true,
            kind: 3,
            virtualOrdinal: 2,
          ),
        ],
      ),
    );
    expect(remote.canAddVirtualDisplay, isFalse);
    expect(remote.currentDisplays.first.kind, isNull);
    expect(remote.currentDisplays.first.name, 'Display');
    expect(remote.currentDisplays.last.isVirtual, isTrue);
    expect(remote.currentDisplays.last.kind, RemoteDisplayKind.remoteVirtual);
    expect(remote.currentDisplays.last.virtualOrdinal, 2);
    expect(remote.currentDisplays.last.x, -640);
    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'match_window',
        sessionId: 'session-one',
        operationId: '',
        permissions: [],
        peerId: '',
        text:
            '{"supported":true,"available":true,'
            '"display":{"id":11,"width":800,"height":600,"hi_dpi":false}}',
      ),
    );
    expect(remote.matchWindowState.enabled, isTrue);
    expect(remote.matchWindowState.multiDisplay, isFalse);
    await remote.selectDisplay(10);
    expect(api.commands.last.kind, 'display');
    expect(api.commands.last.text, '10');
    api.workspaceReply = 'null';
    await remote.subscribeDisplays([9, 10]);
    expect(api.workspaceRequests.last, {
      'kind': 'subscribe_displays',
      'ids': [9, 10],
    });
    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'display_textures',
        sessionId: 'session-one',
        operationId: '',
        permissions: [],
        peerId: '',
        text: '{"ids":[9,10],"textures":{"9":42,"10":43}}',
      ),
    );
    expect(remote.textureIdForDisplay(9), 42);
    expect(remote.textureIdForDisplay(10), 43);
    final failure = remote.displayFailures.first;
    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'display_failed',
        sessionId: 'session-one',
        operationId: '',
        permissions: [],
        peerId: '',
        text: '{"id":10,"code":"capture_failed"}',
      ),
    );
    expect((await failure).displayId, 10);
    api.workspaceReply = '10';
    expect(await remote.addVirtualDisplay(width: 640, height: 480), 10);
    await remote.removeVirtualDisplay(10);
    expect(api.workspaceRequests.last, {'kind': 'remove_virtual_display', 'id': 10});
  });

  test('window match requests and host-initiated ends use the display bridge', () async {
    final remote = session(peerPlatform: 'macos');
    addTearDown(remote.disposeStreams);
    final match = (remote as RemoteSession).displayAccess!.matchWindow!;
    expect(match.matchWindowState.supported, isFalse);
    expect(match.matchWindowState.multiDisplay, isFalse);
    const size = MatchWindowSize(
      width: 640,
      height: 480,
      hiDpi: true,
      maxWidth: 1920,
      maxHeight: 1080,
    );
    const display = {'id': 10, 'width': 640, 'height': 480, 'hi_dpi': true};
    String reply(Map<String, dynamic> request) => jsonEncode({
      'generation': request['generation'],
      'display': request['kind'] == 'end_match_window' ? null : display,
      'display_ids': request['kind'] == 'end_match_window' ? [1] : [10],
    });
    api.workspaceReplyFor = reply;
    expect((await match.startMatchWindow(size)).id, 10);
    expect((await match.resizeMatchWindow(size)).hiDpi, isTrue);
    expect((await match.takeOverMatchWindow(size)).id, 10);
    expect(api.workspaceRequests, [
      for (final (index, kind) in [
        'start_match_window',
        'resize_match_window',
        'take_over_match_window',
      ].indexed)
        {
          'kind': kind,
          'generation': index + 1,
          'size': {
            'width': 640,
            'height': 480,
            'hi_dpi': true,
            'max_width': 1920,
            'max_height': 1080,
          },
        },
    ]);
    void update(Map<String, Object?> state) => remote.handleEvent(
      rust.NativeEvent(
        kind: 'match_window',
        sessionId: remote.sessionId,
        operationId: '',
        permissions: const [],
        peerId: '',
        text: jsonEncode(state),
      ),
    );
    final states = match.matchWindowChanges.take(2).toList();
    update({'supported': true, 'multi_display': true, 'available': true, 'display': display});
    expect(match.matchWindowState.multiDisplay, isTrue);
    expect(match.matchWindowState.display?.width, 640);
    update({
      'supported': true,
      'multi_display': true,
      'available': false,
      'unavailable_code': 'virtual_display_disabled',
      'failure_code': 'virtual_display_disabled',
    });
    final seen = await states;
    expect(seen.map((state) => state.enabled), [true, false]);
    expect(seen.map((state) => state.multiDisplay), [true, true]);
    expect(seen.last.failureCode, 'virtual_display_disabled');
    expect(seen.last.unavailableCode, 'virtual_display_disabled');
    update({
      'supported': true,
      'multi_display': false,
      'available': false,
      'unavailable_code': 'virtual_display_occupied',
      'occupant_participant_id': 4294967297,
      'taken_over_by_participant_id': 4294967297,
      'failure_code': 'virtual_display_taken_over',
    });
    expect(match.matchWindowState.multiDisplay, isFalse);
    expect(match.matchWindowState.occupantParticipantId, 4294967297);
    expect(match.matchWindowState.takenOverByParticipantId, 4294967297);
    expect(match.matchWindowState.failureCode, 'virtual_display_taken_over');
    update({'supported': true, 'available': true, 'display': display});
    expect(match.matchWindowState.occupantParticipantId, isNull);
    expect(match.matchWindowState.takenOverByParticipantId, isNull);
    for (final code in [
      KdErrorCode.controlRequired,
      'virtual_display_unsupported',
    ]) {
      api.workspaceReplyFor = (request) => jsonEncode({
        'generation': request['generation'],
        'display_ids': [1],
        'error': {'code': code, 'message': 'Takeover unavailable'},
      });
      await expectLater(
        match.takeOverMatchWindow(size),
        throwsA(isA<KdError>().having((error) => error.code, 'code', code)),
      );
    }
    api.workspaceReplyFor = reply;
    await match.endMatchWindow();
    expect(api.workspaceRequests.last, {'kind': 'end_match_window', 'generation': 6});
  });

  test('matching discards input and a superseded reply cannot change subscriptions', () async {
    final remote = session(peerPlatform: 'macos');
    addTearDown(remote.disposeStreams);
    final start = Completer<String>();
    final end = Completer<String>();
    api.workspaceReplyFor = (request) =>
        request['kind'] == 'start_match_window' ? start.future : end.future;
    final starting = remote.startMatchWindow(
      const MatchWindowSize(
        width: 640,
        height: 480,
        hiDpi: false,
        maxWidth: 1920,
        maxHeight: 1080,
      ),
    );
    remote.sendMouseMove(10, 20);
    remote.sendMouseButton(MouseButton.left, true);
    remote.sendKey(0x70004, true);
    final ending = remote.endMatchWindow();
    remote.sendMouseWheel(0, 1);
    expect(api.commands, isEmpty);
    expect(api.workspaceRequests.map((request) => request['generation']), [1, 2]);
    end.complete('{"generation":2,"display":null,"display_ids":[1]}');
    await ending;
    start.complete(
      '{"generation":1,"display":{"id":10,"width":640,"height":480,'
      '"hi_dpi":false},"display_ids":[10]}',
    );
    expect((await starting).id, 10);
    remote.handleEvent(
      rust.NativeEvent(
        kind: 'display_textures',
        sessionId: remote.sessionId,
        operationId: '',
        permissions: const [],
        peerId: '',
        text: '{"match_generation":1,"ids":[10],"textures":{}}',
      ),
    );
    expect(remote.subscribedDisplayIds, [1]);
    remote.sendMouseMove(30, 40);
    await Future<void>.delayed(Duration.zero);
    expect(api.commands.map((command) => command.kind), ['move']);
  });

  test('read-only native sessions receive shared ink and attributed live chat', () async {
    final remote = session(inputAllowed: false, peerPlatform: 'macos');
    addTearDown(remote.disposeStreams);
    void event(String kind, Object? text) => remote.handleEvent(
      rust.NativeEvent(
        sessionId: remote.sessionId,
        operationId: '',
        peerId: '',
        permissions: const [],
        kind: kind,
        text: jsonEncode(text),
      ),
    );

    event('session_annotation', {
      'supported': true,
      'available': false,
      'active': false,
      'closed': false,
      'revision': 1,
    });
    event('session_ink', {
      'kind': 'snapshot',
      'strokes': [
        {
          'stroke_id': 10,
          'participant_id': 3,
          'display_id': 9,
          'style': {'tool': 'pen', 'rgba': 0x445566ff, 'width_px': 4.0, 'fade_after_ms': 0},
          'points': [
            {'x': 0.25, 'y': 0.75},
          ],
          'ended_ago_ms': 20,
        },
      ],
    });
    final reader = remote.sharedAnnotations!;
    expect(reader.supported, isTrue);
    expect(remote.annotationState.available, isFalse);
    expect(reader.snapshot.single.participantId, 3);
    expect(reader.snapshot.single.displayId, 9);
    await remote.clearMyAnnotations();
    expect(api.workspaceRequests.single, {'kind': 'annotation_clear_mine'});
    event('session_ink', {'kind': 'clear', 'participant_id': 3, 'all': false});
    expect(reader.snapshot, isEmpty);

    final group = remote.groupChat!;
    event('group_chat_state', {
      'joined': {'self_id': 7, 'after_sequence': 15, 'at_ms': 1000, 'generation': 2},
    });
    const sender = {
      'id': 0,
      'display_name': 'Local',
      'platform': 2,
      'color': 0,
      'kind': 1,
      'can_input': true,
      'speaking': false,
    };
    event('group_chat_message', {
      'sequence': 15,
      'sender': sender,
      'sent_at_ms': 999,
      'text': 'past',
    });
    event('group_chat_message', {
      'sequence': 16,
      'sender': sender,
      'sent_at_ms': 1001,
      'text': 'live',
    });
    expect(group.state.joined!.afterSequence, 15);
    expect(group.messages.single.sender.id, 0);
    expect(group.messages.single.text, 'live');
    await group.send('reply');
    expect(api.workspaceRequests.last, {
      'kind': 'group_chat_send',
      'generation': 2,
      'data': base64Encode(utf8.encode('reply')),
    });
    final full = String.fromCharCodes(List.filled(65536, 0));
    await group.send(full);
    expect(jsonEncode(api.workspaceRequests.last).length, lessThan(131072));
    expect(base64Decode(api.workspaceRequests.last['data'] as String).length, 65536);
    event('group_chat_state', {'joined': null});
    expect(group.messages, isEmpty);
  });

  test('annotation encodes display samples in gesture order and follows revocation', () async {
    final remote = session(peerPlatform: 'windows');
    void update({required int revision, required bool available, bool? inkInVideo}) =>
        remote.handleEvent(
          rust.NativeEvent(
            kind: 'session_annotation',
            sessionId: remote.sessionId,
            operationId: '',
            peerId: '',
            permissions: const [],
            text: jsonEncode({
              'supported': true,
              'available': available,
              'active': false,
              'closed': false,
              'revision': revision,
              'ink_in_video': ?inkInVideo,
            }),
          ),
        );

    final changes = remote.annotationChanges.first;
    update(revision: 1, available: true);
    final initial = await changes;
    expect(initial.available, isTrue);
    expect(initial.inkInVideo, isFalse);
    final capture = remote.annotationChanges.first;
    update(revision: 1, available: true, inkInVideo: true);
    expect((await capture).inkInVideo, isTrue);
    expect(remote.annotationState.revision, 1);
    const point = AnnotationPoint(0.25, 0.75);
    const style = AnnotationStyle(
      tool: AnnotationTool.arrow,
      rgba: 0xff0011ff,
      widthPx: 6,
      fadeAfter: Duration(seconds: 2),
    );
    await Future.wait([
      remote.startAnnotation(displayId: 9, style: style, point: point),
      remote.addAnnotationPoints([point]),
      remote.endAnnotation(),
    ]);
    expect(api.workspaceRequests, [
      {
        'kind': 'annotation_start',
        'display_id': 9,
        'tool': 'arrow',
        'rgba': 0xff0011ff,
        'width_px': 6,
        'fade_after_ms': 2000,
        'point': {'x': 0.25, 'y': 0.75},
      },
      {
        'kind': 'annotation_points',
        'points': [
          {'x': 0.25, 'y': 0.75},
        ],
      },
      {'kind': 'annotation_end'},
    ]);

    final reset = remote.annotationChanges.first;
    update(revision: 2, available: true, inkInVideo: true);
    final cleared = await reset;
    expect(cleared.revision, 2);
    expect(cleared.inkInVideo, isTrue);

    final queued = remote.clearAnnotations();
    update(revision: 3, available: false);
    await expectLater(queued, throwsA(isA<KdError>()));
    expect(api.workspaceRequests, hasLength(3));
    expect(remote.annotationState.revision, 3);
    await remote.disposeStreams();
  });

  testWidgets(
    'cursor updates retain display and distinguish host movement from shape',
    (tester) async {
      final remote = session(cursorFollow: true);
      void update(Map<String, Object> cursor) => remote.handleEvent(
        rust.NativeEvent(
          kind: 'cursor',
          sessionId: 'session-one',
          operationId: '',
          peerId: '',
          permissions: [],
          text: jsonEncode(cursor),
        ),
      );

      await tester.runAsync(() async {
        final decoded = remote.cursor.firstWhere(
          (cursor) => cursor.shape != null,
        );
        update({
          'kind': 'shape',
          'width': 2,
          'height': 1,
          'hotspot_x': 1,
          'hotspot_y': 0,
          'rgba': base64Encode([255, 127, 0, 128, 0, 0, 0, 255]),
        });
        update({
          'kind': 'position',
          'display_id': 9,
          'x': 12,
          'y': 34,
          'external_move': true,
        });
        expect(remote.currentCursor.movedExternally, isTrue);
        final shape = await decoded;
        expect(shape.position, const ui.Offset(12, 34));
        expect(shape.displayId, 9);
        expect(shape.hotspot, const ui.Offset(1, 0));
        expect(shape.movedExternally, isFalse);
        final bitmap = await shape.shape!.toByteData();
        expect(bitmap!.buffer.asUint8List(), [128, 64, 0, 128, 0, 0, 0, 255]);
      });
      update({'kind': 'hidden'});
      expect(remote.currentCursor.visible, isFalse);
      expect(remote.currentCursor.movedExternally, isFalse);
      await remote.disposeStreams();
      await tester.pump();
      await tester.pump();
    },
  );

  test('native elevation reads the negotiated mode and forwards request progress', () async {
    final remote = session(peerPlatform: 'windows');
    addTearDown(remote.disposeStreams);
    api.workspaceReply = '{"phase":"available","portable":true}';
    await remote.refreshElevation();
    expect(api.workspaceRequests.single, {'kind': 'elevation_state'});
    expect(remote.canRequestElevation, isTrue);
    await remote.requestElevation();
    expect(api.assistanceRequests.single, {'kind': 'elevate'});

    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'session_elevation',
        sessionId: 'session-one',
        operationId: '',
        peerId: '',
        permissions: [],
        text: '{"phase":"failed","reason":"uac_cancelled"}',
      ),
    );
    expect(remote.elevationState.phase, ElevationPhase.failed);
    expect(remote.elevationState.reason, 'uac_cancelled');
    expect(remote.canRequestElevation, isTrue);
  });

  test('native Windows selection forwards the login key and publishes disconnects', () async {
    final remote = session(peerPlatform: 'windows');
    addTearDown(remote.disposeStreams);
    const candidate = {
      'id': 7,
      'key': '41',
      'kind': 'rdp',
      'state': 'active',
      'username': 'EXAMPLE\\remote',
      'logon_time_ms': 1730000000000,
    };
    api.workspaceReply = jsonEncode({
      'phase': 'choosing',
      'epoch': '0',
      'candidates': [candidate],
      'current': null,
    });
    await remote.refreshWindowsSessions();
    final chosen = remote.windowsSessions.candidates.single;
    expect(chosen.kind, WindowsSessionKind.rdp);
    expect(chosen.logonTime?.millisecondsSinceEpoch, 1730000000000);
    api.workspaceReply = jsonEncode({
      'phase': 'active',
      'epoch': '1',
      'candidates': [candidate],
      'current': candidate,
    });
    await remote.selectWindowsSession(chosen);
    expect(api.workspaceRequests[1], {'kind': 'windows_session_select', 'id': 7, 'key': '41'});
    expect(remote.windowsSessions.current?.id, 7);

    final paused = {...candidate, 'state': 'disconnected'};
    final next = remote.windowsSessionChanges.first;
    remote.handleEvent(
      rust.NativeEvent(
        kind: 'windows_sessions',
        sessionId: remote.sessionId,
        operationId: '',
        peerId: '',
        text: jsonEncode({
          'phase': 'disconnected',
          'epoch': '0',
          'candidates': [paused],
          'current': paused,
        }),
        permissions: const [],
      ),
    );
    expect((await next).phase, WindowsSessionPhase.disconnected);
    remote.sendText('ignored');
    await remote.releaseAllKeys();
    expect(api.commands, isEmpty);
    expect(remote.currentState.kind, SessionStateKind.connected);
  });

  test('native workspace decodes operation results and routes window-local input', () async {
    final remote = session(workspaceCapabilities: ['select', 'resize', 'screenshot']);
    addTearDown(remote.disposeStreams);
    final workspace = remote.workspace!;
    expect(workspace.capabilities, {
      WorkspaceCapability.select,
      WorkspaceCapability.resize,
      WorkspaceCapability.screenshot,
    });
    final selection = await workspace.selectWindow(7);
    expect(api.workspaceRequests.single, {'kind': 'workspace_select', 'id': 7});
    expect(selection.succeeded, isTrue);
    expect(selection.resizeStatus, WorkspaceStatus.systemDenied);
    final observed = workspace.targetChanges.first;
    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'workspace_target',
        sessionId: 'session-one',
        operationId: '',
        peerId: '',
        permissions: [],
        text:
            '{"window":{"id":7,"app_id":2,"title":"Draft","minimized":false},"input_id":1099511627780,"width":400,"height":800,"adjusted":false}',
      ),
    );
    expect((await observed)!.window.title, 'Draft');
    remote.sendMouseMove(12, 30);
    await remote.releaseAllKeys();
    expect(api.commands.first.kind, 'move');
    expect(api.commands.first.text, '1099511627780');
    expect((await workspace.screenshot()).png, [137, 80, 78, 71]);
  });

  test(
    'native zoom requests bind to the current activation and decode its level',
    () async {
      final remote = session(
        workspaceCapabilities: ['select', 'zoom', 'virtual_display'],
      );
      addTearDown(remote.disposeStreams);
      final workspace = remote.workspace!;
      expect(workspace.zoom.current, isNull);
      expect(
        workspace.capabilities,
        containsAll([
          WorkspaceCapability.zoom,
          WorkspaceCapability.virtualDisplay,
        ]),
      );
      remote.handleEvent(
        const rust.NativeEvent(
          kind: 'workspace_target',
          sessionId: 'session-one',
          operationId: '',
          peerId: '',
          permissions: [],
          text:
              '{"window":{"id":7,"app_id":2,"title":"Terminal"},"input_id":1099511627780,"width":900,"height":1800,"adjusted":true,"capture_mode":"virtual_display","zoom":{"app_identifier":"com.apple.Terminal","level":1}}',
        ),
      );
      expect(
        workspace.currentTarget!.captureMode,
        WorkspaceCaptureMode.virtualDisplay,
      );
      expect(workspace.zoom.current!.appIdentifier, 'com.apple.Terminal');
      api.workspaceReply =
          '{"status":"success","zoom":{"app_identifier":"com.apple.Terminal","level":2}}';
      expect((await workspace.zoom.zoomIn()).zoom!.level, 2);
      expect(api.workspaceRequests.last, {
        'kind': 'workspace_zoom',
        'input_id': 1099511627780,
        'level': 1,
        'relative': true,
      });
      await workspace.zoom.restore();
      expect(api.workspaceRequests.last, {
        'kind': 'workspace_zoom',
        'input_id': 1099511627780,
        'level': 0,
        'relative': false,
      });
    },
  );

  test(
    'native scroll preserves phase order and legacy wheel commands',
    () async {
      final remote = session();
      addTearDown(remote.disposeStreams);
      remote.sendMouseWheel(1, -2, pixels: false);
      remote.sendScroll(0, 0, phase: ScrollPhase.began);
      remote.sendScroll(-0.25, 3.75, phase: ScrollPhase.changed);
      remote.sendScroll(0, 0, phase: ScrollPhase.ended);
      remote.sendScroll(0, 1.5, momentum: MomentumPhase.began);
      remote.sendScroll(0, 0.5, momentum: MomentumPhase.continued);
      remote.sendScroll(0, 0, momentum: MomentumPhase.ended);
      await remote.releaseAllKeys();
      final wheel = api.commands.where((command) => command.kind == 'wheel').toList();
      expect(
        wheel.map(
          (command) => (command.down, command.scrollPhase, command.momentumPhase),
        ),
        [
          (false, null, null),
          (true, 1, null),
          (true, 2, null),
          (true, 3, null),
          (true, null, 1),
          (true, null, 2),
          (true, null, 3),
        ],
      );
      expect((wheel[2].x, wheel[2].y), (-0.25, 3.75));
      expect((wheel.last.x, wheel.last.y), (0.0, 0.0));
    },
  );

  test(
    'native session has only a texture and preserves ordered key release',
    () async {
      final remote = session();
      addTearDown(remote.disposeStreams);
      expect(remote.textureId, 41);
      expect(remote.frames, isNull);
      expect(remote.latestFrame, isNull);
      final blocked = Completer<void>();
      api.handle = (command) =>
          command.kind == 'key' && command.down ? blocked.future : Future.value();
      remote.sendKey(0x70004, true);
      remote.sendKey(0x70004, false);
      final released = remote.releaseAllKeys();
      await Future<void>.delayed(Duration.zero);
      expect(api.commands.map((command) => command.kind), ['key']);
      blocked.complete();
      await released;
      expect(api.commands.map((command) => '${command.kind}:${command.down}'), [
        'key:true',
        'key:false',
        'release:false',
      ]);
      await remote.close();
      expect(remote.currentState.isClosed, isTrue);
      expect(remote.textureId, isNull);
      expect(api.commands.last.kind, 'close');
    },
  );

  test(
    'close reaches native once while earlier input is pending',
    () async {
      final remote = session();
      addTearDown(remote.disposeStreams);
      final input = Completer<void>();
      final close = Completer<void>();
      api.handle = (command) => command.kind == 'close' ? close.future : input.future;
      remote.sendKey(0x70004, true);
      remote.sendKey(0x70004, false);
      final release = remote.releaseAllKeys();
      await Future<void>.delayed(Duration.zero);
      expect(api.commands.map((command) => command.kind), ['key']);

      final closing = remote.close();
      expect(remote.close(), same(closing));
      expect(api.commands.map((command) => command.kind), ['key', 'close']);
      expect(remote.currentState.isClosed, isFalse);
      close.complete();
      await closing;
      expect(remote.currentState.isClosed, isTrue);

      input.completeError(const rust.BridgeError(code: 'network', message: 'Input cancelled'));
      await release;
      expect(api.commands.map((command) => command.kind), ['key', 'close']);
    },
  );

  test(
    'focus release is idempotent when native teardown wins the race',
    () async {
      final remote = session();
      addTearDown(remote.disposeStreams);
      api.handle = (command) async {
        throw const rust.BridgeError(
          code: 'closed',
          message: 'The session has closed',
        );
      };
      await remote.releaseAllKeys();
      expect(api.commands.single.kind, 'release');
    },
  );

  test('denied input never changes the local permission state', () async {
    final remote = session(inputAllowed: false);
    addTearDown(remote.disposeStreams);
    api.handle = (command) async {
      if (command.kind == 'view_only') {
        throw const rust.BridgeError(
          code: 'unsupported',
          message: 'Input permission was not granted',
        );
      }
    };
    remote.sendKey(0x70004, true);
    expect(api.commands, isEmpty);
    await expectLater(
      remote.setViewOnly(false),
      throwsA(
        isA<KdError>().having((error) => error.code, 'code', 'unsupported'),
      ),
    );
    expect(remote.viewOnly, isTrue);
  });
  test('health changes preserve their start time and close reasons', () async {
    final remote = session();
    addTearDown(remote.disposeStreams);
    expect(remote.health, same(remote));
    expect(remote.linkStatus, LinkStatus.good);
    final links = <LinkStatus>[];
    final inputs = <HostInputStatus>[];
    final linkSubscription = remote.linkStatusChanges.listen(links.add);
    final inputSubscription = remote.hostInputStatusChanges.listen(inputs.add);
    addTearDown(linkSubscription.cancel);
    addTearDown(inputSubscription.cancel);
    void health(String link, String input, [int? attempt]) {
      remote.handleEvent(
        rust.NativeEvent(
          kind: 'health',
          sessionId: 'session-one',
          operationId: '',
          peerId: '',
          permissions: const [],
          text: jsonEncode({'link': link, 'input': input, 'attempt': attempt}),
        ),
      );
    }

    health('stalled', 'accessibilityMissing');
    final since = remote.linkStatus.since;
    health('stalled', 'accessibilityMissing');
    health('reconnecting', 'secureDesktop', 1);
    final reconnectSince = remote.linkStatus.since;
    health('reconnecting', 'elevatedWindow', 2);
    expect(remote.linkStatus.since, reconnectSince);
    health('good', 'injectionFailed');
    health('good', 'ok');
    await Future<void>.delayed(Duration.zero);
    expect(since, isNotNull);
    expect(links.map((status) => status.health), [
      LinkHealth.stalled,
      LinkHealth.reconnecting,
      LinkHealth.reconnecting,
      LinkHealth.good,
    ]);
    expect(inputs.map((status) => status.issue), [
      HostInputIssue.accessibilityMissing,
      HostInputIssue.secureDesktop,
      HostInputIssue.elevatedWindow,
      HostInputIssue.injectionFailed,
      null,
    ]);
    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'closed',
        sessionId: 'session-one',
        operationId: '',
        peerId: '',
        permissions: [],
        text: KdErrorCode.disconnectedByHost,
      ),
    );
    expect(remote.currentState.closeReason, KdErrorCode.disconnectedByHost);
    expect(remote.currentState.closedBy, isNull);
  });

  test('a session ended by another controller names it', () {
    final remote = session();
    addTearDown(remote.disposeStreams);
    remote.handleEvent(
      const rust.NativeEvent(
        kind: 'closed',
        sessionId: 'session-one',
        operationId: '',
        peerId: '',
        permissions: [],
        text: '{"reason":"disconnected_by_participant","disconnected_by":"Phone"}',
      ),
    );
    expect(remote.currentState.closeReason, KdErrorCode.disconnectedByParticipant);
    expect(remote.currentState.closedBy, 'Phone');
  });

  test('macOS screen lock status can change independently from input health', () async {
    final remote = session();
    addTearDown(remote.disposeStreams);
    final locked = <bool?>[];
    final subscription = remote.macosScreenLockedChanges.listen(locked.add);
    addTearDown(subscription.cancel);

    void health([bool? screenLocked]) => remote.handleEvent(
      rust.NativeEvent(
        kind: 'health',
        sessionId: 'session-one',
        operationId: '',
        peerId: '',
        permissions: const [],
        text: jsonEncode({
          'link': 'good',
          'input': 'ok',
          'macosScreenLocked': ?screenLocked,
        }),
      ),
    );

    health();
    expect(remote.macosScreenLocked, isNull);
    health(true);
    expect(remote.macosScreenLocked, isTrue);
    health(true);
    health(false);
    expect(remote.macosScreenLocked, isFalse);
    health();

    await Future<void>.delayed(Duration.zero);
    expect(locked, [true, false, null]);
    expect(remote.hostInputStatus, const HostInputStatus.ok());
  });
}
