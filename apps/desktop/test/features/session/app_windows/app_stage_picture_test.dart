import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_picture.dart';

import '_seamless_harness.dart';

class _Stage extends SeamlessMac implements AppViewStagePresentation {
  final changes = StreamController<void>.broadcast(sync: true);
  AppViewStageFrame? frame;

  @override
  AppViewStageFrame? appStageFrame(int streamId) => streamId == 9 ? frame : null;

  @override
  Stream<void> get appStageFrameChanges => changes.stream;

  void show(int generation, Map<int, Rect> crops) {
    frame = AppViewStageFrame(
      textureId: 29,
      generation: generation,
      size: const Size(400, 200),
      crops: crops,
    );
    changes.add(null);
  }
}

void main() {
  testWidgets('windows use the crop paired with the submitted texture', (tester) async {
    final session = _Stage();
    addTearDown(session.changes.close);
    addTearDown(session.close);
    const first = Rect.fromLTWH(4, 20, 120, 100);
    const second = Rect.fromLTWH(140, 60, 130, 90);
    const next = Rect.fromLTWH(180, 22, 160, 100);
    const later = Rect.fromLTWH(30, 18, 180, 100);
    AppViewWindow window(int id, Rect crop, int generation) => AppViewWindow(
      windowId: id,
      kind: AppViewWindowKind.normal,
      widthPx: crop.width.toInt(),
      heightPx: crop.height.toInt(),
      stageCrop: crop,
      layoutGeneration: generation,
      streamId: 9,
    );
    Future<void> show(int generation) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (id, crop) in [
                (1, [first, next, later][generation - 1]),
                (2, second),
              ])
                SizedBox(
                  width: crop.width,
                  height: crop.height,
                  child: AppStageWindowPicture(
                    session: session,
                    window: window(id, crop, generation),
                    pixelRatio: 1,
                    cornerPx: 0,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    Iterable<AppWindowPicture> pictures() => tester.widgetList(find.byType(AppWindowPicture));
    session.show(1, {1: first, 2: second});
    await show(1);
    expect(pictures().map((picture) => picture.region), [first, second]);
    expect(tester.widgetList<Texture>(find.byType(Texture)).map((texture) => texture.textureId), [
      29,
      29,
    ]);
    await show(2);
    final held = pictures().first;
    expect(held.region, first);
    expect(held.stretch, const Offset(160 / 120, 1));
    session.show(2, {1: next, 2: second});
    await tester.pump();
    expect(pictures().first.region, next);
    session.show(3, {1: later, 2: second});
    await tester.pump();
    expect(pictures().first.region, later);
    expect(pictures().first.stretch, const Offset(160 / 180, 1));
    await show(3);
    expect(pictures().first.stretch, const Offset(1, 1));
    session.frame = null;
    session.changes.add(null);
    await tester.pump();
    expect(find.byType(Texture), findsNothing);
  });
}
