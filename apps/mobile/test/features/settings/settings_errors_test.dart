import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/settings/settings_errors.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  test('every settings error code has its own words in both languages', () {
    const expected = {
      KdErrorCode.settingsLocked: (
        'The settings are locked. Enter the PIN first.',
        '设置已锁定，请先输入 PIN。',
      ),
      KdErrorCode.wrongPassword: ('That PIN is not right.', 'PIN 不对，请再试一次。'),
      KdErrorCode.rateLimited: (
        'Too many wrong attempts. Try again in about a minute.',
        '输错次数太多，请约 1 分钟后再试。',
      ),
      KdErrorCode.managed: ('Your administrator controls this setting.', '这一项由管理员设置，不能修改。'),
      KdErrorCode.invalidArgument: (
        'That value is not valid. Check it and try again.',
        '输入的内容不合法，请检查后重试。',
      ),
      KdErrorCode.network: ('The server cannot be reached right now.', '暂时连不上服务器。'),
      KdErrorCode.offline: ('Not connected to the server.', '没有连接到服务器。'),
    };
    for (final entry in expected.entries) {
      final error = KdError(entry.key, 'English log line that must never be shown');
      expect(settingsErrorText(en, error), entry.value.$1, reason: entry.key);
      expect(settingsErrorText(zh, error), entry.value.$2, reason: entry.key);
    }
  });

  test('an unknown failure gets a plain message, never the diagnostic text', () {
    const error = KdError('something_else', 'stack trace details');
    expect(settingsErrorText(en, error), 'That did not work. Please try again.');
    expect(settingsErrorText(zh, StateError('boom')), '没有成功，请稍后重试。');
    expect(settingsErrorText(en, error), isNot(contains('stack trace')));
  });
}
