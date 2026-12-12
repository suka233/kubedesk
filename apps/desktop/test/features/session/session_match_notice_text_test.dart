// What the user is told about matching the window, for every kind of notice and
// the codes that come with it: one sentence that says what happened, which
// picture is shown now and what can be done, in both languages, and never the
// catch-all "something went wrong".
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/display_text.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

String _text(
  AppLocalizations l,
  MatchWindowNoticeKind kind, [
  String? code,
  String? who,
  bool canTakeOver = true,
]) => matchWindowNoticeText(l, MatchWindowNotice(kind, code), who: who, canTakeOver: canTakeOver);

void main() {
  group('a start that failed', () {
    for (final (code, en, zh) in [
      (
        'control_required',
        'Window matching did not start: you do not have control, take control first. '
            'Showing the normal picture.',
        '画面匹配窗口没能开启：你没有控制权，请先接手控制。已显示普通画面。',
      ),
      (
        'virtual_display_session_limit',
        'Window matching did not start: this connection already has a virtual display or a '
            'workspace window, and it can only use one at a time; close that one first and try '
            'again. Showing the normal picture.',
        '画面匹配窗口没能开启：这个连接已经有一个虚拟显示器或工作区窗口，两者不能同时用，请先关掉它再试。'
            '已显示普通画面。',
      ),
      (
        'virtual_display_creation_failed',
        'Window matching did not start: the other computer could not create the screen; try '
            'again in a moment. Showing the normal picture.',
        '画面匹配窗口没能开启：对方电脑没能创建出虚拟屏，请稍后再试。已显示普通画面。',
      ),
      (
        'timeout',
        'Window matching did not start: the other computer did not answer in time, the '
            'connection may be slow. Showing the normal picture.',
        '画面匹配窗口没能开启：对方电脑一直没有响应，可能是网络太慢。已显示普通画面。',
      ),
      (
        'rate_limited',
        'Window matching did not start: too many requests in a short time, wait a moment and '
            'try again. Showing the normal picture.',
        '画面匹配窗口没能开启：请求太频繁，请稍等片刻再试。已显示普通画面。',
      ),
      (
        'virtual_display_host_limit',
        'Window matching did not start: the other computer has reached its limit of virtual '
            'displays; try again once another connection has let one go. Showing the normal '
            'picture.',
        '画面匹配窗口没能开启：对方电脑上的虚拟显示器已达上限，等其他连接释放后再试。已显示普通画面。',
      ),
    ]) {
      test(code, () {
        expect(_text(_en, MatchWindowNoticeKind.startFailed, code), en);
        expect(_text(_zh, MatchWindowNoticeKind.startFailed, code), zh);
      });
    }

    test('a code with no words of its own is given as it is, so that it can be reported', () {
      expect(
        _text(_en, MatchWindowNoticeKind.startFailed, 'brand_new_code'),
        'Window matching did not start: the other computer reported an error that this '
        'version does not know (brand_new_code). Showing the normal picture.',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.startFailed, 'brand_new_code'),
        '画面匹配窗口没能开启：对方电脑返回了这个版本不认识的错误（brand_new_code）。已显示普通画面。',
      );
    });

    test('no code at all says that none was given', () {
      expect(
        _text(_en, MatchWindowNoticeKind.startFailed),
        'Window matching did not start: no reason was given. Showing the normal picture.',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.startFailed),
        '画面匹配窗口没能开启：对方电脑没有说明原因。已显示普通画面。',
      );
    });
  });

  group('the other computer, somebody else, a size', () {
    test('the other computer put the desktop back with its own controls', () {
      expect(
        _text(_en, MatchWindowNoticeKind.hostRestored, kMatchWindowHostRestored),
        'The other computer ended window matching with its local controls and put the desktop '
        'back. Showing the normal picture; you can turn it on again from the display menu.',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.hostRestored, kMatchWindowHostRestored),
        '对方电脑用本地的恢复控件结束了画面匹配窗口，桌面已恢复。已显示普通画面，需要时可以在显示器菜单里重新开启。',
      );
    });

    test('the other computer ended it, without and with a reason', () {
      expect(
        _text(_en, MatchWindowNoticeKind.hostEnded),
        'The other computer ended window matching. Showing the normal picture; you can turn it '
        'on again from the display menu.',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.hostEnded),
        '对方电脑结束了画面匹配窗口，已显示普通画面。需要时可以在显示器菜单里重新开启。',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.hostEnded, 'virtual_display_accessibility_denied'),
        '画面匹配窗口已结束：对方电脑没有给应用辅助功能权限，没法移动窗口，请在对方的系统设置里允许。'
        '已显示普通画面。',
      );
    });

    test('taken over: who, which picture is shown, and how to get it back', () {
      expect(
        _text(_en, MatchWindowNoticeKind.takenOver, kMatchWindowTakenOver, 'Alex'),
        'Window matching was taken over by Alex. Showing the normal picture; to get it back, '
        'take it over from the display menu.',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.takenOver, kMatchWindowTakenOver, '小陈'),
        '画面匹配窗口已被 小陈 接管，已显示普通画面。想拿回来，可以在显示器菜单里接管。',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.takenOver, kMatchWindowTakenOver),
        '画面匹配窗口已被另一个连接接管，已显示普通画面。想拿回来，可以在显示器菜单里接管。',
      );
    });

    test('a size that was not taken: the picture keeps its size, and tries again', () {
      expect(
        _text(_en, MatchWindowNoticeKind.resizeFailed, 'virtual_display_invalid_size'),
        'Window matching could not follow the window size: the window size is out of the range '
        'the other computer can make; resize the window and try again. The picture keeps its '
        'last size and tries again when the window changes.',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.resizeFailed, 'virtual_display_creation_failed'),
        '画面匹配窗口没能跟上窗口大小：对方电脑没能创建出虚拟屏，请稍后再试。画面保持原来的大小，窗口再变化时会重试。',
      );
    });

    test('somebody else has it: who, and what to do where the user may take it over', () {
      expect(
        _text(_en, MatchWindowNoticeKind.occupied, kMatchWindowOccupied, 'Alex'),
        'Window matching did not start: Alex is using it. Showing the normal picture.',
      );
      expect(
        _text(_zh, MatchWindowNoticeKind.occupied, kMatchWindowOccupied, 'Alex', false),
        '画面匹配窗口没能开启：Alex 正在使用。已显示普通画面。先接手控制，才能接管。',
      );
    });

    test('a takeover that did not work says why, and what to do', () {
      expect(
        _text(_zh, MatchWindowNoticeKind.takeOverFailed, 'control_required'),
        '没能接管画面匹配窗口：你没有控制权，请先接手控制',
      );
      expect(
        _text(_en, MatchWindowNoticeKind.takeOverFailed, 'virtual_display_move_failed'),
        'Could not take over window matching: the other connection did not let go in time, try '
        'again in a moment',
      );
    });
  });

  group('whatever the kind and the code', () {
    const codes = <String?>[
      null,
      'control_required',
      'timeout',
      'rate_limited',
      'virtual_display_disabled',
      'virtual_display_unsupported',
      'virtual_display_permission_denied',
      'virtual_display_session_limit',
      'virtual_display_host_limit',
      'virtual_display_invalid_size',
      'virtual_display_creation_failed',
      'virtual_display_not_found',
      'virtual_display_occupied',
      'virtual_display_accessibility_denied',
      'virtual_display_move_failed',
      'virtual_display_taken_over',
      kMatchWindowHostRestored,
      'something_unforeseen',
    ];
    for (final l in [_en, _zh]) {
      test('${l.localeName}: it is a sentence, with no catch-all', () {
        for (final kind in MatchWindowNoticeKind.values) {
          for (final code in codes) {
            final text = _text(l, kind, code, 'Alex');
            final label = '$kind $code';
            expect(text, isNotEmpty, reason: label);
            expect(text, isNot(contains('出了点问题')), reason: label);
            expect(text.toLowerCase(), isNot(contains('went wrong')), reason: label);
            // Placeholders are filled.
            expect(text, isNot(contains('{')), reason: label);
          }
        }
      });
    }
  });
}
