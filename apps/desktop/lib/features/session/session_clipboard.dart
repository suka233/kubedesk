import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/clipboard_memory.dart';
import 'session_assist.dart';

/// What the other computer last put on the clipboard, as the notice tells it.
@immutable
class ClipboardNotice {
  const ClipboardNotice({required this.kind, this.preview, this.count = 1});

  final ClipboardKind kind;

  /// The start of a text; null for anything else, or where it is not known.
  final String? preview;

  /// How many items arrived while the notice was up; they share one notice.
  final int count;

  @override
  bool operator ==(Object other) =>
      other is ClipboardNotice &&
      other.kind == kind &&
      other.preview == preview &&
      other.count == count;

  @override
  int get hashCode => Object.hash(kind, preview, count);
}

/// What the clipboard of one session does by itself: it switches sync on once
/// the session is up and the other side allows it (unless the user left it off
/// for that device), and it keeps the notice that something was copied here.
///
/// It belongs to the session, so it is the same whichever window shows the tab.
class SessionClipboard extends ChangeNotifier {
  SessionClipboard._(this._session) {
    _subscriptions = [
      _session.state.listen(_onState),
      _session.clipboard.events.listen(_onEvent),
      ?assistanceOf(_session)?.permissionChanges.listen((_) => _autoStart()),
    ];
    _autoStart();
  }

  static final Expando<SessionClipboard> _all = Expando('SessionClipboard');

  /// The one of [session], created on first use.
  static SessionClipboard of(RemoteSession session) =>
      _all[session] ??= SessionClipboard._(session);

  /// How long the notice stays after the last thing that arrived.
  static const Duration noticeTime = Duration(milliseconds: 1500);

  /// How many characters of a copied text the notice shows.
  static const int previewLength = 20;

  final RemoteSession _session;
  late List<StreamSubscription<Object?>> _subscriptions;
  Timer? _timer;

  /// Sync was switched on (or the user chose) already; it is never switched on
  /// again by itself in this session.
  bool _decided = false;

  ClipboardNotice? _notice;

  /// The notice that is up, or null.
  ClipboardNotice? get notice => _notice;

  /// Switches sync on or off because the user asked, and remembers it for this
  /// device. Throws what the session throws; nothing is remembered then.
  Future<void> setEnabled(bool enabled) async {
    _decided = true;
    await _session.clipboard.setEnabled(enabled);
    ClipboardMemory.instance?.remember(_session.peerId, enabled);
  }

  void _onState(SessionState state) {
    if (state.isClosed) {
      _timer?.cancel();
      _timer = null;
      for (final subscription in _subscriptions) {
        unawaited(subscription.cancel());
      }
      return;
    }
    _autoStart();
  }

  void _autoStart() {
    if (_decided || _session.currentState.kind != SessionStateKind.connected) return;
    final assistance = assistanceOf(_session);
    final allowed =
        assistance == null ||
        assistance.grantedPermissions.any(
          const {SessionPermission.clipboardRead, SessionPermission.clipboardWrite}.contains,
        );
    if (!allowed) return;
    _decided = true;
    // The user left it off for this device.
    if (ClipboardMemory.instance?.of(_session.peerId) == false || _session.clipboard.enabled) {
      return;
    }
    unawaited(_session.clipboard.setEnabled(true).catchError((Object _) {}));
  }

  void _onEvent(ClipboardEvent event) {
    if (event.direction != ClipboardDirection.received) return;
    _notice = ClipboardNotice(
      kind: event.kind,
      preview: event.kind == ClipboardKind.text ? clipboardPreview(event.summary) : null,
      count: (_notice?.count ?? 0) + 1,
    );
    _timer?.cancel();
    _timer = Timer(noticeTime, () {
      _notice = null;
      notifyListeners();
    });
    notifyListeners();
  }
}

/// The words the core uses for a text it does not describe further.
const _plainSummaries = {'Text', 'Image', 'Files'};

/// The start of the copied text in [summary]: one line of at most
/// [SessionClipboard.previewLength] characters; null where there is nothing to
/// show.
String? clipboardPreview(String summary) {
  final line = summary.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (line.isEmpty || _plainSummaries.contains(line)) return null;
  final runes = line.runes.toList();
  if (runes.length <= SessionClipboard.previewLength) return line;
  return '${String.fromCharCodes(runes.take(SessionClipboard.previewLength))}…';
}

/// Small pill over the picture that says something was copied to this computer.
/// It takes no pointer and no focus.
class ClipboardReceivedNote extends StatelessWidget {
  const ClipboardReceivedNote({super.key, required this.notice});

  final ClipboardNotice notice;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final detail =
        notice.preview ??
        switch (notice.kind) {
          ClipboardKind.text => l.sessionClipboardKindText,
          ClipboardKind.image => l.sessionClipboardKindImage,
          ClipboardKind.files => l.sessionClipboardKindFiles,
        };
    return Semantics(
      liveRegion: true,
      label: '${l.sessionClipboardCopiedHere}: $detail',
      excludeSemantics: true,
      child: IgnorePointer(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: t.surfaceRaised.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: t.outline),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.check_circle_rounded, size: 16, color: t.success),
              const SizedBox(width: 8),
              Text(l.sessionClipboardCopiedHere, style: text.labelLarge),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                ),
              ),
              if (notice.count > 1) ...[
                const SizedBox(width: 8),
                Text(
                  '×${notice.count}',
                  style: text.labelMedium!.copyWith(
                    color: t.textTertiary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
