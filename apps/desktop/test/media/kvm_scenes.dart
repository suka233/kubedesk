import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_hub.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_layout_editor.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_members.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import 'kvm_stage.dart';
import 'recorder.dart';
import 'remote_app_demo.dart';
import 'scene_support.dart';
import 'signature_stage.dart';

/// Scenes for the website slot `kvm` and the README clip: the pointer leaves the screen of
/// the Windows computer at its right edge and is on the Mac; the keyboard goes with it; the
/// pointer goes back.
void registerKvmScenes() {
  mediaScene('kvm', stageSpec(_long.total, _long.poster), (run) => _kvm(run, _long));
  mediaScene('kvm-short', stageSpec(_short.total, _short.poster), (run) => _kvm(run, _short));
}

/// When each part of a recording starts, in seconds.
class _Plan {
  const _Plan({
    this.layoutShot,
    this.layoutDrag = 0,
    this.layoutUntil = 0,
    required this.cross,
    required this.crossFor,
    required this.click,
    required this.type,
    required this.typeFor,
    required this.back,
    required this.backFor,
    required this.reset,
    required this.caption,
    required this.totalSeconds,
    required this.posterSeconds,
  });

  /// The camera goes to the arrangement and the second computer is dragged into place (the
  /// long recording only), and the camera leaves again at [layoutUntil].
  final double? layoutShot;
  final double layoutDrag;
  final double layoutUntil;

  /// The pointer sets off for the Mac, and how long it takes to get to the text.
  final double cross;
  final double crossFor;

  /// The click into the text, the typing and how long it takes.
  final double click;
  final double type;
  final double typeFor;

  /// The pointer comes back, and how long it takes.
  final double back;
  final double backFor;

  /// The camera is back on the whole stage, and the closing line comes in.
  final double reset;
  final double caption;

  final double totalSeconds;
  final double posterSeconds;

  Duration get total => Duration(milliseconds: (totalSeconds * 1000).round());
  Duration get poster => Duration(milliseconds: (posterSeconds * 1000).round());
}

const _long = _Plan(
  layoutShot: 1.4,
  layoutDrag: 2.55,
  layoutUntil: 4.4,
  cross: 4.7,
  crossFor: 1.75,
  click: 6.65,
  type: 7.45,
  typeFor: 1.5,
  back: 9.85,
  backFor: 1.5,
  reset: 11.6,
  caption: 12.2,
  totalSeconds: 14.8,
  posterSeconds: 14.3,
);

const _short = _Plan(
  cross: 0.6,
  crossFor: 1.5,
  click: 2.3,
  type: 2.9,
  typeFor: 1.1,
  back: 4.6,
  backFor: 1.3,
  reset: 6.0,
  caption: 6.5,
  totalSeconds: 8.0,
  posterSeconds: 7.5,
);

const _macId = 'study-mac';

KvmMember _member(
  String id,
  String name,
  String platform,
  Size size,
  Offset at,
) => KvmMember(
  deviceId: id,
  name: name,
  platform: platform,
  online: true,
  direct: true,
  swapCtrlCommand: false,
  screens: [
    KvmScreen(
      deviceId: id,
      displayId: '1',
      width: size.width.round(),
      height: size.height.round(),
      x: at.dx,
      y: at.dy,
    ),
  ],
);

Future<void> _kvm(MediaRecorder run, _Plan plan) async {
  final zh = run.locale.languageCode == 'zh';
  final demo = zh ? DemoWords.chinese : DemoWords.english;
  final words = zh ? KvmWords.zh : KvmWords.en;
  final scene = DemoMacScene(demo);
  addTearDown(scene.dispose);
  Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());

  // The Windows computer is this one; its group has the Mac next to it. The Mac has the same
  // group seen from its own side, which is what its notice reads.
  final client = await run.startClient(DevicePlatform.windows);
  await client.setDeviceName(words.pcName);
  final pcId = client.localDevice.id ?? 'local-desktop';
  final dragged = plan.layoutShot != null;
  final pcMember = _member(pcId, words.pcName, 'windows', kKvmPcPixels, Offset.zero);
  Offset macAt(double y) => Offset(kKvmPcPixels.width, y);
  final pcMock = client.mockKvm;
  pcMock.simulateGroup(
    [
      pcMember,
      // The Mac stands lower than the Windows screen, to be put level with it.
      _member(_macId, words.macName, 'macos', kKvmMacPixels, macAt(dragged ? 420 : kKvmMacTop)),
    ],
    candidates: [
      KvmCandidate(
        deviceId: 'lounge-laptop',
        name: zh ? '客厅的笔记本' : 'Lounge Laptop',
        platform: 'windows',
        sameAccount: true,
      ),
    ],
  );
  final macMock = MockKvm(_macId, words.macName, 'macos', (_) {});
  addTearDown(macMock.dispose);
  macMock.simulateGroup([
    _member(_macId, words.macName, 'macos', kKvmMacPixels, macAt(kKvmMacTop)),
    pcMember,
  ], candidates: const []);
  final macHub = KvmHub.of(macMock);
  addTearDown(macHub.dispose);
  final model = KvmStageModel(scene: scene, pcHub: KvmHub.current, macHub: macHub);
  addTearDown(model.dispose);

  final shell = await desktopShell(client, kKvmWindow.size, platform: 'windows');
  final base = run.dark ? KdTheme.dark() : KdTheme.light();
  await run.mount(
    shell,
    theme: base,
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, navigator) => KvmStage(model: model, navigator: navigator!, words: words),
  );
  HomeNavigation.openNearby();
  for (var i = 0; i < 8; i++) {
    await run.tester.pump(const Duration(milliseconds: 100));
  }

  final cues = CameraCues(run);
  run.beforeFrame = () {
    model.tick(run.elapsed);
    cues.fire();
  };
  await run.tester.pump();

  // ---------------------------------------------------------------------------
  // The page: scrolled so that the devices of the group and their arrangement are in view.
  final editor = find.byType(KvmLayoutEditor);
  await Scrollable.ensureVisible(run.tester.element(find.byType(KvmMemberList)), alignment: 0.01);
  await run.tester.pump();

  // ---------------------------------------------------------------------------
  // The pointer: where it is is told to the stage, which draws the mouse on the desk.
  Future<void> jump(Offset to) async {
    model.cursor = to;
    await run.place(to);
  }

  Future<void> glide(
    Offset to,
    double length, {
    Curve curve = Curves.easeInOutCubic,
    double bend = 0.05,
  }) async {
    final start = model.cursor;
    final delta = to - start;
    final distance = delta.distance;
    final normal = distance == 0 ? Offset.zero : Offset(-delta.dy, delta.dx) / distance;
    final control = Offset.lerp(start, to, 0.5)! + normal * distance * bend;
    await run.animate(seconds(length), (t) {
      final e = curve.transform(t);
      final a = Offset.lerp(start, control, e)!;
      final b = Offset.lerp(control, to, e)!;
      return jump(Offset.lerp(a, b, e)!);
    });
  }

  /// One sweep of the hand from where the pointer is, over the edge of the screen it is on at
  /// height [crossY] (stage), on to [to] on the other screen. The pointer does not stop at the
  /// edge: its speed carries on across.
  Future<void> sweep({
    required KvmSide to,
    required double crossY,
    required Offset target,
    required double length,
    VoidCallback? onCross,
  }) async {
    final toMac = to == KvmSide.mac;
    final from = model.cursor;
    final edge = Offset(toMac ? kKvmPcScreen.right : kKvmMacScreen.left, crossY);
    final entry = Offset(
      toMac ? kKvmMacScreen.left : kKvmPcScreen.right,
      toMac ? kvmMacYFor(crossY) : kvmPcYFor(crossY),
    );
    // A pointer on the Mac enters it at the height the same place has in the arrangement.
    final first = (edge - from).distance;
    final second = (target - entry).distance;
    var crossed = false;
    await run.animate(seconds(length), (t) {
      final travelled = Curves.easeInOutSine.transform(t) * (first + second);
      if (travelled < first) {
        return jump(Offset.lerp(from, edge, travelled / first)!);
      }
      if (!crossed) {
        crossed = true;
        // The hand over: the keyboard and mouse are on the other computer, both computers say so.
        model.handOver(to, run.elapsed, toMac ? crossY : kvmPcYFor(crossY));
        if (toMac) {
          unawaited(pcMock.switchTo(_macId));
          macMock.simulateReceiving(pcId);
        } else {
          unawaited(pcMock.switchTo(null));
          macMock.simulateIdle();
        }
        onCross?.call();
      }
      return jump(Offset.lerp(entry, target, ((travelled - first) / second).clamp(0.0, 1.0))!);
    });
  }

  // The seam between the two screens, with the notice on each of them in view.
  void seam() => run.camera.focusRect(
    () => Rect.fromCenter(center: const Offset(555, 300), width: 140, height: 90),
    zoom: 1.5,
    duration: seconds(0.6),
    vignette: 0.08,
  );

  Future<void> clickHere() async {
    model.clickedAt = run.elapsed;
    await run.click();
  }

  // ---------------------------------------------------------------------------
  // The camera.
  void follow({double zoom = 1.6, double length = 0.9}) => run.camera.focusRect(
    lagging(() => Rect.fromCenter(center: model.cursor, width: 140, height: 90), rate: 0.16),
    zoom: zoom,
    duration: seconds(length),
    vignette: 0.08,
  );

  // The keyboard, the notes, the notice on the Mac and the line below, in one shot.
  Rect typing() => Rect.fromCenter(center: const Offset(497, 400), width: 800, height: 400);

  // The arrangement with the lines that tell what it is, from its title to its foot.
  Rect arrangement() {
    final box = run.tester.getRect(editor);
    return Rect.fromLTRB(box.left, box.top - 64 * kKvmPcScale, box.right, box.bottom);
  }

  // ---------------------------------------------------------------------------
  // The story.
  const crossY = 262.0;
  // Where the pointer goes on the Mac: the end of the last line of the note.
  final spot = kvmMacPoint(kKvmNoteRect.topLeft + const Offset(300, 220) * kKvmNoteScale);
  scene.active = DemoPage.notes;
  // The pointer starts on empty ground, not over a screen of the arrangement (which would
  // raise its tooltip in the first shot).
  await jump(const Offset(448, 232));
  model.say(words.sayStart);

  if (plan.layoutShot case final shot?) {
    await run.until(shot - 0.25);
    model.say(words.sayLayout);
    await run.until(shot);
    run.camera.focusRect(
      arrangement,
      zoom: 2.8,
      duration: seconds(0.9),
      dim: 0.3,
      vignette: 0.1,
      blur: 1.4,
    );
    // The second computer is put level with the first, as one puts a monitor.
    await run.until(plan.layoutDrag - 0.9);
    final tile = find.byKey(const ValueKey('kvm-screen-$_macId-1'));
    final from = run.tester.getCenter(tile);
    await glide(from, 0.8);
    await run.wait(seconds(0.12));
    final unit = run.tester.getRect(tile).height / kKvmMacPixels.height;
    final finger = await run.tester.startGesture(from);
    final lift = (420 - kKvmMacTop + 14) * unit;
    // Picked up, taken a little way off (a drag only starts once the hand has moved some
    // distance), and brought to the place level with the other screen.
    final away = from + const Offset(30, -34);
    final landing = from - Offset(0, lift);
    await run.animate(seconds(1.05), (t) async {
      final at = t < 0.4
          ? Offset.lerp(from, away, Curves.easeOut.transform(t / 0.4))!
          : Offset.lerp(away, landing, Curves.easeInOutCubic.transform((t - 0.4) / 0.6))!;
      model.cursor = at;
      await run.place(at);
      await finger.moveTo(at);
    });
    await finger.up();
    await run.wait(seconds(0.2));
    await run.until(plan.layoutUntil);
  }

  // The hand goes right, over the edge of the screen and on to the text on the Mac.
  await run.until(plan.cross - 0.5);
  model.say(words.sayCross);
  follow();
  await run.until(plan.cross);
  await sweep(
    to: KvmSide.mac,
    crossY: crossY,
    target: spot,
    length: plan.crossFor,
    onCross: seam,
  );

  // Into the text, and type: the camera takes in the keyboard and the notes.
  run.camera.focusRect(
    typing,
    zoom: 1.25,
    duration: seconds(0.9),
    vignette: 0.1,
  );
  await run.until(plan.click);
  await clickHere();
  scene.editing = true;
  model.say(words.sayType);
  await run.until(plan.type);
  final line = demo.typedLine;
  // The keys are letters whatever is written: the input method of this computer composes the
  // text of a language that is not typed key by key, here from the first letter of each sound.
  final keys = zh ? 'ydzldhc'.substring(0, line.length) : line;
  final gap = plan.typeFor / keys.length;
  for (final (i, key) in keys.characters.indexed) {
    final upper = key != key.toLowerCase();
    if (upper) model.press('shift', run.elapsed);
    model.press(kvmKeyOf(key), run.elapsed);
    scene.typed = line.substring(0, i + 1);
    await run.wait(seconds(gap));
  }

  // And the hand goes back.
  await run.until(plan.back - 0.45);
  model.say(words.sayBack);
  follow(length: 0.8);
  await run.until(plan.back);
  await sweep(
    to: KvmSide.pc,
    crossY: kvmMacYFor(crossY) + 4,
    target: const Offset(430, 292),
    length: plan.backFor,
    onCross: seam,
  );

  await run.until(plan.reset);
  run.camera.reset(duration: seconds(0.9));
  await run.until(plan.caption);
  model.say(words.caption, strong: true);
}
