import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/connect/connect_errors.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

void main() {
  group('describeConnectError', () {
    test('a device waiting for approval is not shown as a declined request', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final zh = lookupAppLocalizations(const Locale('zh'));
      const error = KdError(KdErrorCode.pendingApproval);
      final declined = describeConnectError(en, const KdError(KdErrorCode.rejected), peerId: 'x');

      final info = describeConnectError(en, error, peerId: 'office-pc');
      expect(info.title, 'This device is not approved yet');
      expect(info.title, isNot(declined.title));
      expect(info.body, contains('approval'));
      expect(info.hint, contains('approve it in the admin console'));
      expect(info.retryable, isTrue);
      expect(info.tone.name, 'warning');

      final cn = describeConnectError(zh, error, peerId: 'office-pc');
      expect(cn.title, '这台设备还没被管理员批准');
      expect(cn.body, '服务器开启了设备审批，这台设备批准前不能被连接。');
      expect(cn.hint, '请管理员在管理端批准它，或把设备注册方式改为开放。');
      expect(cn.title, isNot(contains('拒绝')));
      expect(cn.body, isNot(contains('拒绝')));
    });
  });
}
