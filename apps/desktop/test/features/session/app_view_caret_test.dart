import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_streams.dart';

import '_harness.dart';
import 'app_windows/_app_view_input_fake.dart';

class _Session extends FakeRemoteSession implements AppViewInputAccess {
  _Session()
    : super(displays: const [RemoteDisplay(id: 91, name: 'App', width: 1000, height: 400)]);

  @override
  final FakeAppViewInput appViewInput = FakeAppViewInput();
}

void main() {
  for (final appViewId in [0, 7]) {
    testWidgets('app view $appViewId uses its own caret when the local window resizes', (
      tester,
    ) async {
      final session = _Session();
      addTearDown(session.appViewInput.dispose);
      final live = SessionLive(session);
      addTearDown(live.dispose);
      final size = ValueNotifier(const Size(500, 400));
      addTearDown(size.dispose);
      await pumpSession(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 20, top: 10),
            child: ValueListenableBuilder(
              valueListenable: size,
              builder: (context, value, child) => SizedBox.fromSize(size: value, child: child),
              child: RemoteVideoView(
                session: session,
                live: live,
                displayId: 91,
                remoteApp: true,
                appViewId: appViewId,
              ),
            ),
          ),
        ),
        controls: FakeWindowControls(),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final ime = tester.testTextInput;
      expect(ime.hasAnyClients, isTrue);
      session.appViewInput.carets.value = {
        appViewId: (displayId: 91, windowId: 51, rect: const Rect.fromLTWH(200, 80, 8, 32)),
        8: (displayId: 92, windowId: 61, rect: const Rect.fromLTWH(800, 50, 8, 32)),
      };
      await tester.pump();
      Object? geometry(String method) =>
          ime.log.lastWhere((call) => call.method == method).arguments;
      expect(geometry('TextInput.setMarkedTextRect'), {
        'x': 100,
        'y': 140,
        'width': 4,
        'height': 16,
      });
      final transform = geometry('TextInput.setEditableSizeAndTransform') as Map;
      expect(transform['width'], 500);
      expect(transform['height'], 400);
      expect(transform['transform'].sublist(12, 14), [20, 10]);

      size.value = const Size(750, 400);
      await tester.pump();
      expect(geometry('TextInput.setMarkedTextRect'), {
        'x': 150,
        'y': 110,
        'width': 6,
        'height': 24,
      });
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
