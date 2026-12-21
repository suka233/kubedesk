import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'connect_candidates.dart';
import 'home_styles.dart';

/// "Connect to a remote device": the ID field with suggestions, the connect
/// and scan buttons and the collapsible connection options.
class ConnectCard extends StatefulWidget {
  const ConnectCard({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.viewOnly,
    required this.path,
    required this.onViewOnlyChanged,
    required this.onPathChanged,
    required this.onSubmit,
    required this.onScan,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool viewOnly;
  final ConnectPath path;
  final ValueChanged<bool> onViewOnlyChanged;
  final ValueChanged<ConnectPath> onPathChanged;

  /// Connects to this ID (or guest link): what was typed, or the device the
  /// user chose among the suggestions.
  final ValueChanged<String> onSubmit;
  final VoidCallback onScan;

  @override
  State<ConnectCard> createState() => _ConnectCardState();
}

class _ConnectCardState extends State<ConnectCard> {
  final GlobalKey _areaKey = GlobalKey();
  late ConnectCandidates _candidates = ConnectCandidates(widget.controller);
  bool _optionsOpen = false;
  bool _busy = false;
  bool _notFound = false;
  bool _pickHint = false;
  String _text = '';
  int _shown = 0;

  @override
  void initState() {
    super.initState();
    _text = widget.controller.text.trim();
    widget.controller.addListener(_onText);
    _candidates.addListener(_onCandidates);
  }

  @override
  void didUpdateWidget(ConnectCard old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onText);
      widget.controller.addListener(_onText);
      _candidates
        ..removeListener(_onCandidates)
        ..dispose();
      _candidates = ConnectCandidates(widget.controller)..addListener(_onCandidates);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    _candidates
      ..removeListener(_onCandidates)
      ..dispose();
    super.dispose();
  }

  void _onText() {
    final text = widget.controller.text.trim();
    if (text != _text) {
      _text = text;
      _notFound = false;
      _pickHint = false;
    }
    setState(() {});
  }

  /// Brings the suggestions into view when they appear above the keyboard.
  void _onCandidates() {
    final count = _candidates.items.length;
    final grew = count > 0 && count != _shown;
    _shown = count;
    if (mounted) setState(() {});
    if (!grew) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final area = _areaKey.currentContext;
      if (!mounted || area == null || !widget.focusNode.hasFocus) return;
      unawaited(
        Scrollable.ensureVisible(
          area,
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    });
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = (data?.text ?? '').trim().split(RegExp(r'\s+')).first;
    if (text.isEmpty) return;
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    widget.focusNode.requestFocus();
  }

  void _pick(ConnectCandidate candidate) {
    _candidates.choose(candidate.deviceId);
    widget.onSubmit(candidate.deviceId);
  }

  /// The device whose ID, alias or name is exactly the text: connect to it. A
  /// text that is only the start of a name never connects by itself: an ID-like
  /// one is used as typed, anything else asks which device is meant.
  Future<void> _submit() async {
    final text = widget.controller.text.trim();
    if (text.isEmpty || _busy) return;
    if (GuestShare.looksLikeLink(text)) {
      widget.onSubmit(text);
      return;
    }
    setState(() => _busy = true);
    List<ConnectCandidate> found;
    try {
      found = await _candidates.candidatesFor(text);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || widget.controller.text.trim() != text) return;
    final decision = decideEnter(text, found);
    switch (decision.outcome) {
      case EnterOutcome.device:
        _pick(decision.exact!);
      case EnterOutcome.typedId:
        widget.onSubmit(typedPeerId(text));
      case EnterOutcome.choose:
        setState(() {
          _pickHint = true;
          _notFound = false;
        });
        _onCandidates();
      case EnterOutcome.notFound:
        setState(() => _notFound = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final empty = widget.controller.text.trim().isEmpty;
    final media = MediaQuery.of(context);
    // Leave room for the field and the buttons above the keyboard.
    final rows = ((media.size.height - media.viewInsets.bottom - 280) / kCandidateRowHeight)
        .floor()
        .clamp(2, kCandidateMaxRows);
    return KdCard(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.homeConnectTitle, style: text.titleMedium),
          const SizedBox(height: 2),
          Text(l.homeConnectSubtitle, style: text.bodySmall!.copyWith(color: t.textSecondary)),
          const SizedBox(height: KdTokens.s16),
          Column(
            key: _areaKey,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('connect-id'),
                controller: widget.controller,
                focusNode: widget.focusNode,
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.go,
                autocorrect: false,
                // Device names and aliases can be Chinese. On Android disabling
                // suggestions marks this as a visible password field.
                enableSuggestions: defaultTargetPlatform == TargetPlatform.android,
                enableIMEPersonalizedLearning: false,
                textCapitalization: TextCapitalization.none,
                // Keep the keyboard when "go" only asks which device is meant.
                onEditingComplete: () {},
                onSubmitted: (_) => unawaited(_submit()),
                style: empty || looksLikeDeviceId(_text)
                    ? monoStyle(context, size: 18, weight: FontWeight.w600, letterSpacing: 0.6)
                    : text.bodyLarge!.copyWith(fontSize: 17, fontWeight: FontWeight.w600),
                decoration: InputDecoration(
                  hintText: l.homeConnectHint,
                  hintStyle: text.bodyLarge!.copyWith(color: t.textTertiary),
                  prefixIcon: Icon(Icons.devices_other_rounded, size: 20, color: t.textTertiary),
                  suffixIcon: empty
                      ? KdIconButton(
                          icon: Icons.content_paste_rounded,
                          tooltip: l.homeConnectPaste,
                          size: kdMinTouchTarget,
                          iconSize: 20,
                          onPressed: () => unawaited(_paste()),
                        )
                      : KdIconButton(
                          icon: Icons.close_rounded,
                          tooltip: l.homeConnectClear,
                          size: kdMinTouchTarget,
                          iconSize: 20,
                          onPressed: () {
                            widget.controller.clear();
                            widget.focusNode.requestFocus();
                          },
                        ),
                ),
              ),
              ConnectCandidateList(
                candidates: _candidates,
                onPick: _pick,
                notFound: _notFound,
                pickHint: _pickHint,
                maxRows: rows,
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s12),
          FilledButton.icon(
            key: const ValueKey('connect-button'),
            onPressed: empty || _busy ? null : () => unawaited(_submit()),
            icon: _busy
                ? SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: t.textTertiary),
                  )
                : const Icon(Icons.arrow_forward_rounded, size: 20),
            label: Text(l.homeConnectButton),
          ),
          const SizedBox(height: KdTokens.s8),
          OutlinedButton.icon(
            key: const ValueKey('scan-button'),
            onPressed: widget.onScan,
            icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
            label: Text(l.homeScanButton),
          ),
          const SizedBox(height: KdTokens.s4),
          _OptionsToggle(
            open: _optionsOpen,
            onTap: () => setState(() => _optionsOpen = !_optionsOpen),
          ),
          AnimatedSize(
            duration: KdTokens.medium,
            curve: KdTokens.curve,
            alignment: Alignment.topCenter,
            child: _optionsOpen
                ? _Options(
                    viewOnly: widget.viewOnly,
                    path: widget.path,
                    onViewOnlyChanged: widget.onViewOnlyChanged,
                    onPathChanged: widget.onPathChanged,
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

class _OptionsToggle extends StatelessWidget {
  const _OptionsToggle({required this.open, required this.onTap});

  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Semantics(
      button: true,
      expanded: open,
      label: l.homeOptionsToggle,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        key: const ValueKey('options-toggle'),
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kdMinTouchTarget),
          child: Row(
            children: [
              Icon(Icons.tune_rounded, size: 18, color: t.textTertiary),
              const SizedBox(width: KdTokens.s8),
              Expanded(
                child: Text(
                  l.homeOptionsToggle,
                  style: Theme.of(context).textTheme.labelLarge!.copyWith(color: t.textSecondary),
                ),
              ),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: KdTokens.medium,
                curve: KdTokens.curve,
                child: Icon(Icons.expand_more_rounded, color: t.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Options extends StatelessWidget {
  const _Options({
    required this.viewOnly,
    required this.path,
    required this.onViewOnlyChanged,
    required this.onPathChanged,
  });

  final bool viewOnly;
  final ConnectPath path;
  final ValueChanged<bool> onViewOnlyChanged;
  final ValueChanged<ConnectPath> onPathChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        SwitchListTile(
          key: const ValueKey('view-only-switch'),
          contentPadding: EdgeInsets.zero,
          value: viewOnly,
          onChanged: onViewOnlyChanged,
          title: Text(l.homeOptionViewOnly, style: text.bodyLarge),
          subtitle: Text(
            l.homeOptionViewOnlyTip,
            style: text.bodySmall!.copyWith(color: t.textTertiary),
          ),
        ),
        const SizedBox(height: KdTokens.s8),
        Text(l.homeOptionPath, style: text.bodyLarge),
        const SizedBox(height: KdTokens.s8),
        KdSegmented<ConnectPath>(
          expand: true,
          value: path,
          onChanged: onPathChanged,
          options: [
            KdSegment(ConnectPath.auto, l.homePathAuto),
            KdSegment(ConnectPath.direct, l.homePathDirect),
            KdSegment(ConnectPath.relay, l.homePathRelay),
          ],
        ),
        const SizedBox(height: KdTokens.s8),
        Text(l.homePathTip, style: text.bodySmall!.copyWith(color: t.textTertiary)),
        const SizedBox(height: KdTokens.s4),
      ],
    );
  }
}
