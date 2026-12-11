// Renders reference images of the loading screen that covers a session until its
// first picture: every step, a step that takes long, a session that is restored,
// and the moment the picture takes over. It only runs when KD_SHOT_DIR names a
// folder to write them to, and needs a system font with Chinese glyphs
// (KD_SHOT_FONT, default: a macOS one).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/session_loading.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '_shot_support.dart';

/// A stand-in for the picture of the other computer: a desktop with a window.
class _Desktop extends StatelessWidget {
  const _Desktop();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2B5876), Color(0xFF4E4376)],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            left: 90,
            top: 70,
            right: 150,
            bottom: 110,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFFF6F7F9),
                borderRadius: BorderRadius.circular(10),
                boxShadow: const [BoxShadow(blurRadius: 24, color: Color(0x55000000))],
              ),
              child: Column(
                children: [
                  Container(
                    height: 34,
                    decoration: const BoxDecoration(
                      color: Color(0xFFE4E7EC),
                      borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
                    ),
                  ),
                  for (var i = 0; i < 6; i++)
                    Container(
                      margin: EdgeInsets.fromLTRB(24, 16, 24 + 40.0 * (i % 3), 0),
                      height: 12,
                      decoration: BoxDecoration(
                        color: const Color(0xFFD5DAE2),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              margin: const EdgeInsets.only(bottom: 14),
              width: 320,
              height: 52,
              decoration: BoxDecoration(
                color: const Color(0x66FFFFFF),
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Host extends StatefulWidget {
  const _Host({required this.progress, required this.peer, this.onCancel, this.desktop = false});

  final SessionLoadProgress? progress;
  final String peer;
  final VoidCallback? onCancel;
  final bool desktop;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.desktop) const _Desktop() else const ColoredBox(color: Color(0xFF0B0D11)),
        SessionLoadingLayer(
          progress: widget.progress,
          peerName: widget.peer,
          onCancel: widget.onCancel,
        ),
      ],
    );
  }
}

/// Lets [by] pass in frames of 50 ms, as a window would draw them: the bricks
/// move frame by frame, and a single long pump would only draw the last one.
Future<void> _play(WidgetTester tester, Duration by) async {
  var left = by;
  while (left > Duration.zero) {
    final step = left > const Duration(milliseconds: 50) ? const Duration(milliseconds: 50) : left;
    await tester.pump(step);
    left -= step;
  }
}

void main() {
  setUpAll(loadShotFonts);

  const looks = [
    ('zh-light', Brightness.light, Locale('zh')),
    ('zh-dark', Brightness.dark, Locale('zh')),
    ('en-light', Brightness.light, Locale('en')),
    ('en-dark', Brightness.dark, Locale('en')),
  ];

  for (final (look, brightness, locale) in looks) {
    final peer = locale.languageCode == 'zh' ? '设计部的 MacBook' : 'Design Mac mini';
    final base = DateTime(2026, 12, 1, 10);

    Future<void> pumpLoading(
      WidgetTester tester,
      SessionLoadProgress? progress, {
      bool desktop = false,
      Duration play = const Duration(milliseconds: 2800),
      Duration waited = Duration.zero,
    }) async {
      shotSize(tester, const Size(960, 600));
      var now = base;
      SecondClock.source = () => now;
      addTearDown(() => SecondClock.source = DateTime.now);
      await tester.pumpWidget(
        shotApp(
          _Host(progress: progress, peer: peer, desktop: desktop, onCancel: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      now = base.add(waited);
      await _play(tester, play);
    }

    const connecting = SessionLoadProgress(stage: SessionLoadStage.connecting);

    testWidgets('loading steps $look', (tester) async {
      await pumpLoading(tester, connecting, play: const Duration(milliseconds: 450));
      await saveShot(tester, 'loading-0-bricks-falling-$look');
      await _play(tester, const Duration(milliseconds: 1300));
      await saveShot(tester, 'loading-0-bricks-flying-$look');
      await _play(tester, const Duration(milliseconds: 1500));
      await saveShot(tester, 'loading-1-connecting-$look');
      await tester.pumpWidget(
        shotApp(
          _Host(
            progress: const SessionLoadProgress(stage: SessionLoadStage.authenticating),
            peer: peer,
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _play(tester, const Duration(milliseconds: 1400));
      await saveShot(tester, 'loading-2-authenticating-$look');
      await tester.pumpWidget(
        shotApp(
          _Host(
            progress: const SessionLoadProgress(
              stage: SessionLoadStage.approval,
              approvalSeen: true,
            ),
            peer: peer,
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _play(tester, const Duration(milliseconds: 1400));
      await saveShot(tester, 'loading-3-approval-$look');
      await tester.pumpWidget(
        shotApp(
          _Host(
            progress: const SessionLoadProgress(
              stage: SessionLoadStage.picture,
              approvalSeen: true,
            ),
            peer: peer,
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _play(tester, const Duration(milliseconds: 1400));
      await saveShot(tester, 'loading-4-picture-$look');
    }, skip: !canShoot);

    testWidgets('loading steps that take long $look', (tester) async {
      await pumpLoading(
        tester,
        connecting,
        waited: const Duration(seconds: 14),
        play: const Duration(milliseconds: 2800),
      );
      await tester.pump(const Duration(seconds: 1));
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'loading-5-slow-connecting-$look');
      await pumpLoading(
        tester,
        const SessionLoadProgress(stage: SessionLoadStage.approval, approvalSeen: true),
        waited: const Duration(seconds: 32),
      );
      await tester.pump(const Duration(seconds: 1));
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'loading-6-slow-approval-$look');
      await pumpLoading(
        tester,
        const SessionLoadProgress(stage: SessionLoadStage.picture),
        waited: const Duration(seconds: 9),
      );
      await tester.pump(const Duration(seconds: 1));
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'loading-7-slow-picture-$look');
    }, skip: !canShoot);

    testWidgets('loading a session that is restored $look', (tester) async {
      await pumpLoading(
        tester,
        const SessionLoadProgress(stage: SessionLoadStage.connecting, reconnecting: true),
        desktop: true,
      );
      await saveShot(tester, 'loading-8-reconnecting-$look');
      await pumpLoading(
        tester,
        const SessionLoadProgress(stage: SessionLoadStage.link, reconnecting: true, attempt: 3),
        desktop: true,
        waited: const Duration(seconds: 13),
      );
      await tester.pump(const Duration(seconds: 1));
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'loading-9-link-reconnecting-$look');
    }, skip: !canShoot);

    testWidgets('loading gives way to the picture $look', (tester) async {
      await pumpLoading(
        tester,
        const SessionLoadProgress(stage: SessionLoadStage.picture),
        desktop: true,
      );
      await tester.pumpWidget(
        shotApp(
          _Host(progress: null, peer: peer, desktop: true),
          brightness: brightness,
          locale: locale,
        ),
      );
      await _play(tester, const Duration(milliseconds: 90));
      await saveShot(tester, 'loading-10-handoff-$look');
      await _play(tester, const Duration(milliseconds: 400));
      await saveShot(tester, 'loading-11-picture-$look');
    }, skip: !canShoot);
  }
}
