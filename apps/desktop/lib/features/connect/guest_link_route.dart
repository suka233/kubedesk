import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'connect_flow.dart';

/// Routes system URLs through the main window's existing connection dialogs.
class GuestLinkRoute extends StatefulWidget {
  const GuestLinkRoute({super.key, required this.arguments, required this.child});

  final List<String> arguments;
  final Widget child;

  @override
  State<GuestLinkRoute> createState() => _GuestLinkRouteState();
}

class _GuestLinkRouteState extends State<GuestLinkRoute> {
  static const _channel = MethodChannel('kubedesk/guest-links');
  final _pending = Queue<String>();
  bool _ready = false;
  bool _routing = false;

  @override
  void initState() {
    super.initState();
    _pending.addAll(widget.arguments.where(joinsAsGuest));
    ConnectFlow.running.addListener(_routeNext);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pending' && _ready) await _takePending();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _ready = true;
      _routeNext();
      unawaited(_takePending());
    });
  }

  Future<void> _takePending() async {
    try {
      final links = await _channel.invokeListMethod<String>('takePending');
      if (!mounted || links == null) return;
      _pending.addAll(links.where(joinsAsGuest));
      _routeNext();
    } on MissingPluginException {
      // This platform has no system URL handler.
    }
  }

  void _routeNext() {
    if (!_ready || _routing || ConnectFlow.running.value || _pending.isEmpty) return;
    unawaited(_open(_pending.removeFirst()));
  }

  Future<void> _open(String link) async {
    _routing = true;
    try {
      await ConnectFlow.runGuest(context, link);
    } finally {
      _routing = false;
      if (mounted) _routeNext();
    }
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    ConnectFlow.running.removeListener(_routeNext);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
