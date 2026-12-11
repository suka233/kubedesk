import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/settings/update_failure.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_en.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_zh.dart';

void main() {
  final en = AppLocalizationsEn();

  String say(String raw) => describeUpdateFailure(en, raw).message;

  test('a stalled or unreachable download is about the network', () {
    const network =
        'Couldn’t get the update from the server. Check your network or proxy and try again.';
    expect(say('KdError(update: update download stalled)'), network);
    expect(say('error sending request for url (https://example.com/channel.json)'), network);
    expect(say('tcp connect error: Connection refused (os error 61)'), network);
    expect(say('operation timed out'), network);
    expect(
      say('HTTP status client error (404 Not Found) for url (https://example.com/a)'),
      network,
    );
  });

  test('a package that does not match the signed channel is about verification', () {
    const verify = 'The downloaded update didn’t pass verification, so it was not installed.';
    expect(
      say('KdError(update: update artifact size or SHA-256 does not match the signed channel)'),
      verify,
    );
    expect(say('KdError(update: update channel signature is invalid)'), verify);
  });

  test('a full disk and a refused installation have their own sentences', () {
    expect(
      say('No space left on device (os error 28)'),
      'There isn’t enough disk space to save the update.',
    );
    expect(
      say('The operation was canceled by the user. (os error 1223)'),
      'The installation was cancelled or not allowed.',
    );
  });

  test('anything else is told in a general sentence', () {
    const general = 'Something went wrong while updating. Try again in a moment.';
    expect(say('KdError(update: invalid update: platform missing)'), general);
    expect(say(''), general);
  });

  test('the wrapper is taken off the updater’s words', () {
    final failure = describeUpdateFailure(en, 'KdError(update: update download stalled)');
    expect(failure.detail, 'update download stalled');
    expect(describeUpdateFailure(en, 'plain text').detail, 'plain text');
    expect(describeUpdateFailure(en, 'KdError(busy)').detail, '');
    expect(describeUpdateFailure(en, '').detail, '');
  });

  test('the sentences are in Chinese with the Chinese language', () {
    final zh = AppLocalizationsZh();
    expect(
      describeUpdateFailure(zh, 'update download stalled').message,
      '没能从更新服务器获取更新，请检查网络或代理后重试。',
    );
    expect(describeUpdateFailure(zh, 'oops').message, '更新时出了点问题，请稍后重试。');
  });
}
