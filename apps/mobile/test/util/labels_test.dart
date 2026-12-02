import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/util/labels.dart';

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));
AppLocalizations _zh() => lookupAppLocalizations(const Locale('zh'));

void main() {
  test('a name that is empty or only the ID says nothing more than the ID', () {
    expect(hasDistinctName('Alex Chen', '482907133'), isTrue);
    expect(hasDistinctName('', '482907133'), isFalse);
    expect(hasDistinctName('  ', '482907133'), isFalse);
    expect(hasDistinctName('482 907 133', '482907133'), isFalse);
    expect(hasDistinctName('Office-PC', 'office-pc'), isFalse);
  });

  test('a nameless device is described by its system, in both languages', () {
    expect(
      deviceDisplayName(_en(), name: '', id: '1', platform: DevicePlatform.windows),
      'Windows device',
    );
    expect(
      deviceDisplayName(_zh(), name: '1', id: '1', platform: DevicePlatform.macos),
      'macOS 设备',
    );
    expect(deviceDisplayName(_en(), name: '', id: '1'), 'Unnamed device');
    expect(deviceDisplayName(_zh(), name: '', id: '1'), '未命名设备');
    expect(deviceDisplayName(_en(), name: ' Alex ', id: '1'), 'Alex');
  });

  test('nameOrId falls back to the ID for single-line places', () {
    expect(nameOrId('Office PC', 'office-pc'), 'Office PC');
    expect(nameOrId('', 'office-pc'), 'office-pc');
    expect(nameOrId('office-pc', 'office-pc'), 'office-pc');
  });

  group('the path of a session', () {
    const paths = <(LinkPath, DirectRoute?)>[
      (LinkPath.direct, DirectRoute.lan),
      (LinkPath.direct, DirectRoute.internet),
      (LinkPath.direct, DirectRoute.overlay),
      (LinkPath.direct, null),
      (LinkPath.relayQuic, null),
      (LinkPath.relayWs, null),
    ];

    test('has a name in English and in Chinese', () {
      expect(
        [for (final (p, r) in paths) linkPathLabel(_en(), p, route: r)],
        [
          'LAN direct',
          'Internet direct',
          'Overlay network',
          'Direct',
          'Relay (QUIC)',
          'Relay (WebSocket)',
        ],
      );
      expect(
        [for (final (p, r) in paths) linkPathLabel(_zh(), p, route: r)],
        [
          '局域网直连',
          '公网直连',
          '组网直连',
          '直连',
          '中继 (QUIC)',
          '中继 (WebSocket)',
        ],
      );
    });

    test('has a sentence of its own, and the overlay one covers VPNs and proxies', () {
      for (final l in [_en(), _zh()]) {
        final hints = [for (final (p, r) in paths) linkPathHint(l, p, route: r)];
        expect(hints.toSet(), hasLength(paths.length));
      }
      final en = linkPathHint(_en(), LinkPath.direct, route: DirectRoute.overlay);
      expect(
        en,
        allOf(
          contains('Tailscale'),
          contains('VPN'),
          contains('proxy'),
          contains('relaying'),
          contains('not always faster'),
        ),
      );
      final zh = linkPathHint(_zh(), LinkPath.direct, route: DirectRoute.overlay);
      expect(
        zh,
        allOf(
          contains('Tailscale'),
          contains('VPN'),
          contains('代理'),
          contains('中继'),
          contains('不一定比中继快'),
        ),
      );
    });
  });

  test('a traffic figure keeps its number and unit together', () {
    expect(trafficFigure(12897484), '12.3\u00A0MB');
    expect(trafficFigure(0), '0\u00A0B');
    expect(trafficFigure(1331439862).contains(' '), isFalse);
  });

  test('traffic reads as up and down arrows with a size each', () {
    expect(
      trafficText(_en(), sent: 12897484, received: 1331439862),
      '↑\u00A012.3\u00A0MB  ↓\u00A01.24\u00A0GB',
    );
    expect(trafficText(_zh(), sent: 0, received: 1023), '↑\u00A00\u00A0B  ↓\u00A01023\u00A0B');
    expect(
      trafficSpoken(_en(), sent: 1024, received: 1048576),
      'Sent 1.00 KB, received 1.00 MB',
    );
    expect(trafficSpoken(_zh(), sent: 0, received: 0), '已发送 0 B，已接收 0 B');
  });
}
