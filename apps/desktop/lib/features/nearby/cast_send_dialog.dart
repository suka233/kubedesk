import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'cast_hub.dart';
import 'cast_texts.dart';

/// Opens the dialog that sets up a cast to [target]: what to show, the options, the cast
/// code, and then the progress of connecting. [hub] is the running client's when null.
Future<void> showCastDialog(BuildContext context, {required CastTarget target, CastHub? hub}) {
  final shared = hub ?? CastHub.current;
  return showDialog<void>(
    context: context,
    builder: (_) => CastDialog(hub: shared, target: target),
  );
}

enum _Step { form, working, live, ended, failed }

/// The content of [showCastDialog]. It starts the cast and follows it through to the end.
class CastDialog extends StatefulWidget {
  const CastDialog({super.key, required this.hub, required this.target});

  final CastHub hub;
  final CastTarget target;

  @override
  State<CastDialog> createState() => _CastDialogState();
}

class _CastDialogState extends State<CastDialog> {
  final TextEditingController _code = TextEditingController();
  final FocusNode _codeFocus = FocusNode();
  List<CastSource>? _sources;
  bool _sourcesFailed = false;
  CastSource? _picked;
  bool _audio = true;
  bool _control = false;
  bool _useCode = false;
  bool _codeInvalid = false;

  _Step _step = _Step.form;
  CastSendingPhase _phase = CastSendingPhase.connecting;

  /// The security code to compare with the other device while it is asked to allow.
  String? _sas;
  Object? _error;
  ClientAttempt<CastSending>? _attempt;
  StreamSubscription<CastSendingState>? _sendingState;
  CastEndReason? _endReason;
  Set<String> _before = const {};

  CastApi get _cast => widget.hub.cast;
  CastTarget get _target => widget.target;
  bool get _codeShown => !_target.trusted || _useCode;

  @override
  void initState() {
    super.initState();
    widget.hub.addListener(_onHub);
    unawaited(_loadSources());
  }

  @override
  void dispose() {
    final attempt = _attempt;
    // Leaving while the other device has not answered is giving up on the cast.
    if (attempt != null && _step == _Step.working) {
      unawaited(attempt.cancel().catchError((Object _) {}));
    }
    widget.hub.removeListener(_onHub);
    unawaited(_sendingState?.cancel());
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _loadSources() async {
    setState(() {
      _sources = null;
      _sourcesFailed = false;
    });
    try {
      final sources = await _cast.sources();
      if (!mounted) return;
      setState(() {
        _sources = sources;
        _picked =
            sources.where((s) => s.kind == CastSourceKind.display).firstOrNull ??
            sources.firstOrNull;
      });
    } on Object catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'nearby',
          context: ErrorDescription('while listing cast sources'),
          silent: true,
        ),
      );
      if (mounted) setState(() => _sourcesFailed = true);
    }
  }

  Future<void> _start() async {
    final picked = _picked;
    if (picked == null || _step != _Step.form) return;
    final code = _code.text.trim();
    if (_codeShown && code.isNotEmpty && code.length != 6) {
      setState(() => _codeInvalid = true);
      return;
    }
    _before = {for (final c in widget.hub.sending) c.id};
    setState(() {
      _step = _Step.working;
      _phase = CastSendingPhase.connecting;
      _sas = null;
      _error = null;
      _codeInvalid = false;
    });
    final attempt = _cast.startCast(
      _target,
      CastOptions(source: picked, withAudio: _audio, allowControl: _control),
      code: _codeShown && code.isNotEmpty ? code : null,
    );
    _attempt = attempt;
    try {
      final sending = await attempt.result;
      if (!mounted || !identical(_attempt, attempt)) return;
      _sendingState = sending.state.listen(_onSendingState);
      final state = sending.currentState;
      if (state.phase == CastSendingPhase.ended) {
        _onSendingState(state);
      } else {
        setState(() => _step = _Step.live);
      }
    } on Object catch (error) {
      if (!mounted || !identical(_attempt, attempt)) return;
      setState(() {
        _error = error;
        _step = _Step.failed;
      });
    }
  }

  void _onSendingState(CastSendingState state) {
    if (!mounted || state.phase != CastSendingPhase.ended || _step == _Step.ended) return;
    setState(() {
      _endReason = state.endReason;
      _step = _Step.ended;
    });
  }

  /// Follows the phase of the cast being set up: the hub has it as soon as it exists.
  void _onHub() {
    if (!mounted || _step != _Step.working) return;
    final mine = widget.hub.sending
        .where((c) => !_before.contains(c.id) && c.target.id == _target.id)
        .firstOrNull;
    if (mine == null) return;
    final phase = widget.hub.phaseOf(mine.id);
    final sas = widget.hub.sasOf(mine.id);
    if (phase == CastSendingPhase.ended || (phase == _phase && sas == _sas)) return;
    setState(() {
      _phase = phase;
      _sas = sas;
    });
  }

  Future<void> _giveUp() async {
    final attempt = _attempt;
    _attempt = null;
    setState(() => _step = _Step.form);
    if (attempt != null) await attempt.cancel().catchError((Object _) {});
  }

  void _typeCodeAgain() {
    setState(() {
      _step = _Step.form;
      _useCode = true;
      _code.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _codeFocus.requestFocus();
    });
  }

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final canStart = _picked != null;
    final (actions, body) = switch (_step) {
      _Step.form => (
        <Widget>[
          TextButton(onPressed: _close, child: Text(l.actionCancel)),
          FilledButton(
            key: const ValueKey('cast-start'),
            onPressed: canStart ? () => unawaited(_start()) : null,
            child: Text(l.castStart),
          ),
        ],
        _form(context),
      ),
      _Step.working => (
        <Widget>[TextButton(onPressed: _giveUp, child: Text(l.actionCancel))],
        _progress(context),
      ),
      _Step.live => (
        <Widget>[
          TextButton(
            key: const ValueKey('cast-live-stop'),
            style: TextButton.styleFrom(foregroundColor: context.kd.danger),
            onPressed: () {
              unawaited(widget.hub.stopAll());
              _close();
            },
            child: Text(l.castStop),
          ),
          FilledButton(
            key: const ValueKey('cast-live-done'),
            autofocus: true,
            onPressed: _close,
            child: Text(l.actionDone),
          ),
        ],
        _live(context),
      ),
      _Step.ended => (
        <Widget>[TextButton(onPressed: _close, child: Text(l.actionClose))],
        _status(
          context,
          CastErrorInfo(
            icon: Icons.cast_rounded,
            tone: KdTone.neutral,
            title: l.castPhaseEnded,
            body: castEndedText(l, _endReason),
          ),
        ),
      ),
      _Step.failed => (
        _failureActions(context),
        _status(context, describeCastError(l, _error ?? '')),
      ),
    };
    return KdDialog(
      title: l.castDialogTitle(_target.name),
      icon: Icons.cast_rounded,
      maxWidth: 560,
      actions: actions,
      child: AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [...previous, ?current],
          ),
          child: KeyedSubtree(
            key: ValueKey(_step),
            // Every step is as wide as the dialog, so that what is short sits in its middle.
            child: SizedBox(width: double.infinity, child: body),
          ),
        ),
      ),
    );
  }

  // The form ------------------------------------------------------------------------------

  Widget _form(BuildContext context) {
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!_target.acceptsCasts) ...[
          KdBanner(
            key: const ValueKey('cast-not-receiving'),
            tone: KdTone.neutral,
            title: l.castTargetNotReady,
            message: l.castTargetNotReadyTip,
          ),
          const SizedBox(height: KdTokens.s16),
        ],
        KdSectionHeader(l.castContentTitle.toUpperCase()),
        _content(context),
        const SizedBox(height: KdTokens.s16),
        KdSectionHeader(l.castOptionsTitle.toUpperCase()),
        _options(context),
        const SizedBox(height: KdTokens.s16),
        KdSectionHeader(l.castCodeTitle.toUpperCase()),
        _codeBlock(context),
        const SizedBox(height: KdTokens.s8),
      ],
    );
  }

  Widget _content(BuildContext context) {
    final l = context.l10n;
    final sources = _sources;
    if (_sourcesFailed) {
      return KdBanner(
        tone: KdTone.warning,
        title: l.castContentNone,
        actions: [OutlinedButton(onPressed: _loadSources, child: Text(l.actionRetry))],
      );
    }
    if (sources == null) {
      return Row(
        children: [
          const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Text(
              l.castContentLoading,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
            ),
          ),
        ],
      );
    }
    if (sources.isEmpty) return KdBanner(tone: KdTone.warning, title: l.castContentNone);
    final displays = [
      for (final s in sources)
        if (s.kind == CastSourceKind.display) s,
    ];
    final windows = [
      for (final s in sources)
        if (s.kind == CastSourceKind.window) s,
    ];
    // One screen and nothing else to pick: there is nothing to choose.
    if (displays.length == 1 && windows.isEmpty) {
      return _SourceTile(source: displays.single, label: l.castContentSingle, quiet: true);
    }
    final titled = displays.isNotEmpty && windows.isNotEmpty;
    Widget group(String title, List<CastSource> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (titled)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s8),
            child: Text(
              title,
              style: Theme.of(
                context,
              ).textTheme.labelMedium!.copyWith(color: context.kd.textTertiary),
            ),
          ),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = (constraints.maxWidth - KdTokens.s8) / 2;
            return Wrap(
              spacing: KdTokens.s8,
              runSpacing: KdTokens.s8,
              children: [
                for (final s in items)
                  SizedBox(
                    width: width,
                    child: _SourceTile(
                      key: ValueKey('cast-source-${s.kind.name}-${s.id}'),
                      source: s,
                      selected: _picked?.id == s.id && _picked?.kind == s.kind,
                      onTap: () => setState(() => _picked = s),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (displays.isNotEmpty) group(l.castContentScreens, displays),
        if (displays.isNotEmpty && windows.isNotEmpty) const SizedBox(height: KdTokens.s12),
        if (windows.isNotEmpty) group(l.castContentWindows, windows),
      ],
    );
  }

  Widget _options(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: t.outline),
      ),
      child: Column(
        children: [
          KdSettingRow(
            title: l.castOptionAudio,
            subtitle: l.castOptionAudioBody,
            leading: Icon(Icons.volume_up_outlined, size: 20, color: t.textSecondary),
            trailing: Switch(
              key: const ValueKey('cast-option-audio'),
              value: _audio,
              onChanged: (v) => setState(() => _audio = v),
            ),
          ),
          Divider(height: 1, color: t.outline),
          KdSettingRow(
            title: l.castOptionControl,
            subtitle: l.castOptionControlBody,
            leading: Icon(
              Icons.mouse_outlined,
              size: 20,
              color: _control ? t.warning : t.textSecondary,
            ),
            trailing: Switch(
              key: const ValueKey('cast-option-control'),
              value: _control,
              onChanged: (v) => setState(() => _control = v),
            ),
          ),
        ],
      ),
    );
  }

  Widget _codeBlock(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    if (!_codeShown) {
      return Container(
        key: const ValueKey('cast-code-trusted'),
        padding: const EdgeInsets.all(KdTokens.s12),
        decoration: BoxDecoration(
          color: t.successSoft,
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        ),
        child: Row(
          children: [
            Icon(Icons.verified_user_outlined, size: 20, color: t.success),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                l.castCodeTrusted,
                style: text.bodyMedium!.copyWith(color: t.textPrimary),
              ),
            ),
            TextButton(
              key: const ValueKey('cast-code-use'),
              onPressed: () {
                setState(() => _useCode = true);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _codeFocus.requestFocus();
                });
              },
              child: Text(l.castCodeUse),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        KdCodeInput(
          key: const ValueKey('cast-code-input'),
          controller: _code,
          focusNode: _codeFocus,
          error: _codeInvalid,
          semanticsLabel: l.castCodeSemantics,
          onChanged: (_) {
            if (_codeInvalid) setState(() => _codeInvalid = false);
          },
          onSubmitted: (_) => unawaited(_start()),
        ),
        const SizedBox(height: KdTokens.s8),
        Text(
          _codeInvalid ? l.castCodeInvalid : l.castCodeHint,
          style: text.bodySmall!.copyWith(color: _codeInvalid ? t.danger : t.textTertiary),
        ),
      ],
    );
  }

  // Connecting ----------------------------------------------------------------------------

  Widget _progress(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final waiting = _phase == CastSendingPhase.waitingApproval;
    final name = _target.name;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: waiting ? t.warningSoft : t.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(
                waiting ? Icons.hourglass_top_rounded : Icons.cast_rounded,
                size: 28,
                color: waiting ? t.warning : t.accent,
              ),
            ),
            const SizedBox(height: KdTokens.s16),
            Text(
              waiting ? l.castPhaseWaiting(name) : l.castPhaseConnecting(name),
              textAlign: TextAlign.center,
              style: text.titleMedium!.copyWith(color: t.textPrimary),
            ),
            if (waiting) ...[
              const SizedBox(height: KdTokens.s4),
              Text(
                l.castPhaseWaitingBody,
                textAlign: TextAlign.center,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
              // Only a cast that is allowed by a person has a code; one with a cast code or from
              // a trusted device goes in without.
              if (_sas != null) ...[
                const SizedBox(height: KdTokens.s16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: KdSafetyCode(
                    code: _sas!,
                    title: l.nearbySasTitle,
                    hint: l.nearbySasSenderHint(name),
                  ),
                ),
              ],
            ],
            const SizedBox(height: KdTokens.s20),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: KdProgressBar(
                value: null,
                tone: waiting ? KdTone.warning : KdTone.accent,
                height: 4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _live(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final source = _picked;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(color: t.successSoft, shape: BoxShape.circle),
              child: Icon(Icons.cast_connected_rounded, size: 28, color: t.success),
            ),
            const SizedBox(height: KdTokens.s16),
            Text(
              l.castPhaseLive(_target.name),
              textAlign: TextAlign.center,
              style: text.titleMedium!.copyWith(color: t.textPrimary),
            ),
            if (source != null) ...[
              const SizedBox(height: KdTokens.s4),
              Text(
                source.name,
                textAlign: TextAlign.center,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // Outcome -------------------------------------------------------------------------------

  Widget _status(BuildContext context, CastErrorInfo info) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(color: info.tone.background(t), shape: BoxShape.circle),
              child: Icon(info.icon, size: 28, color: info.tone.foreground(t)),
            ),
            const SizedBox(height: KdTokens.s16),
            Text(
              info.title,
              textAlign: TextAlign.center,
              style: text.titleMedium!.copyWith(color: t.textPrimary),
            ),
            const SizedBox(height: KdTokens.s8),
            Text(
              info.body,
              textAlign: TextAlign.center,
              style: text.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _failureActions(BuildContext context) {
    final l = context.l10n;
    final info = describeCastError(l, _error ?? '');
    final retry = info.codeRelated
        ? FilledButton(
            key: const ValueKey('cast-change-code'),
            onPressed: _typeCodeAgain,
            child: Text(l.castChangeCode),
          )
        : FilledButton(
            key: const ValueKey('cast-retry'),
            onPressed: () => setState(() => _step = _Step.form),
            child: Text(l.castRetry),
          );
    return [TextButton(onPressed: _close, child: Text(l.actionClose)), retry];
  }
}

/// One thing that can be cast: a screen or a window, drawn in its shape, with its name and
/// size. With [onTap] it is a choice; without, a line that only tells what will be shown.
class _SourceTile extends StatelessWidget {
  const _SourceTile({
    super.key,
    required this.source,
    this.selected = false,
    this.onTap,
    this.label,
    this.quiet = false,
  });

  final CastSource source;
  final bool selected;
  final VoidCallback? onTap;

  /// Shown in place of the name.
  final String? label;

  /// Drawn as a plain line with no border (there is nothing to choose).
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final window = source.kind == CastSourceKind.window;
    final content = Row(
      children: [
        KdScreenGlyph(
          width: source.width,
          height: source.height,
          window: window,
          selected: selected || quiet,
          size: quiet ? 44 : 52,
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label ?? source.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              Text(
                [
                  if (label != null) source.name,
                  l.castContentSize(source.width, source.height),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ],
          ),
        ),
        if (!quiet)
          Icon(
            selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
            size: 20,
            color: selected ? t.accent : t.outlineStrong,
          ),
      ],
    );
    if (quiet) {
      return Container(
        key: const ValueKey('cast-source-single'),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s8),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        ),
        child: content,
      );
    }
    return Semantics(
      button: true,
      selected: selected,
      label: '${source.name}, ${l.castContentSize(source.width, source.height)}',
      child: KdHover(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => Material(
          color: selected ? t.accentSoft : (hovered ? t.surfaceSunken : t.surface),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
            side: BorderSide(color: selected ? t.accent : t.outline, width: selected ? 1.5 : 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s8),
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}
