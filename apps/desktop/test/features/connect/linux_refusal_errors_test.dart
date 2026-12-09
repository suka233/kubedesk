import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

// The connection errors for a Linux computer that refuses a connection for a reason in its
// desktop: what the person who tried to connect reads.

/// What each refusal of a Linux computer says, in both languages.
const _cases = <_Refusal>[
  _Refusal(
    code: KdErrorCode.linuxWaylandSignIn,
    enTitle: 'The sign-in screen can’t be controlled',
    enBody:
        'The other computer is at the Wayland sign-in screen, which can’t be controlled '
        'remotely right now.',
    enHint:
        'Sign in on that computer and try again. Or ask its administrator to turn on “Screen '
        'capture at sign-in and lock screens” in KubeDesk settings.',
    zhTitle: '无法远控对方的登录界面',
    zhBody: '对方停在 Wayland 登录界面，现在无法远控。',
    zhHint: '请在对方电脑上登录后重试；或请对方管理员在 KubeDesk 设置里开启「登录界面和锁屏的屏幕采集」。',
  ),
  _Refusal(
    code: KdErrorCode.linuxTextConsole,
    enTitle: 'The computer is at a text console',
    enBody: 'The other computer is on a text console (TTY), not a graphical desktop.',
    enHint: 'Switch it back to the graphical desktop, then try again.',
    zhTitle: '对方停在文本控制台',
    zhBody: '对方电脑处于文本控制台（TTY），不是图形桌面。',
    zhHint: '请切换回图形桌面后重试。',
  ),
  _Refusal(
    code: KdErrorCode.linuxNoGraphicalSession,
    enTitle: 'There is no desktop to control',
    enBody: 'The other computer has no graphical desktop available.',
    enHint: 'Sign in to a desktop on that computer, then try again.',
    zhTitle: '对方没有可用的桌面',
    zhBody: '对方电脑没有可用的图形桌面。',
    zhHint: '请在对方电脑上登录桌面后重试。',
  ),
  _Refusal(
    code: KdErrorCode.linuxDesktopHelperPending,
    enTitle: 'The desktop is getting ready',
    enBody: 'The desktop of the other computer is still getting ready and can’t be controlled yet.',
    enHint: 'Wait a moment, then try again.',
    zhTitle: '对方桌面正在准备',
    zhBody: '对方桌面正在准备，暂时还不能远控。',
    zhHint: '请稍等片刻后重试。',
  ),
  _Refusal(
    code: KdErrorCode.linuxDesktopConfirmationUnavailable,
    enTitle: 'No one can confirm this connection',
    enBody:
        'The other computer is locked or at the sign-in screen, so nobody there can confirm '
        'this connection.',
    enHint:
        'Connect with its fixed password instead, or ask them to unlock the computer, then try '
        'again.',
    zhTitle: '没有人能确认这次连接',
    zhBody: '对方电脑锁屏或停在登录界面，没有人能确认这次连接。',
    zhHint: '请用固定密码连接，或请对方解锁后重试。',
  ),
];

class _Refusal {
  const _Refusal({
    required this.code,
    required this.enTitle,
    required this.enBody,
    required this.enHint,
    required this.zhTitle,
    required this.zhBody,
    required this.zhHint,
  });

  final String code;
  final String enTitle;
  final String enBody;
  final String enHint;
  final String zhTitle;
  final String zhBody;
  final String zhHint;
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  group('a Linux computer that cannot take the connection', () {
    for (final c in _cases) {
      test('${c.code} says what is wrong and what to do, in English', () {
        final info = describeConnectError(en, KdError(c.code, 'diagnostic'), peerId: 'office-pc');
        expect(info.title, c.enTitle);
        expect(info.body, c.enBody);
        expect(info.hint, c.enHint);
        expect(info.code, c.code);
      });

      test('${c.code} and in Chinese', () {
        final info = describeConnectError(zh, KdError(c.code, 'diagnostic'), peerId: 'office-pc');
        expect(info.title, c.zhTitle);
        expect(info.body, c.zhBody);
        expect(info.hint, c.zhHint);
      });

      test('${c.code} is worth trying again once the other side has done its part', () {
        for (final l in [en, zh]) {
          final info = describeConnectError(l, KdError(c.code), peerId: 'x');
          expect(info.retryable, isTrue);
          // Not the general error, and not shown with the English diagnostic of the core.
          expect(info.title, isNot(l.connectUnknownTitle));
          expect('${info.title}${info.body}${info.hint}', isNot(contains('diagnostic')));
        }
      });
    }

    test('each has a title of its own, apart from a declined request and the general error', () {
      final others = [
        for (final code in [KdErrorCode.rejected, KdErrorCode.timeout, 'weird_code'])
          describeConnectError(en, KdError(code), peerId: 'x').title,
      ];
      final titles = {
        for (final c in _cases) describeConnectError(en, KdError(c.code), peerId: 'x').title,
      };
      expect(titles, hasLength(_cases.length));
      expect(titles.intersection(others.toSet()), isEmpty);
    });

    test('only the one that waits is calm; the others are warnings', () {
      for (final c in _cases) {
        final tone = describeConnectError(en, KdError(c.code), peerId: 'x').tone.name;
        expect(tone, c.code == KdErrorCode.linuxDesktopHelperPending ? 'accent' : 'warning');
      }
    });

    test('the setting it points to is the one in the settings of that computer', () {
      final hint = describeConnectError(
        en,
        const KdError(KdErrorCode.linuxWaylandSignIn),
        peerId: 'x',
      ).hint;
      final name = en.settingsDrmTitle.replaceAll(' (DRM)', '');
      expect(hint, contains('“$name”'));
      final cn = describeConnectError(
        zh,
        const KdError(KdErrorCode.linuxWaylandSignIn),
        peerId: 'x',
      ).hint;
      expect(cn, contains('「${zh.settingsDrmTitle.replaceAll('（DRM）', '')}」'));
    });

    test('a guest link explains it the same way', () {
      final info = describeGuestLinkError(
        en,
        const KdError(KdErrorCode.linuxTextConsole),
        label: 'Support link',
      );
      expect(info.title, 'The computer is at a text console');
    });
  });
}
