// Renders reference images of the codec row of the options sheet on a phone: the row among the
// picture settings, the choices with the codec in use, the pick that the other computer can only
// use from the next connection (the toast over the picture), and the choices for a single codec.
// It only runs when KD_SHOT_DIR names a folder to write them to, and needs a system font with
// Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../support/harness.dart';

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

Future<void> _save(WidgetTester tester, String name) async {
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: tester.view.devicePixelRatio);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shot/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// Buttons take their text style without a font family, which in a test is a font with no
/// letters in it at all; give them the one that was loaded.
class _ButtonFonts extends StatelessWidget {
  const _ButtonFonts({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    ButtonStyle? withFont(ButtonStyle? style) => style?.copyWith(
      textStyle: WidgetStatePropertyAll(theme.textTheme.labelLarge!.copyWith(fontFamily: 'Roboto')),
    );
    return Theme(
      data: theme.copyWith(
        snackBarTheme: theme.snackBarTheme.copyWith(
          contentTextStyle: theme.snackBarTheme.contentTextStyle?.copyWith(fontFamily: 'Roboto'),
        ),
        textButtonTheme: TextButtonThemeData(style: withFont(theme.textButtonTheme.style)),
        filledButtonTheme: FilledButtonThemeData(style: withFont(theme.filledButtonTheme.style)),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: withFont(theme.outlinedButtonTheme.style),
        ),
      ),
      child: child,
    );
  }
}

/// A phone whose host offers one codec only.
class _SingleCodecSession extends MockRemoteSession {
  _SingleCodecSession()
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's2',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );

  @override
  List<VideoCodec> get availableVideoCodecs => const [VideoCodec.vp9];
}

void main() {
  final canShoot = _shot != null && File(_fontPath).existsSync();

  setUpAll(() async {
    if (!canShoot) return;
    final bytes = ByteData.sublistView(File(_fontPath).readAsBytesSync());
    // The app theme asks for the platform fonts; lend them a font that has
    // Chinese glyphs so the text in the image can be read.
    for (final family in [
      'Roboto',
      'FlutterTest',
      '.AppleSystemUIFont',
      '.SF UI Text',
      '.SF Pro Text',
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
      'Menlo',
      'SF Mono',
      'Roboto Mono',
    ]) {
      final font = FontLoader(family)..addFont(Future.value(bytes));
      await font.load();
    }
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  Future<MockRemoteSession> start(
    WidgetTester tester, {
    required LanguageSetting language,
    required ThemeSetting theme,
    MockRemoteSession? session,
    bool legacy = false,
  }) async {
    skipSessionCoach();
    final s =
        session ??
        MockRemoteSession(
          options: MockOptions.test(
            platform: DevicePlatform.android,
            videoCodecSwitch: !legacy,
          ),
          sessionId: 's1',
          peerId: 'office-pc',
          peerName: 'Office PC',
        );
    addTearDown(s.close);
    await pumpMobileApp(
      tester,
      const SizedBox.shrink(),
      prefs: MobilePrefs(),
      settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
      devicePixelRatio: 2,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundary,
        child: KdApp(
          home: _ButtonFonts(child: SessionPage(session: s)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(language == LanguageSetting.zh ? '更多' : 'More'));
    await tester.pumpAndSettle();
    return s;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1500));
  }

  const looks = [
    ('light-zh', LanguageSetting.zh, ThemeSetting.light),
    ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    final zh = language == LanguageSetting.zh;
    final row = find.byKey(const ValueKey('session-codec'));

    Future<void> openChoices(WidgetTester tester) async {
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    String label(String zhText, String enText) => zh ? zhText : enText;

    testWidgets('the row of the options sheet $look', (tester) async {
      await start(tester, language: language, theme: theme);
      await _save(tester, 'mobile-codec-row-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the choices $look', (tester) async {
      await start(tester, language: language, theme: theme);
      await openChoices(tester);
      await _save(tester, 'mobile-codec-choices-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the row after a pick that took over $look', (tester) async {
      await start(tester, language: language, theme: theme);
      await openChoices(tester);
      await tester.tap(find.text('VP9'));
      await tester.pumpAndSettle();
      await _save(tester, 'mobile-codec-row-picked-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the pick that applies from the next connection $look', (tester) async {
      await start(tester, language: language, theme: theme, legacy: true);
      await openChoices(tester);
      await _save(tester, 'mobile-codec-choices-legacy-$look');
      await tester.tap(find.text('VP9'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await _save(tester, 'mobile-codec-next-connection-$look');
      await tester.pump(const Duration(seconds: 4));
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('a single codec $look', (tester) async {
      await start(
        tester,
        language: language,
        theme: theme,
        session: _SingleCodecSession(),
      );
      await openChoices(tester);
      expect(find.text(label('自动', 'Auto')), findsWidgets);
      await _save(tester, 'mobile-codec-single-$look');
      await finish(tester);
    }, skip: !canShoot);
  }
}
