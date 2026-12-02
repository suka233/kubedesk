import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/labels.dart';

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));
AppLocalizations _zh() => lookupAppLocalizations(const Locale('zh'));

void main() {
  group('hasDistinctName', () {
    test('a real name is distinct', () {
      expect(hasDistinctName('Alex Chen', '482907133'), isTrue);
    });

    test('an empty or blank name is not', () {
      expect(hasDistinctName('', '482907133'), isFalse);
      expect(hasDistinctName('   ', '482907133'), isFalse);
    });

    test('a name that only repeats the ID is not, whatever the spacing or case', () {
      expect(hasDistinctName('482907133', '482907133'), isFalse);
      expect(hasDistinctName('482 907 133', '482907133'), isFalse);
      expect(hasDistinctName('Office-PC', 'office-pc'), isFalse);
    });
  });

  group('deviceDisplayName', () {
    test('keeps a real name', () {
      expect(
        deviceDisplayName(_en(), name: ' Alex Chen ', id: '1', platform: DevicePlatform.macos),
        'Alex Chen',
      );
    });

    test('describes a nameless device by its system', () {
      expect(
        deviceDisplayName(_en(), name: '', id: '1', platform: DevicePlatform.windows),
        'Windows device',
      );
      expect(
        deviceDisplayName(_zh(), name: '1', id: '1', platform: DevicePlatform.macos),
        'macOS 设备',
      );
    });

    test('falls back to a plain word when even the system is unknown', () {
      expect(deviceDisplayName(_en(), name: '', id: '1'), 'Unnamed device');
      expect(deviceDisplayName(_zh(), name: '', id: '1'), '未命名设备');
    });

    test('the result never equals the ID', () {
      for (final platform in DevicePlatform.values) {
        final shown = deviceDisplayName(_en(), name: '42', id: '42', platform: platform);
        expect(hasDistinctName(shown, '42'), isTrue, reason: platform.name);
      }
    });
  });

  test('nameOrId uses the ID when the name adds nothing', () {
    expect(nameOrId('Office PC', 'office-pc'), 'Office PC');
    expect(nameOrId('', 'office-pc'), 'office-pc');
    expect(nameOrId('office-pc', 'office-pc'), 'office-pc');
  });

  test('every activity has an icon and a label in both languages', () {
    for (final kind in HostActivityKind.values) {
      expect(hostActivityIcon(kind), isA<IconData>());
      expect(hostActivityLabel(_en(), kind), isNotEmpty);
      expect(hostActivityLabel(_zh(), kind), isNotEmpty);
    }
  });

  test('the host panel names the kind of a direct path and says only "via relay" otherwise', () {
    expect(hostPathLabel(_en(), LinkPath.direct), 'Direct');
    expect(hostPathLabel(_en(), LinkPath.relayQuic), hostPathLabel(_en(), LinkPath.relayWs));
    expect(hostPathLabel(_zh(), LinkPath.direct), '直连');
    expect(hostPathLabel(_zh(), LinkPath.relayWs), '经中继');

    expect(hostPathLabel(_en(), LinkPath.direct, route: DirectRoute.lan), 'LAN direct');
    expect(hostPathLabel(_en(), LinkPath.direct, route: DirectRoute.internet), 'Internet direct');
    expect(hostPathLabel(_en(), LinkPath.direct, route: DirectRoute.overlay), 'Overlay network');
    expect(hostPathLabel(_zh(), LinkPath.direct, route: DirectRoute.lan), '局域网直连');
    expect(hostPathLabel(_zh(), LinkPath.direct, route: DirectRoute.overlay), '组网直连');
    // A route can only belong to a direct path.
    expect(hostPathLabel(_en(), LinkPath.relayQuic, route: DirectRoute.lan), 'Via relay');
  });

  group('the path of a session', () {
    /// The five kinds of path, and a direct one of which the kind is not known.
    const paths = <(LinkPath, DirectRoute?)>[
      (LinkPath.direct, DirectRoute.lan),
      (LinkPath.direct, DirectRoute.internet),
      (LinkPath.direct, DirectRoute.overlay),
      (LinkPath.direct, null),
      (LinkPath.relayQuic, null),
      (LinkPath.relayWs, null),
    ];

    test('has a full name in English', () {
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
    });

    test('has a full name in Chinese', () {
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

    test('has a short name for the status pill that is never longer than a relay', () {
      expect(
        [for (final (p, r) in paths) linkPathShortLabel(_en(), p, route: r)],
        [
          'LAN',
          'Internet',
          'Overlay',
          'Direct',
          'Relay (QUIC)',
          'Relay (WebSocket)',
        ],
      );
      expect(
        [for (final (p, r) in paths) linkPathShortLabel(_zh(), p, route: r)],
        [
          '局域网',
          '公网',
          '组网',
          '直连',
          '中继 (QUIC)',
          '中继 (WebSocket)',
        ],
      );
      for (final l in [_en(), _zh()]) {
        for (final (p, r) in paths) {
          expect(
            linkPathShortLabel(l, p, route: r).length,
            lessThanOrEqualTo(linkPathLabel(l, p, route: r).length),
          );
        }
      }
    });

    test('has a sentence of its own in both languages', () {
      for (final l in [_en(), _zh()]) {
        final hints = [for (final (p, r) in paths) linkPathHint(l, p, route: r)];
        expect(hints.every((h) => h.isNotEmpty), isTrue);
        expect(hints.toSet(), hasLength(paths.length));
      }
    });

    test('says of an overlay network that VPNs and proxies count and may be relaying too', () {
      final en = linkPathHint(_en(), LinkPath.direct, route: DirectRoute.overlay);
      expect(en, contains('Tailscale'));
      expect(en, contains('VPN'));
      expect(en, contains('proxy'));
      expect(en, contains('relaying'));
      expect(en, contains('not always faster than a relay'));
      final zh = linkPathHint(_zh(), LinkPath.direct, route: DirectRoute.overlay);
      expect(zh, contains('Tailscale'));
      expect(zh, contains('VPN'));
      expect(zh, contains('代理'));
      expect(zh, contains('中继'));
      expect(zh, contains('不一定比中继快'));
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
