import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'host_approval_page.dart';

/// Name of the route of the approval page.
const String hostApprovalRouteName = 'host-approval';

/// Puts the approval page on top of whatever is on screen while [requests] holds a request, and
/// takes it away when the request is answered, withdrawn or expires.
///
/// [requests] is the request to show now (null when there is none): the phone's pending
/// approvals, where a tap on the notification also selects its request. Whoever comes back to the
/// app, from the background or through that notification, finds the page already there. When the
/// selection moves to another request the page is replaced; the request it leaves stays pending
/// and comes back when it is selected again. Does nothing without [requests].
class HostApprovalWatcher extends StatefulWidget {
  const HostApprovalWatcher({super.key, required this.requests, required this.child});

  final ValueListenable<IncomingRequest?>? requests;
  final Widget child;

  @override
  State<HostApprovalWatcher> createState() => _HostApprovalWatcherState();
}

/// One page on the navigator, for one request.
class _Shown {
  _Shown(this.request);

  final IncomingRequest request;
  late final Route<void> route;

  /// The page was closed on purpose (answered, ended, replaced), so a closed route is expected.
  bool closed = false;
}

class _HostApprovalWatcherState extends State<HostApprovalWatcher> with WidgetsBindingObserver {
  _Shown? _shown;

  /// The request the person answered on the page. The selection may still name it for a moment.
  IncomingRequest? _answered;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.requests?.addListener(_sync);
    // A request may be waiting already (the app was opened from its notification).
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didUpdateWidget(HostApprovalWatcher old) {
    super.didUpdateWidget(old);
    if (old.requests == widget.requests) return;
    old.requests?.removeListener(_sync);
    widget.requests?.addListener(_sync);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.requests?.removeListener(_sync);
    // The navigator goes with the app; the page is left to it.
    _shown?.closed = true;
    _shown = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync();
  }

  void _sync() {
    if (!mounted) return;
    var want = widget.requests?.value;
    if (identical(want, _answered)) {
      want = null;
    } else {
      _answered = null;
    }
    final shown = _shown;
    if (shown != null && identical(shown.request, want) && shown.route.isActive) return;
    if (shown != null) {
      _shown = null;
      _remove(shown);
    }
    if (want != null) _present(want);
  }

  void _present(IncomingRequest request) {
    final shown = _Shown(request);
    shown.route = MaterialPageRoute<void>(
      settings: const RouteSettings(name: hostApprovalRouteName),
      fullscreenDialog: true,
      builder: (_) => HostApprovalPage(request: request, onClose: () => _finish(shown)),
    );
    _shown = shown;
    Navigator.of(context).push(shown.route).then((_) {
      // Something else took the page off the navigator while the request is still to be
      // answered: put it back rather than leave the request without a place to answer it.
      if (!shown.closed && identical(_shown, shown) && mounted) {
        _shown = null;
        _sync();
      }
    });
  }

  /// The page is done: the request was answered, or ended by itself.
  void _finish(_Shown shown) {
    _answered = shown.request;
    if (identical(_shown, shown)) _shown = null;
    _remove(shown);
  }

  void _remove(_Shown shown) {
    shown.closed = true;
    final route = shown.route;
    final navigator = route.navigator;
    if (navigator == null || !route.isActive) return;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
