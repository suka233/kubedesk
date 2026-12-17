import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'cast_error_view.dart';
import 'cast_texts.dart';
import 'cast_tracker.dart';

/// Opens the sheet that sets up a cast to [target]: what to show, the options, the cast code,
/// and then the progress of connecting.
Future<void> showCastSendSheet(
  BuildContext context, {
  required CastTracker tracker,
  required CastTarget target,
}) {
  return showKdSheet<void>(
    context,
    title: context.l10n.castDialogTitle(target.name),
    builder: (_) => CastSendSheet(tracker: tracker, target: target),
  );
}

enum _Step { form, working, live, failed }

/// The content of the sheet of [showCastSendSheet]. It starts the cast and follows it until it
/// is live or fails; closing the sheet while it connects gives up on it.
class CastSendSheet extends StatefulWidget {
  const CastSendSheet({super.key, required this.tracker, required this.target});

  final CastTracker tracker;
  final CastTarget target;

  @override
  State<CastSendSheet> createState() => _CastSendSheetState();
}

class _CastSendSheetState extends State<CastSendSheet> {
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
  Object? _error;
  ClientAttempt<CastSending>? _attempt;
  CastSending? _sending;
  Set<String> _before = const {};

  CastApi get _cast => widget.tracker.cast;
  CastTarget get _target => widget.target;
  bool get _codeShown => !_target.trusted || _useCode;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSources());
  }

  @override
  void dispose() {
    final attempt = _attempt;
    // Leaving while the other device has not answered is giving up on the cast.
    if (attempt != null && _step == _Step.working) {
      unawaited(attempt.cancel().catchError((Object _) {}));
    }
    widget.tracker.removeListener(_onTracker);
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
    } on Object {
      if (mounted) setState(() => _sourcesFailed = true);
    }
  }

  Future<void> _start() async {
    final picked = _picked;
    if (picked == null) return;
    final code = _code.text.trim();
    if (_codeShown && code.isNotEmpty && code.length != 6) {
      setState(() => _codeInvalid = true);
      return;
    }
    _before = {for (final c in widget.tracker.sending) c.id};
    setState(() {
      _step = _Step.working;
      _phase = CastSendingPhase.connecting;
      _error = null;
      _codeInvalid = false;
    });
    widget.tracker.addListener(_onTracker);
    final attempt = _cast.startCast(
      _target,
      CastOptions(source: picked, withAudio: _audio, allowControl: _control),
      code: _codeShown && code.isNotEmpty ? code : null,
    );
    _attempt = attempt;
    try {
      final sending = await attempt.result;
      if (!mounted || !identical(_attempt, attempt)) return;
      _sending = sending;
      setState(() => _step = _Step.live);
    } on Object catch (error) {
      if (!mounted || !identical(_attempt, attempt)) return;
      setState(() {
        _error = error;
        _step = _Step.failed;
      });
    } finally {
      widget.tracker.removeListener(_onTracker);
    }
  }

  /// Follows the phase of the cast being set up: the tracker has it as soon as it exists.
  void _onTracker() {
    if (!mounted || _step != _Step.working) return;
    final mine = widget.tracker.sending
        .where((c) => !_before.contains(c.id) && c.target.id == _target.id)
        .firstOrNull;
    if (mine == null) return;
    _sending = mine;
    final phase = widget.tracker.phaseOf(mine.id);
    if (phase != _phase && phase != CastSendingPhase.ended) setState(() => _phase = phase);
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

  @override
  Widget build(BuildContext context) {
    final body = switch (_step) {
      _Step.form => _form(context),
      _Step.working => _progress(context),
      _Step.live => _live(context),
      _Step.failed => _failure(context),
    };
    return AnimatedSwitcher(
      duration: KdTokens.medium,
      switchInCurve: KdTokens.curve,
      child: KeyedSubtree(key: ValueKey(_step), child: body),
    );
  }

  // The form ------------------------------------------------------------------------------

  Widget _form(BuildContext context) {
    final l = context.l10n;
    final canStart = _picked != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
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
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s8, KdTokens.s20, KdTokens.s16),
          child: FilledButton(
            key: const ValueKey('cast-start'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: canStart ? () => unawaited(_start()) : null,
            child: Text(l.castStart),
          ),
        ),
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
          const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Text(
              l.castContentLoading,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                color: context.kd.textSecondary,
              ),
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
      return _SourceTile(
        source: displays.single,
        label: l.castContentSingle,
        selected: false,
        quiet: true,
      );
    }
    Widget group(String title, List<CastSource> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (displays.isNotEmpty && windows.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s8),
            child: Text(
              title,
              style: Theme.of(context).textTheme.labelMedium!.copyWith(
                color: context.kd.textTertiary,
              ),
            ),
          ),
        for (final s in items)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s8),
            child: _SourceTile(
              source: s,
              selected: identical(_picked, s) || _picked?.id == s.id && _picked?.kind == s.kind,
              onTap: () => setState(() => _picked = s),
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (displays.isNotEmpty) group(l.castContentScreens, displays),
        if (windows.isNotEmpty) group(l.castContentWindows, windows),
      ],
    );
  }

  Widget _options(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return KdListGroup(
      children: [
        _SwitchRow(
          key: const ValueKey('cast-option-audio'),
          title: l.castOptionAudio,
          body: l.castOptionAudioBody,
          value: _audio,
          onChanged: (v) => setState(() => _audio = v),
        ),
        _SwitchRow(
          key: const ValueKey('cast-option-control'),
          title: l.castOptionControl,
          body: l.castOptionControlBody,
          value: _control,
          bodyColor: _control ? t.warning : null,
          onChanged: (v) => setState(() => _control = v),
        ),
      ],
    );
  }

  Widget _codeBlock(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    if (!_codeShown) {
      return Container(
        padding: const EdgeInsets.all(KdTokens.s12),
        decoration: BoxDecoration(
          color: t.successSoft,
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          border: Border.all(color: t.success.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.verified_user_outlined, size: 20, color: t.success),
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: Text(
                    l.castCodeTrusted,
                    style: text.bodyMedium!.copyWith(color: t.textPrimary),
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('cast-use-code'),
                onPressed: () => setState(() => _useCode = true),
                child: Text(l.castCodeUse),
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        KdCodeInput(
          key: const ValueKey('cast-code'),
          controller: _code,
          focusNode: _codeFocus,
          error: _codeInvalid,
          semanticsLabel: l.castCodeSemantics,
          boxSize: const Size(44, 56),
          onChanged: (_) {
            if (_codeInvalid) setState(() => _codeInvalid = false);
          },
        ),
        const SizedBox(height: KdTokens.s8),
        Text(
          _codeInvalid ? l.castCodeInvalid : l.castCodeHint,
          key: const ValueKey('cast-code-hint'),
          style: text.bodySmall!.copyWith(color: _codeInvalid ? t.danger : t.textTertiary),
        ),
      ],
    );
  }

  // Progress ------------------------------------------------------------------------------

  Widget _progress(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final waiting = _phase == CastSendingPhase.waitingApproval;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s8, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              children: [
                SizedBox(
                  width: 56,
                  height: 56,
                  child: waiting
                      ? DecoratedBox(
                          decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
                          child: Icon(Icons.hourglass_top_rounded, size: 28, color: t.accent),
                        )
                      : const Padding(
                          padding: EdgeInsets.all(12),
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(
                  key: const ValueKey('cast-phase'),
                  waiting ? l.castPhaseWaiting(_target.name) : l.castPhaseConnecting(_target.name),
                  textAlign: TextAlign.center,
                  style: text.titleLarge!.copyWith(color: t.textPrimary),
                ),
                if (waiting) ...[
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    l.castPhaseWaitingBody,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: KdTokens.s24),
          OutlinedButton(
            key: const ValueKey('cast-cancel'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => unawaited(_giveUp()),
            child: Text(l.castCancel),
          ),
        ],
      ),
    );
  }

  Widget _live(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final screen = _sending?.receiverScreen;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s8, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(color: t.successSoft, shape: BoxShape.circle),
                  child: Icon(Icons.cast_connected_rounded, size: 28, color: t.success),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(
                  key: const ValueKey('cast-phase'),
                  l.castPhaseLive(_target.name),
                  textAlign: TextAlign.center,
                  style: text.titleLarge!.copyWith(color: t.textPrimary),
                ),
                if (screen != null) ...[
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    l.castSendingScreen(
                      screen.pixelWidth,
                      screen.pixelHeight,
                      screen.refreshHz.round(),
                    ),
                    textAlign: TextAlign.center,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: KdTokens.s24),
          FilledButton(
            key: const ValueKey('cast-done'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.castDone),
          ),
        ],
      ),
    );
  }

  Widget _failure(BuildContext context) {
    final l = context.l10n;
    final info = describeCastError(l, _error ?? const KdError('unknown'), fromIos: localIsIos);
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s8, KdTokens.s20, KdTokens.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CastErrorView(info: info),
          const SizedBox(height: KdTokens.s24),
          if (info.codeRelated)
            FilledButton(
              key: const ValueKey('cast-type-code'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: _typeCodeAgain,
              child: Text(l.castChangeCode),
            )
          else
            FilledButton(
              key: const ValueKey('cast-retry'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: () => unawaited(_start()),
              child: Text(l.castRetry),
            ),
          const SizedBox(height: KdTokens.s8),
          OutlinedButton(
            key: const ValueKey('cast-close'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.actionClose),
          ),
        ],
      ),
    );
  }
}

/// One thing that can be cast: its shape, its name and its size, to pick when there is more
/// than one. [quiet] draws it as plain information, with no choice to make.
class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.source,
    required this.selected,
    this.onTap,
    this.label,
    this.quiet = false,
  });

  final CastSource source;
  final bool selected;
  final VoidCallback? onTap;
  final String? label;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final window = source.kind == CastSourceKind.window;
    final size = l.castContentSize(source.width, source.height);
    return Semantics(
      button: onTap != null,
      selected: selected,
      label: '${label ?? source.name}, $size',
      excludeSemantics: true,
      child: Material(
        color: selected ? t.accentSoft : (quiet ? t.surfaceSunken : t.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          side: BorderSide(
            color: selected ? t.accent : t.outline,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: KdTokens.s12,
                vertical: KdTokens.s8,
              ),
              child: Row(
                children: [
                  KdScreenGlyph(
                    width: source.width,
                    height: source.height,
                    window: window,
                    selected: selected,
                    size: 48,
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label ?? source.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge!.copyWith(
                            fontWeight: FontWeight.w600,
                            color: t.textPrimary,
                          ),
                        ),
                        Text(
                          size,
                          style: text.bodySmall!.copyWith(color: t.textTertiary),
                        ),
                      ],
                    ),
                  ),
                  if (!quiet)
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      size: 22,
                      color: selected ? t.accent : t.outlineStrong,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A line of a list with a title, a sentence under it and a switch.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    super.key,
    required this.title,
    required this.body,
    required this.value,
    required this.onChanged,
    this.bodyColor,
  });

  final String title;
  final String body;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Color? bodyColor;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return MergeSemantics(
      child: InkWell(
        onTap: () => onChanged(!value),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: text.bodyLarge!.copyWith(
                          fontWeight: FontWeight.w500,
                          color: t.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        body,
                        style: text.bodySmall!.copyWith(color: bodyColor ?? t.textTertiary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: KdTokens.s12),
                Switch(value: value, onChanged: onChanged),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
