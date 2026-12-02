// Scripted scenes of the settings pages for the debug preview entry (the
// application never imports this file): proxy, accept mode, host security, the
// settings lock, display preferences and the device name.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../shell/routes.dart';

/// Scene names handled by [playSettingsScene].
const settingsScenes = {
  'settings-top',
  'settings-proxy',
  'settings-proxy-error',
  'settings-host',
  'settings-accept',
  'settings-security',
  'settings-idle',
  'settings-allowlist',
  'settings-lock',
  'settings-lock-section',
  'settings-unlock',
  'settings-unlocked',
  'settings-pin',
  'settings-display',
  'settings-name',
  'settings-managed',
  'settings-home-device',
  'settings-home-rename',
};

Element? _find(bool Function(Widget w) test) {
  Element? found;
  void visit(Element e) {
    if (found != null) return;
    if (test(e.widget)) {
      found = e;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

Element? _byKey(String key) => _find((w) => w.key == ValueKey<String>(key));

Future<void> _wait([int ms = 500]) => Future<void>.delayed(Duration(milliseconds: ms));

Future<void> _press(Element? element, [int after = 600]) async {
  final box = element?.renderObject;
  if (box is! RenderBox) return;
  final at = box.localToGlobal(box.size.center(Offset.zero));
  final binding = GestureBinding.instance;
  binding.handlePointerEvent(PointerDownEvent(position: at));
  await _wait(60);
  binding.handlePointerEvent(PointerUpEvent(position: at));
  await _wait(after);
}

/// Scrolls the page so the widget with [key] sits near the top, then taps it.
Future<void> _tap(String key, {bool scroll = true}) async {
  if (scroll) await _show(key);
  await _press(_byKey(key));
}

Future<void> _show(String key, {double alignment = 0.12}) async {
  var element = _byKey(key);
  // The page is a lazily built list: a row far down does not exist until the
  // list has been scrolled near it.
  for (var i = 0; i < 40 && element == null; i++) {
    final position = _topScrollable()?.position;
    if (position == null) break;
    position.jumpTo((position.pixels + 400).clamp(0, position.maxScrollExtent));
    await _wait(120);
    element = _byKey(key);
  }
  if (element == null) return;
  await Scrollable.ensureVisible(element, alignment: alignment, duration: Duration.zero);
  await _wait(300);
}

/// The vertical scroll view of the page on top.
ScrollableState? _topScrollable() {
  ScrollableState? last;
  void visit(Element e) {
    if (e is StatefulElement && e.state is ScrollableState) {
      final state = e.state as ScrollableState;
      if (state.position.axis == Axis.vertical) last = state;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return last;
}

Future<void> _type(String key, String text) async {
  final field = _byKey(key)?.widget;
  if (field is! TextField) return;
  field.controller!.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );
  await _wait(250);
}

/// Plays [scene]: opens the settings (or the home page) and does what a person
/// would do to reach it.
Future<void> playSettingsScene(
  String scene,
  MockKubeDeskClient client,
  BuildContext context,
) async {
  const managed = HostSecuritySettings(
    idleDisconnectMinutes: 15,
    ipAllowlist: ['192.0.2.0/24'],
    managed: {'approvalMode', 'idleDisconnectMinutes', 'ipAllowlist'},
  );
  const policy = HostSecuritySettings(
    idleDisconnectMinutes: 60,
    serverIdleDisconnectMinutes: 30,
    ipAllowlist: ['192.0.2.0/24', '198.51.100.7', '2001:db8::/32'],
  );
  switch (scene) {
    case 'settings-home-device' || 'settings-home-rename':
      await _wait(300);
      await _show('device-rename', alignment: 0.5);
      if (scene == 'settings-home-rename') await _tap('device-rename', scroll: false);
      return;
    case 'settings-managed':
      client.simulateHostSecurity(managed);
    case 'settings-security' || 'settings-idle' || 'settings-allowlist':
      client.simulateHostSecurity(policy);
    case 'settings-lock' || 'settings-lock-section' || 'settings-unlock' || 'settings-pin':
      if (scene != 'settings-pin') await client.setSettingsPin('1234');
    case 'settings-unlocked':
      await client.setSettingsPin('1234');
      await client.unlockSettings('1234');
  }
  if (!context.mounted) return;
  unawaited(AppRoutes.openSettings(context));
  await _wait(900);
  switch (scene) {
    case 'settings-proxy' || 'settings-proxy-error':
      await _tap('settings-proxy', scroll: false);
      final kind = _find((w) => w is Text && w.data == 'SOCKS5');
      await _press(kind);
      await _type('proxy-host', 'proxy.example.com');
      await _type('proxy-port', '1080');
      await _type('proxy-user', 'alex');
      if (scene == 'settings-proxy-error') await _tap('proxy-save', scroll: false);
    case 'settings-host':
      await _show('settings-accept-mode', alignment: 0.2);
    case 'settings-managed':
      await _show('accept-mode-managed', alignment: 0.15);
    case 'settings-accept':
      await _tap('settings-accept-mode');
    case 'settings-security':
      await _show('settings-idle', alignment: 0.2);
    case 'settings-idle':
      await _tap('settings-idle');
      await _type('idle-minutes', '45');
    case 'settings-allowlist':
      await _tap('settings-allowlist');
    case 'settings-lock-section' || 'settings-unlocked':
      await _show('settings-lock-status', alignment: 0.3);
    case 'settings-unlock':
      await _tap('settings-proxy', scroll: false);
      await _type('unlock-pin', '0000');
      await _press(_byKey('unlock-submit'), 900);
    case 'settings-pin':
      await _tap('settings-lock-set');
      await _type('new-pin', '2468');
      await _type('confirm-pin', '2468');
    case 'settings-display':
      await _show('settings-scale', alignment: 0.25);
    case 'settings-name':
      await _tap('settings-device-name');
  }
}
