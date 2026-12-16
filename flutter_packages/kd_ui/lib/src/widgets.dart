import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tokens.dart';

/// Semantic colour role of a component.
enum KdTone { neutral, accent, success, warning, danger }

extension KdToneColors on KdTone {
  Color foreground(KdTokens t) => switch (this) {
    KdTone.neutral => t.textSecondary,
    KdTone.accent => t.accent,
    KdTone.success => t.success,
    KdTone.warning => t.warning,
    KdTone.danger => t.danger,
  };

  Color background(KdTokens t) => switch (this) {
    KdTone.neutral => t.surfaceSunken,
    KdTone.accent => t.accentSoft,
    KdTone.success => t.successSoft,
    KdTone.warning => t.warningSoft,
    KdTone.danger => t.dangerSoft,
  };
}

/// Rebuilds with the pointer hover state of its area.
class KdHover extends StatefulWidget {
  const KdHover({super.key, required this.builder, this.cursor = MouseCursor.defer});

  final Widget Function(BuildContext context, bool hovered) builder;
  final MouseCursor cursor;

  @override
  State<KdHover> createState() => _KdHoverState();
}

class _KdHoverState extends State<KdHover> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.cursor,
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: widget.builder(context, _hovered),
  );
}

/// A bordered surface. With [onTap] it is focusable and shows hover state.
class KdCard extends StatelessWidget {
  const KdCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(KdTokens.s20),
    this.onTap,
    this.selected = false,
    this.color,
    this.radius = KdTokens.rCard,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final bool selected;
  final Color? color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final shape = BorderRadius.circular(radius);
    return Material(
      color: color ?? t.surface,
      shape: RoundedRectangleBorder(
        borderRadius: shape,
        side: BorderSide(color: selected ? t.accent : t.outline, width: selected ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? Padding(padding: padding, child: child)
          : InkWell(
              onTap: onTap,
              borderRadius: shape,
              child: Padding(padding: padding, child: child),
            ),
    );
  }
}

/// Small caption above a group of content.
class KdSectionHeader extends StatelessWidget {
  const KdSectionHeader(this.title, {super.key, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.only(bottom: KdTokens.s12),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.labelMedium!.copyWith(
                color: t.textTertiary,
                letterSpacing: 0.4,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// The beat that every pulsing [KdStatusDot] follows, one clock for all of them.
///
/// A pulse that follows the display refresh asks for a new frame at every
/// refresh, and every frame redraws every window of the application, so a
/// little dot would keep the whole interface busy. This clock moves in
/// [sweep] steps from clear to faded, which is as smooth as a dot of nine
/// pixels can show, and the dots that listen to it share one frame per step.
/// The timer runs only while a dot listens, and a dot listens only while its
/// window is on screen.
class _PulseClock extends ChangeNotifier {
  _PulseClock._();

  static final _PulseClock instance = _PulseClock._();

  /// Steps from clear to faded; a sweep takes 1100 ms.
  static const int sweep = 16;
  static const Duration _interval = Duration(microseconds: 68750);

  Timer? _timer;
  int _step = 0;

  /// 0 (clear) to 1 (faded) and back, once in two sweeps.
  double get value => (_step < sweep ? _step : 2 * sweep - _step) / sweep;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _timer ??= Timer.periodic(_interval, (_) {
      _step = (_step + 1) % (2 * sweep);
      notifyListeners();
    });
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
      _step = 0;
    }
  }
}

/// A coloured dot, optionally pulsing (for "connecting" states).
///
/// The pulse stands still while the tickers of its part of the tree are off
/// (the window is not on screen, the tab is not the shown one) and when the
/// system asks for fewer animations. It is only repainted, in a layer of its
/// own: a step builds and lays out nothing, and repaints nothing around the
/// dot, however big the screen it sits on.
class KdStatusDot extends StatefulWidget {
  const KdStatusDot({super.key, required this.tone, this.pulse = false, this.size = 8});

  final KdTone tone;
  final bool pulse;
  final double size;

  @override
  State<KdStatusDot> createState() => _KdStatusDotState();
}

class _KdStatusDotState extends State<KdStatusDot> {
  ValueListenable<TickerModeData>? _shown;
  final ValueNotifier<double> _phase = ValueNotifier(0);
  bool _calm = false;
  bool _beating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.getValuesNotifier(context);
    if (!identical(shown, _shown)) {
      _shown?.removeListener(_sync);
      _shown = shown..addListener(_sync);
    }
    _calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _sync();
  }

  @override
  void didUpdateWidget(KdStatusDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  /// Follows the beat while the dot pulses, is on screen and may move.
  void _sync() {
    final beat = widget.pulse && !_calm && _shown!.value.enabled;
    if (beat == _beating) return;
    _beating = beat;
    final clock = _PulseClock.instance;
    if (beat) {
      _phase.value = clock.value;
      clock.addListener(_onBeat);
    } else {
      clock.removeListener(_onBeat);
    }
  }

  void _onBeat() => _phase.value = _PulseClock.instance.value;

  @override
  void dispose() {
    _shown?.removeListener(_sync);
    if (_beating) _PulseClock.instance.removeListener(_onBeat);
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.tone.foreground(context.kd);
    if (!widget.pulse || _calm) {
      return Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
      );
    }
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(painter: _DotPainter(color, _phase)),
      ),
    );
  }
}

/// Draws the dot, fading with the phase of its pulse (0 clear, 1 faded).
class _DotPainter extends CustomPainter {
  _DotPainter(this.color, this.phase) : super(repaint: phase);

  final Color color;
  final ValueListenable<double> phase;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawCircle(
    size.center(Offset.zero),
    size.shortestSide / 2,
    Paint()..color = color.withValues(alpha: 1 - 0.55 * phase.value),
  );

  @override
  bool shouldRepaint(_DotPainter old) => old.color != color || old.phase != phase;
}

/// Rounded label with a status dot.
class KdStatusPill extends StatelessWidget {
  const KdStatusPill({
    super.key,
    required this.label,
    this.tone = KdTone.neutral,
    this.pulse = false,
    this.dot = true,
    this.icon,
  });

  final String label;
  final KdTone tone;
  final bool pulse;
  final bool dot;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = tone.foreground(t);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 6),
          ] else if (dot) ...[
            KdStatusDot(tone: tone, pulse: pulse, size: 7),
            const SizedBox(width: 7),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium!.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// Inline message box for warnings and errors.
class KdBanner extends StatelessWidget {
  const KdBanner({
    super.key,
    required this.tone,
    required this.title,
    this.message,
    this.icon,
    this.actions = const [],
  });

  final KdTone tone;
  final String title;
  final String? message;
  final IconData? icon;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final theme = Theme.of(context).textTheme;
    final fg = tone.foreground(t);
    return Container(
      padding: const EdgeInsets.all(KdTokens.s16),
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: fg.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon ?? _defaultIcon(tone), size: 20, color: fg),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.titleSmall!.copyWith(color: t.textPrimary)),
                if (message != null) ...[
                  const SizedBox(height: 4),
                  Text(message!, style: theme.bodyMedium!.copyWith(color: t.textSecondary)),
                ],
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: KdTokens.s12),
                  Wrap(spacing: KdTokens.s8, runSpacing: KdTokens.s8, children: actions),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static IconData _defaultIcon(KdTone tone) => switch (tone) {
    KdTone.danger => Icons.error_outline_rounded,
    KdTone.warning => Icons.warning_amber_rounded,
    KdTone.success => Icons.check_circle_outline_rounded,
    _ => Icons.info_outline_rounded,
  };
}

/// Square icon button with tooltip, hover and selected states.
class KdIconButton extends StatelessWidget {
  const KdIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.selected = false,
    this.tone = KdTone.neutral,
    this.size = KdTokens.compactControlHeight,
    this.iconSize = 18,
    this.badge,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool selected;
  final KdTone tone;
  final double size;
  final double iconSize;

  /// Small dot or count drawn at the top-right corner.
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final enabled = onPressed != null;
    final fg = !enabled
        ? t.textTertiary
        : selected
        ? t.accent
        : (tone == KdTone.neutral ? t.textSecondary : tone.foreground(t));
    return Tooltip(
      message: tooltip,
      child: KdHover(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        builder: (context, hovered) => Semantics(
          button: true,
          label: tooltip,
          enabled: enabled,
          child: InkResponse(
            onTap: onPressed,
            radius: size / 2 + 4,
            containedInkWell: true,
            highlightShape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: selected
                    ? t.accentSoft
                    : (hovered && enabled
                          ? t.textPrimary.withValues(alpha: 0.07)
                          : Colors.transparent),
                borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(icon, size: iconSize, color: fg),
                  if (badge != null) Positioned(top: 3, right: 3, child: badge!),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Small red bubble with a count (`9+` beyond nine), for unread messages.
class KdCountBadge extends StatelessWidget {
  const KdCountBadge(this.count, {super.key});

  final int count;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      constraints: const BoxConstraints(minWidth: 14),
      padding: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(color: t.danger, borderRadius: BorderRadius.circular(99)),
      child: Text(
        count > 9 ? '9+' : '$count',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
          fontSize: 9,
          height: 1.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Copies [text] to the clipboard and briefly shows a check mark.
class KdCopyButton extends StatefulWidget {
  const KdCopyButton({
    super.key,
    required this.text,
    required this.tooltip,
    required this.copiedTooltip,
    this.onCopied,
  });

  /// Evaluated at tap time so a changing value is always copied.
  final String Function() text;
  final String tooltip;
  final String copiedTooltip;
  final VoidCallback? onCopied;

  @override
  State<KdCopyButton> createState() => _KdCopyButtonState();
}

class _KdCopyButtonState extends State<KdCopyButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text()));
    widget.onCopied?.call();
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => KdIconButton(
    icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
    tooltip: _copied ? widget.copiedTooltip : widget.tooltip,
    tone: _copied ? KdTone.success : KdTone.neutral,
    onPressed: _copy,
  );
}

/// Compact segmented control.
class KdSegmented<T> extends StatelessWidget {
  const KdSegmented({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.expand = false,
  });

  final T value;
  final List<KdSegment<T>> options;
  final ValueChanged<T> onChanged;

  /// Stretch segments to share the available width equally.
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final children = [
      for (final o in options)
        _SegmentButton<T>(
          segment: o,
          selected: o.value == value,
          onTap: () => onChanged(o.value),
        ),
    ];
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [for (final c in children) expand ? Expanded(child: c) : c],
      ),
    );
  }
}

class KdSegment<T> {
  const KdSegment(this.value, this.label, {this.icon, this.badgeCount = 0});

  final T value;
  final String label;
  final IconData? icon;

  /// Unread or pending count drawn after the label; nothing while zero.
  final int badgeCount;
}

class _SegmentButton<T> extends StatelessWidget {
  const _SegmentButton({required this.segment, required this.selected, required this.onTap});

  final KdSegment<T> segment;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      button: true,
      selected: selected,
      label: segment.label,
      child: KdHover(
        cursor: SystemMouseCursors.click,
        builder: (context, hovered) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: KdTokens.fast,
            curve: KdTokens.curve,
            height: KdTokens.compactControlHeight - 2,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? t.surface : Colors.transparent,
              borderRadius: BorderRadius.circular(KdTokens.rControl - 3),
              border: Border.all(color: selected ? t.outline : Colors.transparent),
              boxShadow: selected && !t.isDark
                  ? const [BoxShadow(color: Color(0x14000000), blurRadius: 3, offset: Offset(0, 1))]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (segment.icon != null) ...[
                  Icon(segment.icon, size: 15, color: selected ? t.accent : t.textSecondary),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    segment.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      fontSize: 13,
                      color: selected ? t.textPrimary : (hovered ? t.textPrimary : t.textSecondary),
                    ),
                  ),
                ),
                if (segment.badgeCount > 0) ...[
                  const SizedBox(width: 6),
                  KdCountBadge(segment.badgeCount),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One line of a settings list: title, optional description and a control.
class KdSettingRow extends StatelessWidget {
  const KdSettingRow({
    super.key,
    required this.title,
    required this.trailing,
    this.subtitle,
    this.leading,
  });

  final String title;
  final String? subtitle;
  final Widget trailing;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: KdTokens.s12)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w500),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(subtitle!, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                ],
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s16),
          trailing,
        ],
      ),
    );
  }
}

/// Centered placeholder for lists without content.
class KdEmptyState extends StatelessWidget {
  const KdEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(KdTokens.s24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: t.textTertiary),
            const SizedBox(height: KdTokens.s12),
            Text(
              title,
              style: text.titleSmall!.copyWith(color: t.textSecondary),
              textAlign: TextAlign.center,
            ),
            if (message != null) ...[
              const SizedBox(height: 4),
              Text(
                message!,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
                textAlign: TextAlign.center,
              ),
            ],
            if (action != null) ...[const SizedBox(height: KdTokens.s16), action!],
          ],
        ),
      ),
    );
  }
}

/// Thin determinate progress bar.
class KdProgressBar extends StatelessWidget {
  const KdProgressBar({super.key, required this.value, this.tone = KdTone.accent, this.height = 6});

  /// 0..1, or null for an indeterminate bar.
  final double? value;
  final KdTone tone;
  final double height;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: LinearProgressIndicator(
        value: value,
        minHeight: height,
        color: tone.foreground(t),
        backgroundColor: t.surfaceSunken,
      ),
    );
  }
}

/// Keyboard key cap used in hints such as "Enter to connect".
class KdKeyCap extends StatelessWidget {
  const KdKeyCap(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: t.outline),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(color: t.textSecondary),
      ),
    );
  }
}

/// Dialog frame with a header icon, title, body and action row.
class KdDialog extends StatelessWidget {
  const KdDialog({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
    this.icon,
    this.tone = KdTone.accent,
    this.maxWidth = 460,
    this.scrollable = true,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;
  final IconData? icon;
  final KdTone tone;
  final double maxWidth;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final body = Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s24, 0, KdTokens.s24, KdTokens.s8),
      child: child,
    );
    return Dialog(
      insetPadding: const EdgeInsets.all(KdTokens.s24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s24,
                KdTokens.s24,
                KdTokens.s24,
                KdTokens.s16,
              ),
              child: Row(
                children: [
                  if (icon != null) ...[
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: tone.background(t),
                        borderRadius: BorderRadius.circular(KdTokens.rControl),
                      ),
                      child: Icon(icon, size: 20, color: tone.foreground(t)),
                    ),
                    const SizedBox(width: KdTokens.s12),
                  ],
                  Expanded(
                    // The title also names the dialog for screen readers.
                    child: Semantics(
                      namesRoute: true,
                      child: Text(title, style: Theme.of(context).textTheme.titleLarge),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(child: scrollable ? SingleChildScrollView(child: body) : body),
            if (actions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(KdTokens.s20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    for (var i = 0; i < actions.length; i++) ...[
                      if (i > 0) const SizedBox(width: KdTokens.s8),
                      actions[i],
                    ],
                  ],
                ),
              )
            else
              const SizedBox(height: KdTokens.s16),
          ],
        ),
      ),
    );
  }
}

/// Shows a floating toast with [message].
void showKdToast(BuildContext context, String message, {KdTone tone = KdTone.neutral}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));
}
