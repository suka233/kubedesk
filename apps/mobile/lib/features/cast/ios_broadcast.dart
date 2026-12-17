import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

class IosCastButton extends StatefulWidget {
  const IosCastButton({super.key});

  @override
  State<IosCastButton> createState() => _IosCastButtonState();
}

class _IosCastButtonState extends State<IosCastButton> {
  late final _cast = KubeDeskClient.instance.cast;
  late final _sending = _cast.sending;

  Future<void> _open(CastSending? active) async {
    final sending =
        active ??
        await showDialog<CastSending>(
          context: context,
          builder: (_) => _ChooseReceiver(cast: _cast),
        );
    if (sending == null) return;
    if (mounted) await showIosBroadcast(context, sending);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: _sending,
    builder: (context, snapshot) {
      final active = snapshot.data?.firstOrNull;
      return TextButton.icon(
        onPressed: () => _open(active),
        icon: const Icon(Icons.cast),
        label: active == null
            ? const Text('Screen broadcast')
            : StreamBuilder(
                stream: active.state,
                initialData: active.currentState,
                builder: (context, state) => Text(_status(context, state.data!, active)),
              ),
      );
    },
  );
}

class _ChooseReceiver extends StatefulWidget {
  const _ChooseReceiver({required this.cast});

  final CastApi cast;

  @override
  State<_ChooseReceiver> createState() => _ChooseReceiverState();
}

class _ChooseReceiverState extends State<_ChooseReceiver> {
  late final _targets = widget.cast.targets.first;
  final _code = TextEditingController();
  CastTarget? _target;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _prepare(CastTarget target) async {
    final code = _code.text;
    if (code.isNotEmpty && code.length != 6) {
      setState(() => _error = 'Enter the six-digit code shown on the receiver.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final sources = await widget.cast.sources();
      final screen = sources.where((source) => source.kind == CastSourceKind.display).firstOrNull;
      if (!mounted) return;
      if (screen == null) throw const KdError(KdErrorCode.castUnsupported);
      final sending = await widget.cast
          .startCast(target, CastOptions(source: screen), code: code.isEmpty ? null : code)
          .result;
      if (mounted) {
        Navigator.of(context).pop(sending);
      } else {
        await sending.stop();
      }
    } on KdError catch (error) {
      if (mounted) setState(() => _error = _failure(error.code));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Screen broadcast'),
    scrollable: true,
    content: FutureBuilder(
      future: _targets,
      builder: (context, snapshot) {
        final targets = snapshot.data;
        if (targets == null) return const Center(child: CircularProgressIndicator());
        if (targets.isEmpty) {
          return const Text('Open Receive Cast on another device and scan its QR code.');
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<CastTarget>(
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Receiver'),
              items: [
                for (final target in targets)
                  DropdownMenuItem(
                    value: target,
                    child: Text(target.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy ? null : (target) => setState(() => _target = target),
            ),
            TextField(
              controller: _code,
              enabled: !_busy,
              decoration: InputDecoration(labelText: 'Cast code', errorText: _error),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              maxLength: 6,
            ),
          ],
        );
      },
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.actionCancel),
      ),
      if (_target case final target?)
        FilledButton(
          onPressed: _busy ? null : () => _prepare(target),
          child: const Text('Continue'),
        ),
    ],
  );
}

Future<void> showIosBroadcast(BuildContext context, CastSending sending) async {
  await showDialog<void>(
    context: context,
    builder: (context) => StreamBuilder(
      stream: sending.state,
      initialData: sending.currentState,
      builder: (context, snapshot) {
        final state = snapshot.data!;
        final waiting = state.phase == CastSendingPhase.waitingBroadcast;
        return AlertDialog(
          title: Text(sending.target.name),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_status(context, state, sending)),
              if (waiting)
                const SizedBox(
                  width: 54,
                  height: 54,
                  child: UiKitView(viewType: 'com.usekube.kubedesk/broadcast_picker'),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(waiting ? context.l10n.actionCancel : context.l10n.actionClose),
            ),
            if (!waiting && state.phase != CastSendingPhase.ended)
              TextButton(
                onPressed: () async {
                  try {
                    await sending.stop();
                  } on KdError catch (error) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(_failure(error.code))),
                      );
                    }
                  }
                },
                child: Text(context.l10n.hostStop),
              ),
          ],
        );
      },
    ),
  );
  if (sending.currentState.phase == CastSendingPhase.waitingBroadcast) {
    await sending.stop();
  }
}

String _status(BuildContext context, CastSendingState state, CastSending sending) =>
    switch (state.phase) {
      CastSendingPhase.waitingBroadcast => 'Tap the broadcast button, then tap Start Broadcast.',
      CastSendingPhase.connecting => context.l10n.connectProgressTitle(sending.target.name),
      CastSendingPhase.waitingApproval => context.l10n.connectStageWaiting,
      CastSendingPhase.live => context.l10n.hostActiveTitle,
      CastSendingPhase.ended => _failure(state.reason),
    };

String _failure(String? reason) => switch (reason) {
  'normal' || 'local' => 'Screen broadcast ended.',
  KdErrorCode.castCodeWrong => 'The cast code is incorrect.',
  KdErrorCode.castCodeExpired => 'Prepare a new broadcast with the current cast code.',
  KdErrorCode.castRejected => 'The receiver declined the broadcast.',
  KdErrorCode.castBusy => 'A screen broadcast is already prepared or running.',
  KdErrorCode.castUnsupported => 'A compatible screen encoder is unavailable.',
  KdErrorCode.castPolicyDenied => 'The current policy blocks screen broadcasting.',
  _ => 'The cast receiver could not be reached.',
};
