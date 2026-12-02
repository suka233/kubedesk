import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

/// Words that put a duration or an accusation in a message that must stay neutral.
final _durations = RegExp(r'minute|hour|second|分钟|小时|秒', caseSensitive: false);
final _accusations = RegExp(r'ban|abuse|scam|violat|诈骗|违规|滥用|封号|封禁', caseSensitive: false);

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  group('disabled by the server', () {
    test('says so in plain, neutral words, in English', () {
      final info = describeConnectError(
        en,
        const KdError(KdErrorCode.blocked),
        peerId: 'office-pc',
      );
      expect(info.title, 'Disabled by the server');
      expect(
        info.body,
        'This device, its network or the other device (office-pc) has been disabled by the '
        'server, so the connection can\'t be made.',
      );
      expect(info.hint, 'If you have questions, contact the server administrator.');
      expect('${info.title} ${info.body} ${info.hint}', isNot(matches(_accusations)));
    });

    test('and in Chinese', () {
      final info = describeConnectError(
        zh,
        const KdError(KdErrorCode.blocked),
        peerId: 'office-pc',
      );
      expect(info.title, '已被服务器停用');
      expect(info.body, '这台设备、所在网络或对方设备 office-pc 已被服务器停用，无法建立连接。');
      expect(info.hint, '如有疑问，请联系服务器管理员。');
      expect('${info.title}${info.body}${info.hint}', isNot(matches(_accusations)));
    });

    test('is not a retry, and not mistaken for a declined request or an unknown error', () {
      final info = describeConnectError(en, const KdError(KdErrorCode.blocked), peerId: 'x');
      final declined = describeConnectError(en, const KdError(KdErrorCode.rejected), peerId: 'x');
      final unknown = describeConnectError(en, const KdError('weird'), peerId: 'x');
      expect(info.retryable, isFalse);
      expect(info.code, KdErrorCode.blocked);
      expect(info.tone.name, 'warning');
      expect(info.title, isNot(declined.title));
      expect(info.title, isNot(unknown.title));
      expect(info.icon, isNot(declined.icon));
    });

    test('a guest link is explained the same way and is not offered again', () {
      final info = describeGuestLinkError(
        en,
        const KdError(KdErrorCode.blocked),
        label: 'Support link',
      );
      expect(info.title, 'Disabled by the server');
      expect(info.retryable, isFalse);
    });
  });

  group('too many attempts', () {
    test('no longer names a length of time, in either language', () {
      for (final l in [en, zh]) {
        final info = describeConnectError(l, const KdError(KdErrorCode.rateLimited), peerId: 'x');
        expect(info.hint, isNot(matches(_durations)), reason: info.hint);
        expect(info.body, isNot(matches(_durations)), reason: info.body);
        expect(info.hint, isNotEmpty);
        expect(info.retryable, isTrue);
      }
    });

    test('tells the user to wait, and where to turn if it keeps happening', () {
      final e = describeConnectError(en, const KdError(KdErrorCode.rateLimited), peerId: 'x');
      expect(e.title, 'Too many attempts');
      expect(
        e.hint,
        'Please wait a while before trying again. If this keeps happening, contact the server '
        'administrator.',
      );
      final c = describeConnectError(zh, const KdError(KdErrorCode.rateLimited), peerId: 'x');
      expect(c.title, '尝试次数过多');
      expect(c.hint, '请过一段时间再试。如果一直这样，请联系服务器管理员。');
    });
  });
}
