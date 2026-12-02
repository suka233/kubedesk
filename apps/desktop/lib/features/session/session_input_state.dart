import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'session_assist.dart';
import 'session_health.dart';
import 'session_streams.dart';

/// Why the picture does not send mouse and keyboard input to the other
/// computer.
enum InputBlock {
  /// Input is sent.
  none,

  /// The user switched view-only mode on; one click turns it off.
  viewOnly,

  /// The other side did not grant keyboard and mouse control. Only they can
  /// change it.
  hostDenied,

  /// The link is stalled or reconnecting, so nothing can arrive. The overlay
  /// over the picture says so; there is no separate notice.
  linkPaused,
}

/// What the notice over the picture talks about. The first two come with an
/// input that is not sent; [hostCannotApply] does not: the other computer
/// reports that it may not apply what it receives, but everything is still
/// sent (the person there may fix it any moment, or the report may be wrong).
enum InputNotice { viewOnly, hostDenied, hostCannotApply }

/// What the user just tried on a picture that does not send input.
enum InputAttempt {
  /// The pointer entered the picture.
  hover,

  /// A mouse button went down on the picture.
  press,

  /// A character key went down while the picture had the keyboard.
  key,
}

/// Live [InputBlock] of one session. A link that is down comes first (nothing
/// else matters while nothing arrives). A denial by the other side wins over
/// the local view-only switch, because switching that off would change
/// nothing. What the other computer reports about applying input
/// ([issue]) never blocks anything.
class InputBlockLive extends ChangeNotifier implements ValueListenable<InputBlock> {
  InputBlockLive(this._live, this._assist, [this._health]) {
    _live.viewOnly.addListener(_recompute);
    _assist?.granted.addListener(_recompute);
    _health?.link.addListener(_recompute);
    _health?.hostInput.addListener(_recompute);
    _value = _compute();
    _issue = _computeIssue();
  }

  final SessionLive _live;
  final SessionAssistLive? _assist;
  final SessionHealthLive? _health;
  late InputBlock _value;
  late HostInputIssue? _issue;

  @override
  InputBlock get value => _value;

  /// Why the other computer says it cannot apply input; null while it can.
  /// Input is sent regardless.
  HostInputIssue? get issue => _issue;

  /// Whether the user should be told that the other computer may not apply
  /// what is sent: input flows, and the other computer says it cannot cope.
  bool get warns => _value == InputBlock.none && _issue != null;

  /// What a notice would be about right now; null when there is nothing to say.
  InputNotice? get notice => switch (_value) {
    InputBlock.viewOnly => InputNotice.viewOnly,
    InputBlock.hostDenied => InputNotice.hostDenied,
    InputBlock.linkPaused => null,
    InputBlock.none => _issue != null ? InputNotice.hostCannotApply : null,
  };

  InputBlock _compute() {
    final health = _health;
    if (health != null && health.link.value.health != LinkHealth.good) {
      return InputBlock.linkPaused;
    }
    if (!assistAllows(_assist, SessionPermission.input)) return InputBlock.hostDenied;
    return _live.viewOnly.value ? InputBlock.viewOnly : InputBlock.none;
  }

  HostInputIssue? _computeIssue() => _health?.hostInput.value.issue;

  void _recompute() {
    final next = _compute();
    final before = _value;
    _value = next;
    final issue = _computeIssue();
    if (next == before && issue == _issue) return;
    _issue = issue;
    notifyListeners();
  }

  @override
  void dispose() {
    _live.viewOnly.removeListener(_recompute);
    _assist?.granted.removeListener(_recompute);
    _health?.link.removeListener(_recompute);
    _health?.hostInput.removeListener(_recompute);
    super.dispose();
  }
}
