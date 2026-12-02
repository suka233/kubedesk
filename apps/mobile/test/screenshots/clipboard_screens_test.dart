// Renders reference images of the phone's clipboard sync with the mock session: the note after
// something arrived, the toolbar button and what it says, the switch with its explanation, and
// the note about content that cannot be synced. It only runs when KD_SHOT_DIR names a folder to
// write them to, and needs a system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_clipboard.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../support/harness.dart';

final _shot = Platform.environment['KD_SHOT_DIR'];
final _fontPath =
    Platform.environment['KD_SHOT_FONT'] ?? '/System/Library/Fonts/STHeiti Medium.ttc';
final _boundary = GlobalKey();

const _imagesChannel = MethodChannel('com.usekube.kubedesk/clipboard_images');

Duration ms(int v) => Duration(milliseconds: v);

Future<void> _save(WidgetTester tester, String name) async {
  await tester.pump();
  // Pictures are decoded off the frame loop; give them a moment, then draw again.
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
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

/// The phone's system clipboard as plain variables.
class _Phone {
  _Phone(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          text = (call.arguments as Map)['text'] as String?;
        case 'Clipboard.getData':
          return text == null ? null : <String, Object?>{'text': text};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_imagesChannel, (call) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      messenger.setMockMethodCallHandler(_imagesChannel, null);
    });
  }

  String? text;
}

/// A session whose other side copied files, which cannot be synced.
class _FilesSession extends MockRemoteSession {
  _FilesSession()
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );

  final _FilesClipboard filesClipboard = _FilesClipboard();

  @override
  MockClipboardSync get clipboard => filesClipboard;
}

class _FilesClipboard extends MockClipboardSync {
  _FilesClipboard() : super(appManaged: true);

  final _events = StreamController<ClipboardEvent>.broadcast();
  ClipboardEvent? _last;

  @override
  Stream<ClipboardEvent> get events => _events.stream;

  @override
  ClipboardEvent? get last => _last ?? super.last;

  void simulateFiles() {
    final event = ClipboardEvent(
      direction: ClipboardDirection.received,
      kind: ClipboardKind.files,
      summary: 'Unsupported content',
      at: DateTime.now(),
      supported: false,
    );
    _last = event;
    _events.add(event);
  }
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

  setUp(() {
    // Android 12: the system says nothing about a copy, so the note is the app's.
    androidSdkProbe = () async => 32;
  });
  tearDown(() => androidSdkProbe = readAndroidSdk);

  Future<MockRemoteSession> start(
    WidgetTester tester, {
    required LanguageSetting language,
    required ThemeSetting theme,
    MockRemoteSession? session,
    Size size = const Size(390, 844),
    bool syncOff = false,
    DevicePlatform platform = DevicePlatform.android,
  }) async {
    skipSessionCoach();
    final s =
        session ??
        MockRemoteSession(
          options: MockOptions.test(platform: platform),
          sessionId: 's1',
          peerId: 'office-pc',
          peerName: 'Office PC',
        );
    addTearDown(s.close);
    // The user switched sync off for this device earlier: it does not switch on by itself.
    final prefs = MobilePrefs();
    if (syncOff) await prefs.setClipboardOff('office-pc', true);
    await pumpMobileApp(
      tester,
      const SizedBox.shrink(),
      prefs: prefs,
      settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
      devicePixelRatio: 2,
      size: size,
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
    return s;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(ms(20));
    }
    await tester.pump(ms(350));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(ms(1500));
  }

  Future<void> openRow(WidgetTester tester, LanguageSetting language, {double extra = 220}) async {
    await tester.tap(find.byTooltip(language == LanguageSetting.zh ? '更多' : 'More'));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('session-clipboard-row'));
    await tester.dragUntilVisible(row, find.byType(ListView).first, const Offset(0, -80));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, Offset(0, -extra));
    await tester.pumpAndSettle();
  }

  const looks = [
    ('light-zh', LanguageSetting.zh, ThemeSetting.light),
    ('dark-en', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    final zh = language == LanguageSetting.zh;

    testWidgets('a copy from the other computer arrives $look', (tester) async {
      _Phone(tester);
      final s = await start(tester, language: language, theme: theme);
      s.clipboard.simulateReceived('Quarterly numbers: see the attached sheet');
      await settle(tester);
      await _save(tester, 'received-note-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the toolbar button $look', (tester) async {
      final phone = _Phone(tester)..text = 'Meeting at 15:00, room 4';
      final s = await start(tester, language: language, theme: theme, syncOff: true);
      await _save(tester, 'toolbar-sync-off-$look');
      // Sync is off: the button says where to turn it on.
      await tester.tap(find.byKey(const ValueKey('toolbar-send-clipboard')));
      await settle(tester);
      await _save(tester, 'toolbar-sync-off-note-$look');
      await tester.pump(ms(6000));
      await tester.pump(ms(500));

      await s.clipboard.setEnabled(true);
      await tester.pump();
      await _save(tester, 'toolbar-ready-$look');
      await tester.tap(find.byKey(const ValueKey('toolbar-send-clipboard')));
      await settle(tester);
      await _save(tester, 'toolbar-sent-$look');
      expect(phone.text, isNotNull);
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the toolbar on a small phone, zoomed $look', (tester) async {
      _Phone(tester);
      await start(
        tester,
        language: language,
        theme: theme,
        size: const Size(320, 640),
      );
      final a = await tester.startGesture(const Offset(130, 300), pointer: 1);
      final b = await tester.startGesture(const Offset(190, 300), pointer: 2);
      for (var i = 0; i < 8; i++) {
        await a.moveBy(const Offset(-10, 0));
        await b.moveBy(const Offset(10, 0));
      }
      await a.up();
      await b.up();
      await tester.pump(ms(400));
      await _save(tester, 'toolbar-small-phone-$look');
      await finish(tester);
    }, skip: !canShoot);

    testWidgets('the switch is off $look', (tester) async {
      _Phone(tester);
      await start(tester, language: language, theme: theme, syncOff: true);
      await openRow(tester, language);
      await _save(tester, 'switch-off-$look');
      await finish(tester);
    }, skip: !canShoot);

    for (final (name, platform, target) in [
      ('android', DevicePlatform.android, TargetPlatform.android),
      ('ios', DevicePlatform.ios, TargetPlatform.iOS),
    ]) {
      testWidgets('the switch is on, with the last item, $name $look', (tester) async {
        debugDefaultTargetPlatformOverride = target;
        try {
          _Phone(tester);
          final s = await start(tester, language: language, theme: theme, platform: platform);
          s.clipboard.simulateReceived('Quarterly numbers: see the attached sheet');
          await settle(tester);
          await tester.pump(ms(6000));
          await tester.pump(ms(500));
          await openRow(tester, language);
          await _save(tester, 'switch-on-$name-$look');
          await finish(tester);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }, skip: !canShoot);
    }

    testWidgets('the other side copied files $look', (tester) async {
      _Phone(tester);
      final s = _FilesSession();
      await start(tester, language: language, theme: theme, session: s);
      await s.clipboard.setEnabled(true);
      s.filesClipboard.simulateFiles();
      await settle(tester);
      await _save(tester, 'files-note-$look');
      await tester.pump(ms(6000));
      await tester.pump(ms(500));
      await openRow(tester, language, extra: 120);
      expect(find.text(zh ? '这个内容无法复制' : 'This can’t be copied'), findsOneWidget);
      await _save(tester, 'files-switch-$look');
      await finish(tester);
    }, skip: !canShoot);
  }
}
