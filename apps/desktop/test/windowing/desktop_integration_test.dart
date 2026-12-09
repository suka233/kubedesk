import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/windowing/desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/fake_desktop_integration.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const methods = MethodChannel('kubedesk/desktop');
  const links = MethodChannel('kubedesk/desktop/openAppLink');
  const tray = MethodChannel('kubedesk/desktop/trayActions');
  const clicks = MethodChannel('kubedesk/desktop/notificationClicks');

  Future<void> emit(MethodChannel channel, Object? event) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeSuccessEnvelope(event),
      null,
    );
  }

  tearDown(() {
    for (final channel in [methods, links, tray, clicks]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  group('remote app links', () {
    test('canonicalizes independent device and app identifiers', () {
      final link = buildAppLink('device 42', 'com.example.应用+?#%');
      expect(
        link.toString(),
        'kubedesk://app/device%2042/com.example.%E5%BA%94%E7%94%A8%2B%3F%23%25',
      );
      expect(link.pathSegments, ['device 42', 'com.example.应用+?#%']);
      expect(
        parseAppLink('kubedesk://app/device%2042/com.%65xample.%e5%ba%94%e7%94%a8%2b%3f%23%25'),
        link,
      );
      expect(
        parseAppLink('kubedesk://app/device-42/com.example.editor'),
        buildAppLink('device-42', 'com.example.editor'),
      );
    });

    test('rejects other schemes, authority features, and malformed path segments', () {
      const invalid = [
        'https://app/device/editor',
        'kubedesk://guest/device/editor',
        'kubedesk://App/device/editor',
        'kubedesk://app:123/device/editor',
        'kubedesk://device@app/device/editor',
        'kubedesk:///app/device/editor',
        'kubedesk://app/device',
        'kubedesk://app/device/editor/',
        'kubedesk://app//editor',
        'kubedesk://app/device/',
        'kubedesk://app/device/editor?query=1',
        'kubedesk://app/device/editor#fragment',
        'kubedesk://app/device/editor\n',
        'kubedesk://app/device/app name',
        'kubedesk://app/device/应用',
        'kubedesk://app/device/app%2Fname',
        'kubedesk://app/device/app%5cname',
        'kubedesk://app/device/app%00name',
        'kubedesk://app/device/app%7Fname',
        'kubedesk://app/device/%2e%2E',
        'kubedesk://app/./editor',
        'kubedesk://app/device/%',
        'kubedesk://app/device/%GG',
        'kubedesk://app/device/%C0%80',
        'kubedesk://app/device/%ED%A0%80',
        'kubedesk://app/device/%FF',
      ];
      for (final link in invalid) {
        expect(parseAppLink(link), isNull, reason: link);
      }
      expect(() => buildAppLink('dev/ice', 'editor'), throwsArgumentError);
      expect(() => buildAppLink('device', '.'), throwsArgumentError);
    });

    test('accepts a 4096-byte link and rejects longer input', () {
      const prefix = 'kubedesk://app/device/';
      final app = List.filled(4096 - prefix.length, 'a').join();
      expect(parseAppLink('$prefix$app'), buildAppLink('device', app));
      expect(parseAppLink('$prefix${app}a'), isNull);
      expect(() => buildAppLink('device', '${app}a'), throwsArgumentError);
    });
  });

  test('passes shell operations and typed PNG data through the native method channel', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return null;
    });
    final integration = NativeDesktopIntegration.instance;
    final png = Uint8List.fromList([1, 2, 3]);
    final link = buildAppLink('device', 'com.example.App');
    final shortcut = AppShortcut(name: 'Editor（Device）', iconPng: png, link: link, desktop: true);

    await integration.setTrayMenu(const [
      TrayItem(label: 'Open', id: 'open', enabled: false),
      TrayItem.separator(),
    ]);
    await integration.setKeepInTray(true);
    await integration.setWindowGroup(
      3,
      AppGroup(id: 'group', name: 'Editor', iconPng: png, relaunchLink: link),
    );
    await integration.setBadge(3, '4');
    await integration.setBadge(3, null);
    await integration.showNotification(
      DesktopNotification(id: 'message', title: 'Editor', body: 'Updated', iconPng: png),
    );
    await integration.createShortcut(shortcut);
    await integration.removeShortcut(shortcut);

    expect(calls.map((call) => call.method), [
      'setTrayMenu',
      'setKeepInTray',
      'setWindowGroup',
      'setBadge',
      'setBadge',
      'showNotification',
      'createShortcut',
      'removeShortcut',
    ]);
    expect(calls[0].arguments, [
      {'label': 'Open', 'id': 'open', 'enabled': false, 'separator': false},
      {'label': '', 'id': '', 'enabled': false, 'separator': true},
    ]);
    expect(calls[1].arguments, true);
    expect(calls[2].arguments, {
      'viewId': 3,
      'id': 'group',
      'name': 'Editor',
      'iconPng': png,
      'relaunchLink': link.toString(),
    });
    expect(calls[3].arguments, {'viewId': 3, 'label': '4'});
    expect(calls[4].arguments, {'viewId': 3, 'label': null});
    expect(calls[5].arguments, {
      'id': 'message',
      'title': 'Editor',
      'body': 'Updated',
      'iconPng': png,
    });
    final expected = {
      'name': 'Editor（Device）',
      'iconPng': png,
      'link': link.toString(),
      'desktop': true,
    };
    expect(calls[6].arguments, expected);
    expect(calls[7].arguments, expected);
    await expectLater(
      integration.createShortcut(
        AppShortcut(name: 'Other', link: Uri.parse('https://example.com')),
      ),
      throwsArgumentError,
    );
    expect(calls, hasLength(8));
  });

  test('delivers the queued link at subscription and subsequent links in order', () async {
    final registered = Completer<void>();
    messenger.setMockMethodCallHandler(links, (call) async {
      if (call.method == 'listen') {
        await emit(links, 'kubedesk://app/device/cold');
        registered.complete();
      }
      return null;
    });
    final events = NativeDesktopIntegration.instance.openLinks.take(2).toList();
    await registered.future;
    await emit(links, 42);
    await emit(links, 'kubedesk://app/device/wrong?query');
    await emit(links, 'kubedesk://app/device/warm');
    expect(await events, [buildAppLink('device', 'cold'), buildAppLink('device', 'warm')]);
  });

  test('tray and notification events arrive on their own streams', () async {
    for (final channel in [tray, clicks]) {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
    }
    final integration = NativeDesktopIntegration.instance;
    final action = integration.trayActions.first;
    final click = integration.notificationClicks.first;
    await emit(tray, 42);
    await emit(clicks, 'notification-id');
    await emit(tray, 'open');
    expect(await click, 'notification-id');
    expect(await action, 'open');
  });

  test('fake covers tray actions, cold open, clicks and shortcut removal', () async {
    final fake = FakeDesktopIntegration(initialLink: 'kubedesk://app/dev/editor');
    addTearDown(fake.dispose);
    final link = await fake.openLinks.first;
    expect(link, buildAppLink('dev', 'editor'));
    final shortcut = AppShortcut(name: 'Editor（Device）', link: link, desktop: true);
    await fake.createShortcut(shortcut);
    expect(fake.shortcuts.values.single, shortcut);
    await fake.removeShortcut(shortcut);
    expect(fake.shortcuts, isEmpty);
    await fake.setKeepInTray(true);
    expect(fake.keepInTray, isTrue);
    await fake.setWindowGroup(42, AppGroup(id: 'group', name: 'Editor', relaunchLink: link));
    expect(fake.windowGroups[42]?.relaunchLink, link);
    await fake.setBadge(42, '7');
    await fake.setBadge(42, null);
    expect(fake.badges, isEmpty);
    await fake.setTrayMenu(const [
      TrayItem(label: 'Open', id: 'on'),
      TrayItem(label: 'Disabled', id: 'off', enabled: false),
    ]);
    fake.tapTrayItem('off');
    fake.tapTrayItem('on');
    expect(await fake.trayActions.first, 'on');
    fake.clickNotification('message');
    expect(await fake.notificationClicks.first, 'message');
  });
}
