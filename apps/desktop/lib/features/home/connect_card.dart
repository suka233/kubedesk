import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../connect/connect_flow.dart';
import 'connect_suggestion_panel.dart';
import 'connect_suggestions.dart';
import 'home_styles.dart';

/// "Connect to a remote device": ID field with matching devices, connect
/// button and options.
class ConnectCard extends StatefulWidget {
  const ConnectCard({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.viewOnly,
    required this.path,
    required this.onViewOnlyChanged,
    required this.onPathChanged,
    required this.onConnect,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool viewOnly;
  final ConnectPath path;
  final ValueChanged<bool> onViewOnlyChanged;
  final ValueChanged<ConnectPath> onPathChanged;

  /// Starts a connection to a device ID, or to a guest link pasted into the field.
  final void Function(String, {ResolveConnectPeer? resolvePeer}) onConnect;

  @override
  State<ConnectCard> createState() => _ConnectCardState();
}

class _ConnectCardState extends State<ConnectCard> {
  final ConnectSuggestions _suggest = ConnectSuggestions();
  final OverlayPortalController _overlay = OverlayPortalController();
  final LayerLink _link = LayerLink();
  final GlobalKey _anchor = GlobalKey();
  final Object _tapGroup = Object();

  String _text = '';

  /// The list was closed with Esc or a click elsewhere; it opens again on the next edit.
  bool _dismissed = false;
  bool _submitting = false;

  /// What the user typed when it matched no device and is no ID either.
  String? _notFound;

  /// Enter found no device to connect to without asking: the list says "pick one".
  bool _choosing = false;

  @override
  void initState() {
    super.initState();
    _text = widget.controller.text;
    widget.controller.addListener(_onText);
    widget.focusNode.addListener(_onFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _overlay.show();
    });
    if (_text.trim().isNotEmpty) _suggest.query(_text);
  }

  @override
  void didUpdateWidget(ConnectCard old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onText);
      widget.controller.addListener(_onText);
    }
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_onFocus);
      widget.focusNode.addListener(_onFocus);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    widget.focusNode.removeListener(_onFocus);
    _suggest.dispose();
    super.dispose();
  }

  void _onText() {
    final value = widget.controller.value;
    // An input method is still composing (pinyin, for one): wait for the result.
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    final text = value.text;
    if (text == _text) return;
    _text = text;
    if (_dismissed || _notFound != null || _choosing) {
      setState(() {
        _dismissed = false;
        _notFound = null;
        _choosing = false;
      });
    }
    if (joinsAsGuest(text)) {
      _suggest.reset();
    } else {
      _suggest.query(text);
    }
  }

  void _onFocus() {
    if (widget.focusNode.hasFocus && _dismissed) setState(() => _dismissed = false);
  }

  void _dismiss() {
    if (!_dismissed) setState(() => _dismissed = true);
  }

  /// Connects to the device [c] and shows its ID in the field.
  void _pick(ConnectCandidate c) {
    _fill(c);
    widget.onConnect(c.deviceId);
  }

  void _fill(ConnectCandidate c) {
    widget.controller.value = TextEditingValue(
      text: c.deviceId,
      selection: TextSelection.collapsed(offset: c.deviceId.length),
    );
    setState(() {
      _dismissed = true;
      _choosing = false;
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_listShown) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _dismiss();
      return KeyEventResult.handled;
    }
    if (_suggest.items.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown) {
      _suggest.move(1);
      if (_choosing) setState(() => _choosing = false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _suggest.move(-1);
      if (_choosing) setState(() => _choosing = false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Enter or the button: the row picked with the keys; else the device whose ID,
  /// alias or name is exactly the text; else the text as an ID, or the list when
  /// the text is a name and the choice is the user's.
  Future<void> _submit() async {
    final text = widget.controller.text.trim();
    if (text.isEmpty || _submitting || ConnectFlow.running.value) return;
    if (joinsAsGuest(text)) {
      widget.onConnect(text);
      return;
    }
    if (_suggest.isFreshFor(text) && _suggest.highlighted != null) {
      _pick(_suggest.highlighted!);
      return;
    }
    if (looksLikeDeviceId(text) && !_suggest.isFreshFor(text)) {
      widget.onConnect(text, resolvePeer: (closed) => _resolvePeer(text, closed: closed));
      return;
    }
    final peer = await _resolvePeer(text);
    if (peer != null && mounted) widget.onConnect(peer);
  }

  Future<String?> _resolvePeer(String text, {Future<void>? closed}) async {
    _submitting = true;
    final List<ConnectCandidate>? found;
    try {
      final lookup = _suggest.settle(text);
      found = await (closed == null ? lookup : Future.any([lookup, closed.then((_) => null)]));
    } finally {
      _submitting = false;
    }
    if (found == null || !mounted || widget.controller.text.trim() != text) return null;
    final decision = decideEnter(text, found);
    switch (decision.outcome) {
      case EnterOutcome.device:
        _fill(decision.exact!);
        return decision.exact!.deviceId;
      case EnterOutcome.typedId:
        return text;
      case EnterOutcome.choose:
        setState(() {
          _dismissed = false;
          _choosing = true;
        });
        if (closed != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.focusNode.requestFocus();
          });
        }
      case EnterOutcome.notFound:
        setState(() => _notFound = text);
    }
    return null;
  }

  bool get _listShown {
    final text = widget.controller.text.trim();
    if (text.isEmpty ||
        _dismissed ||
        !widget.focusNode.hasFocus ||
        ConnectFlow.running.value ||
        joinsAsGuest(text) ||
        _suggest.failed) {
      return false;
    }
    return _suggest.items.isNotEmpty || _suggest.isFreshFor(text);
  }

  /// Width of the field row, which the list copies.
  double get _width {
    final box = _anchor.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size.width : 400;
  }

  /// Room below the field, so a short window keeps the list inside it.
  double? get _room {
    final box = _anchor.currentContext?.findRenderObject();
    final overlay = Overlay.maybeOf(context)?.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || overlay is! RenderBox) return null;
    final bottom = box.localToGlobal(Offset(0, box.size.height), ancestor: overlay).dy;
    return overlay.size.height - bottom - 16;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdCard(
      padding: const EdgeInsets.all(KdTokens.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.homeConnectTitle, style: text.titleLarge),
          const SizedBox(height: 2),
          Text(l.homeConnectSubtitle, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
          const SizedBox(height: KdTokens.s16),
          ListenableBuilder(
            listenable: Listenable.merge([widget.controller, ConnectFlow.running]),
            builder: (context, _) {
              final empty = widget.controller.text.trim().isEmpty;
              final busy = ConnectFlow.running.value;
              final idLike = looksLikeDeviceId(widget.controller.text);
              return OverlayPortal(
                controller: _overlay,
                overlayChildBuilder: _buildList,
                child: TapRegion(
                  groupId: _tapGroup,
                  onTapOutside: (_) => _dismiss(),
                  child: CompositedTransformTarget(
                    key: _anchor,
                    link: _link,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Focus(
                            canRequestFocus: false,
                            skipTraversal: true,
                            onKeyEvent: _onKey,
                            child: TextField(
                              controller: widget.controller,
                              focusNode: widget.focusNode,
                              autofocus: true,
                              textInputAction: TextInputAction.go,
                              enableSuggestions: false,
                              autocorrect: false,
                              style: idLike
                                  ? monoStyle(context, size: 18, letterSpacing: 0.6)
                                  : text.bodyLarge!.copyWith(fontSize: 16),
                              // Keeps the focus (and the list) after Enter; the submit
                              // decides what happens.
                              onEditingComplete: () {},
                              onSubmitted: (_) {
                                if (!empty && !busy) unawaited(_submit());
                              },
                              decoration: InputDecoration(
                                hintText: l.homeConnectHint,
                                hintStyle: text.bodyLarge!.copyWith(color: t.textTertiary),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 15,
                                ),
                                prefixIcon: Icon(
                                  Icons.desktop_windows_outlined,
                                  size: 20,
                                  color: t.textTertiary,
                                ),
                                suffixIcon: empty
                                    ? null
                                    : KdIconButton(
                                        icon: Icons.close_rounded,
                                        tooltip: l.homeConnectClear,
                                        onPressed: () {
                                          widget.controller.clear();
                                          widget.focusNode.requestFocus();
                                        },
                                      ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s12),
                        SizedBox(
                          height: 54,
                          child: FilledButton(
                            style: FilledButton.styleFrom(minimumSize: const Size(132, 54)),
                            onPressed: empty || busy ? null : () => unawaited(_submit()),
                            child: busy
                                ? SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.4,
                                      color: t.textTertiary,
                                    ),
                                  )
                                : Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(l.homeConnectButton),
                                      const SizedBox(width: 8),
                                      const Icon(Icons.arrow_forward_rounded, size: 18),
                                    ],
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) => joinsAsGuest(widget.controller.text)
                ? const _GuestLinkHint()
                : _notFound == null
                ? const SizedBox.shrink()
                : _NotFoundNote(name: _notFound!),
          ),
          const SizedBox(height: KdTokens.s16),
          ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) {
              // A guest link carries its own scope; these options do not apply.
              final guest = joinsAsGuest(widget.controller.text);
              final options = Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: KdTokens.s16,
                  vertical: KdTokens.s12,
                ),
                decoration: BoxDecoration(
                  color: t.surfaceSunken,
                  borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                  border: Border.all(color: t.outline),
                ),
                child: Semantics(
                  container: true,
                  label: l.homeOptionsTitle,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: KdTokens.s24,
                    runSpacing: KdTokens.s12,
                    children: [
                      _ViewOnlyToggle(
                        value: widget.viewOnly,
                        onChanged: widget.onViewOnlyChanged,
                        enabled: !guest,
                      ),
                      _PathPicker(
                        value: widget.path,
                        onChanged: widget.onPathChanged,
                        enabled: !guest,
                      ),
                    ],
                  ),
                ),
              );
              return guest ? Tooltip(message: l.homeGuestOptionsIgnored, child: options) : options;
            },
          ),
          const SizedBox(height: KdTokens.s12),
          Row(
            children: [
              const KdKeyCap('↵'),
              const SizedBox(width: KdTokens.s8),
              Text(l.homeEnterHint, style: text.bodySmall!.copyWith(color: t.textTertiary)),
            ],
          ),
        ],
      ),
    );
  }

  /// The overlay entry: follows the field and draws the list while it is wanted.
  Widget _buildList(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      _suggest,
      widget.controller,
      widget.focusNode,
      ConnectFlow.running,
    ]),
    builder: (context, _) {
      if (!_listShown) return const SizedBox.shrink();
      return CompositedTransformFollower(
        link: _link,
        showWhenUnlinked: false,
        targetAnchor: Alignment.bottomLeft,
        offset: const Offset(0, 6),
        child: Align(
          alignment: Alignment.topLeft,
          child: TapRegion(
            groupId: _tapGroup,
            child: SizedBox(
              width: _width,
              child: ConnectSuggestionPanel(
                items: _suggest.items,
                highlight: _suggest.highlight,
                prompt: _choosing,
                idLike: looksLikeDeviceId(widget.controller.text.trim()),
                maxHeight: _room,
                onPick: _pick,
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// "No device named …" under the field.
class _NotFoundNote extends StatelessWidget {
  const _NotFoundNote({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.only(top: KdTokens.s12),
      child: Semantics(
        liveRegion: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
            ),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text(
                context.l10n.connectBoxNotFound(name),
                style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.danger),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "This is a guest link" note under the ID field.
class _GuestLinkHint extends StatelessWidget {
  const _GuestLinkHint();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: KdTokens.s12),
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: 10),
      decoration: BoxDecoration(
        color: t.accentSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.link_rounded, size: 16, color: t.accent),
          ),
          const SizedBox(width: KdTokens.s8),
          Expanded(
            child: Text(
              context.l10n.homeGuestLinkHint,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Greys a control out and takes it out of focus order and pointer input.
class _Dimmed extends StatelessWidget {
  const _Dimmed({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => enabled
      ? child
      : ExcludeFocus(
          child: IgnorePointer(child: Opacity(opacity: 0.45, child: child)),
        );
}

class _ViewOnlyToggle extends StatelessWidget {
  const _ViewOnlyToggle({required this.value, required this.onChanged, required this.enabled});

  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return _Dimmed(
      enabled: enabled,
      child: Tooltip(
        message: l.homeOptionViewOnlyTip,
        child: InkWell(
          borderRadius: BorderRadius.circular(KdTokens.rSmall),
          onTap: () => onChanged(!value),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  label: l.homeOptionViewOnly,
                  child: Transform.scale(
                    scale: 0.8,
                    child: Switch(value: value, onChanged: onChanged),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(Icons.visibility_outlined, size: 16, color: t.textSecondary),
                const SizedBox(width: 6),
                Text(
                  l.homeOptionViewOnly,
                  style: Theme.of(context).textTheme.labelLarge!.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PathPicker extends StatelessWidget {
  const _PathPicker({required this.value, required this.onChanged, required this.enabled});

  final ConnectPath value;
  final ValueChanged<ConnectPath> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return _Dimmed(
      enabled: enabled,
      child: Tooltip(
        message: l.homePathTip,
        // Wraps instead of overflowing when the card is narrow.
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: KdTokens.s12,
          runSpacing: KdTokens.s8,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.alt_route_rounded, size: 16, color: t.textSecondary),
                const SizedBox(width: 6),
                Text(
                  l.homeOptionPath,
                  style: Theme.of(context).textTheme.labelLarge!.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
            KdSegmented<ConnectPath>(
              value: value,
              onChanged: onChanged,
              options: [
                KdSegment(ConnectPath.auto, l.homePathAuto),
                KdSegment(ConnectPath.direct, l.homePathDirect),
                KdSegment(ConnectPath.relay, l.homePathRelay),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
