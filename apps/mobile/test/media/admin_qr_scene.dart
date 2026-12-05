import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/features/scan/scan_overlay.dart';
import 'package:kubedesk_mobile/features/scan/scan_page.dart';
import 'package:kubedesk_mobile/features/scan/scanner_backend.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/mobile_theme.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../../desktop/test/media/recorder.dart';
import '../../../desktop/test/media/signature_stage.dart';

/// Scenes for the website slot `admin-qr` and the README clip: the console
/// opened from outside the network shows only a code, the phone scans it and
/// asks twice, and the browser goes in.
void registerAdminQrScenes() {
  mediaScene(
    'admin-qr',
    stageSpec(const Duration(milliseconds: 15400), const Duration(milliseconds: 7400), touch: true),
    (run) => _adminQr(run, _long),
  );
  mediaScene(
    'admin-qr-short',
    stageSpec(const Duration(milliseconds: 8000), const Duration(milliseconds: 3400), touch: true),
    (run) => _adminQr(run, _short),
  );
}

/// Seconds into a scene at which each step starts.
class _Beats {
  const _Beats({
    this.codeShown,
    required this.phoneIn,
    required this.scanZoom,
    required this.scanned,
    this.sheetZoom,
    required this.approve,
    this.dialogZoom,
    required this.confirm,
    required this.wide,
    required this.phoneOut,
    required this.approved,
    this.approvedZoom,
    this.devices,
    this.pullOut,
  });

  /// When the page of the console changes from the password form of the inside
  /// network to the code; null where the scene starts with the code.
  final double? codeShown;
  final double phoneIn;

  /// The camera goes to the viewfinder; with no [sheetZoom] it stays on the
  /// whole phone for the sheet and the question as well.
  final double scanZoom;
  final double scanned;
  final double? sheetZoom;

  /// The finger touches Approve on the sheet.
  final double approve;
  final double? dialogZoom;

  /// The finger touches Approve in the question.
  final double confirm;

  /// The camera shows the whole stage.
  final double wide;
  final double phoneOut;

  /// The browser shows that the phone approved.
  final double approved;
  final double? approvedZoom;
  final double? devices;
  final double? pullOut;
}

const _long = _Beats(
  codeShown: 1.35,
  phoneIn: 3.6,
  scanZoom: 4.4,
  scanned: 5.7,
  sheetZoom: 6.0,
  approve: 8.1,
  dialogZoom: 8.25,
  confirm: 9.7,
  wide: 10.0,
  phoneOut: 10.6,
  approved: 10.9,
  approvedZoom: 11.3,
  devices: 13.2,
  pullOut: 13.5,
);

const _short = _Beats(
  phoneIn: 0.6,
  scanZoom: 1.2,
  scanned: 2.5,
  approve: 4.3,
  confirm: 5.3,
  wide: 5.6,
  phoneOut: 6.0,
  approved: 6.1,
);

const _phoneSize = Size(320, 640);
const _bezel = 8.0;
const _browserWidth = 736.0;
const _chromeHeight = 42.0;
const _address = 'server.desk.usekube.com/admin';
const _agent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/126.0.0.0 Safari/537.36';

/// The same account as the one the console of the pictures is signed in to,
/// as an administrator the server trusts.
class _AdminClient extends MockKubeDeskClient {
  _AdminClient({required super.options, required this.name});

  final String name;

  @override
  AccountUser? get currentUser => AccountUser(
    id: 'user-admin',
    username: MockDemo.mia.username,
    displayName: name,
    isAdmin: true,
    totpEnabled: true,
    adminTrusted: true,
  );
}

/// A scanner whose picture is a photograph of the screen with the code, held a
/// little unsteadily, that comes into focus.
class _StageScanner extends QrScannerBackend {
  _StageScanner(this.photo, this.clock);

  final ui.Image photo;
  final ValueListenable<double> clock;
  late final _emitter = StreamController<String>.broadcast();

  void emit(String text) => _emitter.add(text);

  @override
  ScannerStatus get status => ScannerStatus.ready;
  @override
  bool get torchSupported => false;
  @override
  bool get torchOn => false;
  @override
  Stream<String> get codes => _emitter.stream;
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> setTorch({required bool on}) async {}

  @override
  Widget buildPreview(BuildContext context) =>
      _CameraPhoto(photo: photo, clock: clock, pad: MediaQuery.paddingOf(context));

  @override
  void dispose() {
    unawaited(_emitter.close());
    super.dispose();
  }
}

class _CameraPhoto extends StatelessWidget {
  const _CameraPhoto({required this.photo, required this.clock, required this.pad});

  final ui.Image photo;
  final ValueListenable<double> clock;
  final EdgeInsets pad;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: clock,
    builder: (context, seconds, _) {
      // Out of focus when the phone is raised, sharp a moment later.
      final blur = 5.5 * (1 - Curves.easeOut.transform(((seconds - 0.2) / 1.1).clamp(0.0, 1.0)));
      return ImageFiltered(
        enabled: blur > 0.05,
        imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: CustomPaint(
          size: Size.infinite,
          painter: _PhotoPainter(photo, pad, seconds),
        ),
      );
    },
  );
}

class _PhotoPainter extends CustomPainter {
  _PhotoPainter(this.photo, this.pad, this.seconds);

  final ui.Image photo;
  final EdgeInsets pad;
  final double seconds;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF14171C));
    final hole = viewfinderRect(size, pad);
    // The code of the page is at (0.743, 0.444) of the picture and 0.19 of its width.
    final width = hole.width * 0.8 / 0.19;
    final height = width * photo.height / photo.width;
    final sway = Offset(math.sin(seconds * 1.9) * 3.2, math.cos(seconds * 1.4) * 2.4);
    canvas
      ..save()
      ..translate(hole.center.dx + sway.dx, hole.center.dy + sway.dy)
      ..rotate(-0.045 + math.sin(seconds * 1.1) * 0.01)
      ..drawImageRect(
        photo,
        Offset.zero & Size(photo.width.toDouble(), photo.height.toDouble()),
        Rect.fromLTWH(-0.743 * width, -0.444 * height, width, height),
        Paint()..filterQuality = FilterQuality.medium,
      )
      ..restore();
    // The edge of the lens: darker at the corners.
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.radial(
          size.center(Offset.zero),
          size.longestSide * 0.62,
          const [Color(0x00000000), Color(0x66000000)],
          const [0.55, 1],
        ),
    );
  }

  @override
  bool shouldRepaint(_PhotoPainter old) => old.seconds != seconds || old.photo != photo;
}

/// A page of the console, as a browser shows it.
class _BrowserWindow extends StatelessWidget {
  const _BrowserWindow({
    required this.pages,
    required this.page,
    required this.outside,
    required this.chip,
    required this.dim,
  });

  final List<ui.Image> pages;
  final ValueListenable<double> page;
  final ValueListenable<bool> outside;
  final (String, String) chip;
  final ValueListenable<double> dim;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = Theme.of(context).textTheme;
    final pageHeight = _browserWidth * pages.first.height / pages.first.width;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: stageShadows(dark: dark),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: _browserWidth,
          height: _chromeHeight + pageHeight,
          child: Stack(
            children: [
              Column(
                children: [
                  Container(
                    height: _chromeHeight,
                    color: dark ? const Color(0xFF262B34) : const Color(0xFFE7EAF1),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      children: [
                        for (final color in const [0xFFFF5F57, 0xFFFEBC2E, 0xFF28C840])
                          Container(
                            width: 11,
                            height: 11,
                            margin: const EdgeInsets.only(right: 7),
                            decoration: BoxDecoration(color: Color(color), shape: BoxShape.circle),
                          ),
                        const SizedBox(width: 18),
                        Expanded(
                          child: Container(
                            height: 26,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: dark ? const Color(0xFF14171C) : Colors.white,
                              borderRadius: BorderRadius.circular(13),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.lock_outline_rounded,
                                  size: 13,
                                  color: dark ? Colors.white54 : const Color(0xFF6B7380),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _address,
                                  style: text.bodySmall!.copyWith(
                                    fontSize: 12,
                                    color: dark ? Colors.white70 : const Color(0xFF3B424E),
                                  ),
                                ),
                                const Spacer(),
                                _NetworkChip(outside: outside, labels: chip),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 56),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: _browserWidth,
                    height: pageHeight,
                    child: ValueListenableBuilder<double>(
                      valueListenable: page,
                      builder: (context, value, _) {
                        final from = value.floor().clamp(0, pages.length - 1);
                        final to = value.ceil().clamp(0, pages.length - 1);
                        Widget picture(ui.Image image) => RawImage(
                          image: image,
                          width: _browserWidth,
                          height: pageHeight,
                          fit: BoxFit.fill,
                          filterQuality: FilterQuality.medium,
                        );
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            picture(pages[from]),
                            if (to != from)
                              Opacity(opacity: value - from, child: picture(pages[to])),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: ValueListenableBuilder<double>(
                    valueListenable: dim,
                    builder: (context, value, _) =>
                        ColoredBox(color: Color.fromRGBO(10, 16, 36, 0.5 * value)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Says from which side of the network the console was opened.
class _NetworkChip extends StatelessWidget {
  const _NetworkChip({required this.outside, required this.labels});

  final ValueListenable<bool> outside;
  final (String, String) labels;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: outside,
    builder: (context, isOutside, _) {
      final color = isOutside ? const Color(0xFFB45309) : const Color(0xFF0F7752);
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        child: Container(
          key: ValueKey(isOutside),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(
            isOutside ? labels.$2 : labels.$1,
            style: Theme.of(context).textTheme.labelSmall!.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: 11,
            ),
          ),
        ),
      );
    },
  );
}

/// The phone: a bezel around the app, which has a navigator of its own so
/// that its sheets stay on the phone.
class _Phone extends StatelessWidget {
  const _Phone({required this.navigatorKey, required this.home, required this.locale});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget home;
  final Locale locale;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final base = MediaQuery.of(context);
    const inset = EdgeInsets.only(top: 34, bottom: 18);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF0C0E12),
        borderRadius: BorderRadius.circular(46),
        border: Border.all(color: const Color(0xFF3A3F49), width: 1.5),
        boxShadow: stageShadows(dark: dark),
      ),
      child: Padding(
        padding: const EdgeInsets.all(_bezel),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(38),
          child: SizedBox.fromSize(
            size: _phoneSize,
            child: MediaQuery(
              data: base.copyWith(
                size: _phoneSize,
                padding: inset,
                viewPadding: inset,
                viewInsets: EdgeInsets.zero,
              ),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: MaterialApp(
                      debugShowCheckedModeBanner: false,
                      navigatorKey: navigatorKey,
                      theme: Theme.of(context),
                      locale: locale,
                      supportedLocales: AppLocalizations.supportedLocales,
                      localizationsDelegates: AppLocalizations.localizationsDelegates,
                      home: home,
                    ),
                  ),
                  const Positioned(top: 10, left: 0, right: 0, child: _StatusBar()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The clock and the battery of the phone, and the camera cut-out.
class _StatusBar extends StatelessWidget {
  const _StatusBar();

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: SizedBox(
      height: 16,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 74,
            height: 20,
            decoration: BoxDecoration(
              color: const Color(0xFF0C0E12),
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          Positioned(
            left: 26,
            child: Text(
              '10:08',
              style: Theme.of(context).textTheme.labelMedium!.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
          const Positioned(
            right: 24,
            child: Row(
              children: [
                Icon(Icons.signal_cellular_alt_rounded, size: 13, color: Colors.white),
                SizedBox(width: 3),
                Icon(Icons.battery_5_bar_rounded, size: 14, color: Colors.white),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

Future<ui.Image> _decode(WidgetTester tester, String path) async {
  late ui.Image image;
  await tester.runAsync(() async {
    final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
    image = (await codec.getNextFrame()).image;
    codec.dispose();
  });
  addTearDown(image.dispose);
  return image;
}

double _ramp(double seconds, double from, double to, [Curve curve = Curves.easeInOut]) =>
    curve.transform(((seconds - from) / (to - from)).clamp(0.0, 1.0));

Future<void> _adminQr(MediaRecorder run, _Beats beats) async {
  final zh = run.locale.languageCode == 'zh';
  final folder = '${Platform.environment['KD_MEDIA_ASSETS']}/admin-login/${run.locale.languageCode}-light';
  // The pages of the console, in the order they are shown.
  final pages = [
    await _decode(run.tester, '$folder/login-password.png'),
    await _decode(run.tester, '$folder/login-qr.png'),
    await _decode(run.tester, '$folder/login-qr-approved.png'),
    await _decode(run.tester, '$folder/login-qr-devices.png'),
  ];

  // The phone belongs to the administrator who signed in to the console.
  final options = run.demoOptions(DevicePlatform.android);
  final client = _AdminClient(options: options, name: zh ? MockDemo.mia.zh : MockDemo.mia.en);
  KubeDeskClient.instance = client;
  addTearDown(client.dispose);
  final starting = client.start(dataDir: '.');
  await run.tester.pump(options.stepDelay);
  await starting;
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  MobilePrefs.instance = MobilePrefs();

  // What drives the stage: the clock of the scene, and the values the clock
  // gives to the page of the console, the phone and the dimming of the browser.
  final seconds = ValueNotifier<double>(0);
  final page = ValueNotifier<double>(beats.codeShown == null ? 1 : 0);
  final outside = ValueNotifier<bool>(beats.codeShown == null);
  final enter = ValueNotifier<double>(0);
  final dim = ValueNotifier<double>(0);
  addTearDown(() {
    seconds.dispose();
    page.dispose();
    outside.dispose();
    enter.dispose();
    dim.dispose();
  });
  final scanner = _StageScanner(pages[1], seconds);
  final phoneNavigator = GlobalKey<NavigatorState>();
  final browserKey = GlobalKey();
  final phoneKey = GlobalKey();

  final browserLeft = (kStageSize.width - _browserWidth) / 2;
  final browserTop =
      (kStageSize.height - _chromeHeight - _browserWidth * pages.first.height / pages.first.width) / 2;
  final phoneBox = Size(_phoneSize.width + 2 * _bezel, _phoneSize.height + 2 * _bezel);
  final phoneTop = (kStageSize.height - phoneBox.height) / 2;

  // A question the phone asks in a dialog is shown by the stage, which is wider
  // than the phone: the insets of the view narrow it to the width of the phone.
  final inset = (kStageSize.width - (_phoneSize.width - 48)) / 2 - 24;
  run.tester.view.viewInsets = FakeViewPadding(left: inset * kStageRatio, right: inset * kStageRatio);
  addTearDown(run.tester.view.resetViewInsets);
  final base = run.dark ? KdTheme.dark() : KdTheme.light();
  final stage = Stack(
    fit: StackFit.expand,
    clipBehavior: Clip.none,
    children: [
      const StageBackdrop(),
      Positioned(
        left: browserLeft,
        top: browserTop,
        child: KeyedSubtree(
          key: browserKey,
          child: _BrowserWindow(
            pages: pages,
            page: page,
            outside: outside,
            chip: zh ? ('内网访问', '外网访问') : ('Inside the network', 'Outside the network'),
            dim: dim,
          ),
        ),
      ),
      ValueListenableBuilder<double>(
        valueListenable: enter,
        builder: (context, value, child) => Positioned(
          left: (kStageSize.width - phoneBox.width) / 2,
          top: phoneTop + (1 - value) * (kStageSize.height - phoneTop + 24),
          child: child!,
        ),
        child: KeyedSubtree(
          key: phoneKey,
          child: _Phone(
            navigatorKey: phoneNavigator,
            locale: run.locale,
            home: const HomeGate(),
          ),
        ),
      ),
    ],
  );
  await run.mount(
    stage,
    theme: mobileTheme(base),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
  );
  await run.tester.pump(const Duration(milliseconds: 300));

  // The scanner is open on the phone before it comes in.
  unawaited(
    phoneNavigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => ScanPage(intent: ScanIntent.login, backendFactory: () => scanner),
      ),
    ),
  );
  await run.tester.pump(const Duration(milliseconds: 500));
  final payload = MockQr.loginPayload(
    requestId: 'req-demo',
    serverAddress: 'https://${MockDemo.serverHost}',
    clientLabel: 'Chrome on macOS',
    isAdmin: true,
    clientIp: '203.0.113.42',
    userAgent: _agent,
  );

  Rect browserRect() => run.tester.getRect(find.byKey(browserKey));
  Rect phoneRect() => run.tester.getRect(find.byKey(phoneKey));
  Duration length(double value) => Duration(microseconds: (value * 1000000).round());

  final camera = CameraCues(run);
  // The values that follow the clock.
  var scannedAlready = false;
  run.beforeFrame = () {
    final now = run.elapsed.inMicroseconds / 1000000;
    seconds.value = math.max(0, now - beats.phoneIn);
    if (beats.codeShown case final shown?) {
      page.value = _ramp(now, shown, shown + 0.4);
      outside.value = now >= shown + 0.05;
    }
    // The console notices the approval a moment after the phone gave it.
    if (now >= beats.approved) page.value = 1 + _ramp(now, beats.approved, beats.approved + 0.25);
    if (beats.devices case final devices? when now >= devices) {
      page.value = 2 + _ramp(now, devices, devices + 0.5);
    }
    enter.value =
        _ramp(now, beats.phoneIn, beats.phoneIn + 0.9, Curves.easeOutCubic) -
        _ramp(now, beats.phoneOut, beats.phoneOut + 0.8, Curves.easeInCubic);
    dim.value = enter.value;
    if (!scannedAlready && now >= beats.scanned) {
      scannedAlready = true;
      scanner.emit(payload);
    }
    camera.fire();
  };

  // The camera: the code of the page, the phone, the sheet, the question, the
  // browser that was told, and the whole stage again.
  if (beats.codeShown case final shown?) {
    camera.at(shown + 0.25, () {
      final rect = browserRect();
      final area = Rect.fromLTWH(
        rect.left + rect.width * 0.57,
        rect.top + _chromeHeight + (rect.height - _chromeHeight) * 0.14,
        rect.width * 0.36,
        (rect.height - _chromeHeight) * 0.74,
      );
      run.camera.focusRect(
        () => area,
        zoom: 1.75,
        duration: length(0.9),
        dim: 0.36,
        vignette: 0.1,
        blur: 1.5,
      );
    });
    camera.at(beats.phoneIn - 0.1, () => run.camera.reset(duration: length(0.8)));
  }
  camera.at(beats.scanZoom, () {
    final phone = phoneRect();
    if (beats.sheetZoom == null) {
      run.camera.focusRect(
        () => Rect.fromLTWH(phone.left - 6, phone.top + 80, phone.width + 12, 566),
        zoom: 1.25,
        duration: length(0.9),
        dim: 0.34,
        vignette: 0.1,
        blur: 1.6,
      );
    } else {
      run.camera.focusRect(
        () => Rect.fromCenter(
          center: Offset(phone.center.dx, phone.top + 190),
          width: phone.width,
          height: 300,
        ),
        zoom: 1.9,
        duration: length(0.9),
        dim: 0.34,
        vignette: 0.1,
        blur: 1.6,
      );
    }
  });
  if (beats.sheetZoom case final at?) {
    camera.at(at, () {
      final phone = phoneRect();
      run.camera.focusRect(
        () => Rect.fromLTWH(phone.left - 6, phone.top + 80, phone.width + 12, 566),
        zoom: 1.25,
        duration: length(0.9),
        dim: 0.34,
        vignette: 0.1,
        blur: 1.6,
      );
    });
  }
  if (beats.dialogZoom case final at?) {
    camera.at(at, () {
      run.camera.focusRect(
        () => Rect.fromCenter(center: kStageSize.center(Offset.zero), width: 330, height: 260),
        zoom: 2.0,
        duration: length(0.75),
        dim: 0.34,
        vignette: 0.1,
        blur: 1.6,
      );
    });
  }
  camera.at(beats.wide, () => run.camera.reset(duration: length(0.9)));
  if (beats.approvedZoom case final at?) {
    camera.at(at, () {
      // The message of the page, in the column where the code was.
      final rect = browserRect();
      final area = Rect.fromLTWH(
        rect.left + rect.width * 0.57,
        rect.top + _chromeHeight + (rect.height - _chromeHeight) * 0.14,
        rect.width * 0.36,
        (rect.height - _chromeHeight) * 0.74,
      );
      run.camera.focusRect(
        () => area,
        zoom: 1.75,
        duration: length(0.9),
        dim: 0.3,
        vignette: 0.1,
        blur: 1.4,
      );
    });
  }
  if (beats.pullOut case final at?) {
    camera.at(at, () => run.camera.reset(duration: length(0.95)));
  }

  // The scene: the fingers.
  Future<void> tap(Finder target) async {
    await run.place(run.tester.getCenter(target));
    await run.wait(const Duration(milliseconds: 250));
    await run.click();
  }

  await run.place(const Offset(560, 350));
  await run.until(beats.approve - 0.25);
  final l = AppLocalizations.of(run.tester.element(find.byType(ScanPage)));
  final approveButton = find.widgetWithText(FilledButton, l.scanAdminApprove);
  expect(approveButton, findsOneWidget);
  await tap(approveButton);
  await run.until(beats.confirm - 0.25);
  final dialog = find.descendant(
    of: find.byType(KdDialog),
    matching: find.widgetWithText(FilledButton, l.scanAdminApprove),
  );
  expect(dialog, findsOneWidget);
  await tap(dialog);
  await run.until((beats.pullOut ?? beats.approved) + 1.9);
}
