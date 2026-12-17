import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';
import 'tokens.dart';
import 'widgets.dart';

const List<String> _monoFallback = [
  'SF Mono',
  'Consolas',
  'Cascadia Mono',
  'Courier New',
  'monospace',
];

/// Monospace digits that keep their width, for codes that people read aloud
/// or type from another screen.
TextStyle kdCodeStyle(
  BuildContext context, {
  double size = 44,
  FontWeight weight = FontWeight.w700,
  Color? color,
  double letterSpacing = 0,
}) => TextStyle(
  fontFamily: 'Menlo',
  fontFamilyFallback: _monoFallback,
  fontFeatures: KdTheme.tabularFigures,
  fontSize: size,
  fontWeight: weight,
  height: 1.1,
  letterSpacing: letterSpacing,
  color: color ?? context.kd.textPrimary,
);

/// A section of the "nearby devices" page: a header with an icon tile, a title,
/// a one-line description and an optional status on the right, and a body under
/// it.
///
/// Without a body it is the placeholder of a feature that is not there yet:
/// the card is quieter and [badge] tells why. The same card takes the body
/// when the feature arrives, so the page needs no redesign.
class KdFeatureCard extends StatelessWidget {
  const KdFeatureCard({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.badge,
    this.trailing,
    this.child,
    this.padding = const EdgeInsets.all(KdTokens.s20),
    this.bodyPadding = EdgeInsets.zero,
  });

  final IconData icon;
  final String title;
  final String description;

  /// Small status pill beside the title ("Coming soon").
  final Widget? badge;

  /// Control at the end of the header row.
  final Widget? trailing;

  /// The feature itself; null makes the card a placeholder.
  final Widget? child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry bodyPadding;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final placeholder = child == null;
    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: placeholder ? t.surfaceSunken : t.accentSoft,
            borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          ),
          child: Icon(icon, size: 21, color: placeholder ? t.textTertiary : t.accent),
        ),
        const SizedBox(width: KdTokens.s16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: KdTokens.s8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    title,
                    style: text.titleMedium!.copyWith(
                      color: placeholder ? t.textSecondary : t.textPrimary,
                    ),
                  ),
                  ?badge,
                ],
              ),
              const SizedBox(height: 2),
              Text(description, style: text.bodyMedium!.copyWith(color: t.textTertiary)),
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: KdTokens.s12), trailing!],
      ],
    );
    return Semantics(
      container: true,
      child: Material(
        color: placeholder ? t.canvas : t.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          side: BorderSide(color: t.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              header,
              if (child != null) Padding(padding: bodyPadding, child: child),
            ],
          ),
        ),
      ),
    );
  }
}

/// A one-time code shown large, in groups of three, so that somebody standing
/// beside the screen can read it. A new code fades in over the old one.
class KdPairingCode extends StatelessWidget {
  const KdPairingCode({
    super.key,
    required this.code,
    this.fontSize = 52,
    this.semanticsLabel,
    this.group = 3,
  });

  final String code;
  final double fontSize;

  /// Spoken in place of the digits; the digits are read one by one without it.
  final String? semanticsLabel;

  /// Digits in a group.
  final int group;

  String get _grouped {
    final out = StringBuffer();
    for (var i = 0; i < code.length; i++) {
      if (i > 0 && i % group == 0) out.write('  ');
      out.write(code[i]);
    }
    return out.toString();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      label: semanticsLabel ?? code.split('').join(' '),
      liveRegion: true,
      excludeSemantics: true,
      child: AnimatedSwitcher(
        duration: KdTokens.slow,
        switchInCurve: KdTokens.curve,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.12),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.center,
          children: [...previous, ?current],
        ),
        child: FittedBox(
          key: ValueKey(code),
          fit: BoxFit.scaleDown,
          child: Text(
            _grouped,
            maxLines: 1,
            style: kdCodeStyle(context, size: fontSize, color: t.textPrimary, letterSpacing: 3),
          ),
        ),
      ),
    );
  }
}

/// The short security code that two devices show each other while one of them waits for the
/// other to allow: the person compares the two codes by eye. A six-digit code is shown in two
/// groups of three; anything else as it came.
///
/// Full size it is a card with a [title], the code large and a [hint] under it, for the page
/// or the dialog that waits or asks. With [dense] it is one line (a small shield, the [title]
/// and the code), for a row of a list.
class KdSafetyCode extends StatelessWidget {
  const KdSafetyCode({
    super.key,
    required this.code,
    required this.title,
    this.hint,
    this.dense = false,
    this.semanticsLabel,
  });

  final String code;
  final String title;

  /// What to do with the code; only the full size shows it.
  final String? hint;
  final bool dense;

  /// Spoken in place of the title and the digits.
  final String? semanticsLabel;

  /// [code] as it is shown: six digits in two groups of three, anything else unchanged.
  static String format(String code) {
    final trimmed = code.trim();
    return RegExp(r'^\d{6}$').hasMatch(trimmed)
        ? '${trimmed.substring(0, 3)}  ${trimmed.substring(3)}'
        : trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final spoken =
        semanticsLabel ?? '$title: ${code.replaceAll(RegExp(r'\s'), '').split('').join(' ')}';
    if (dense) {
      // The title and the code share a line while they fit, and the code goes under the title
      // when they do not (a narrow list in large text).
      return Semantics(
        label: spoken,
        excludeSemantics: true,
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: KdTokens.s8,
          runSpacing: 2,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.verified_user_outlined, size: 15, color: t.accent),
                const SizedBox(width: KdTokens.s4),
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ),
              ],
            ),
            Text(
              format(code),
              maxLines: 1,
              style: kdCodeStyle(context, size: 14, color: t.textPrimary, letterSpacing: 1),
            ),
          ],
        ),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.accentSoft.withValues(alpha: t.isDark ? 0.85 : 0.9),
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        border: Border.all(color: t.accent.withValues(alpha: 0.28)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s16, KdTokens.s20, KdTokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.verified_user_outlined, size: 16, color: t.accent),
                const SizedBox(width: KdTokens.s8),
                Flexible(
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    style: text.labelLarge!.copyWith(color: t.accent),
                  ),
                ),
              ],
            ),
            const SizedBox(height: KdTokens.s8),
            Semantics(
              label: spoken,
              excludeSemantics: true,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  format(code),
                  key: const ValueKey('safety-code'),
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                  style: kdCodeStyle(context, size: 36, color: t.textPrimary, letterSpacing: 5),
                ),
              ),
            ),
            if (hint != null) ...[
              const SizedBox(height: KdTokens.s8),
              Text(
                hint!,
                textAlign: TextAlign.center,
                style: text.bodySmall!.copyWith(color: t.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Input for a code of [length] digits, drawn as one box per digit.
///
/// A single hidden field underneath takes the typing, the deletion and the
/// paste, so it behaves like any text field for the keyboard and for screen
/// readers. [onChanged] hears every change, [onCompleted] the moment the last
/// digit is in.
class KdCodeInput extends StatefulWidget {
  const KdCodeInput({
    super.key,
    required this.controller,
    this.length = 6,
    this.focusNode,
    this.autofocus = false,
    this.enabled = true,
    this.error = false,
    this.boxSize = const Size(44, 54),
    this.fontSize = 24,
    this.semanticsLabel,
    this.onChanged,
    this.onCompleted,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final int length;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool enabled;

  /// Draws the boxes as wrong.
  final bool error;
  final Size boxSize;
  final double fontSize;
  final String? semanticsLabel;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onCompleted;

  /// The keyboard's "done" (Enter) was pressed.
  final ValueChanged<String>? onSubmitted;

  @override
  State<KdCodeInput> createState() => _KdCodeInputState();
}

class _KdCodeInputState extends State<KdCodeInput> {
  FocusNode? _ownFocus;

  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_rebuild);
    _focus.addListener(_rebuild);
  }

  @override
  void didUpdateWidget(KdCodeInput old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_rebuild);
      widget.controller.addListener(_rebuild);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_rebuild);
    _focus.removeListener(_rebuild);
    _ownFocus?.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _changed(String value) {
    widget.onChanged?.call(value);
    if (value.length == widget.length) widget.onCompleted?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final value = widget.controller.text;
    final focused = _focus.hasFocus && widget.enabled;
    final active = value.length.clamp(0, widget.length - 1);
    final half = widget.length ~/ 2;
    final boxes = <Widget>[];
    for (var i = 0; i < widget.length; i++) {
      if (i > 0) boxes.add(SizedBox(width: i == half ? KdTokens.s12 : KdTokens.s8));
      final filled = i < value.length;
      final current = focused && i == active;
      final border = widget.error
          ? t.danger
          : current
          ? t.accent
          : filled
          ? t.outlineStrong
          : t.outline;
      boxes.add(
        AnimatedContainer(
          duration: KdTokens.fast,
          width: widget.boxSize.width,
          height: widget.boxSize.height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.enabled ? t.surfaceSunken : t.surfaceSunken.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            border: Border.all(color: border, width: current || widget.error ? 1.5 : 1),
          ),
          child: Text(
            filled ? value[i] : '',
            style: kdCodeStyle(context, size: widget.fontSize, color: t.textPrimary),
          ),
        ),
      );
    }
    final width =
        widget.boxSize.width * widget.length + KdTokens.s8 * (widget.length - 2) + KdTokens.s12;
    return Semantics(
      container: true,
      label: widget.semanticsLabel,
      child: SizedBox(
        height: widget.boxSize.height,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: width,
            height: widget.boxSize.height,
            child: Stack(
              children: [
                ExcludeSemantics(child: Row(children: boxes)),
                // The field is the whole width of the boxes and invisible; it takes the focus
                // and the keys.
                Positioned.fill(
                  child: Opacity(
                    opacity: 0,
                    // Invisible, but the one thing that screen readers and the keyboard use.
                    alwaysIncludeSemantics: true,
                    child: TextField(
                      controller: widget.controller,
                      focusNode: _focus,
                      autofocus: widget.autofocus,
                      enabled: widget.enabled,
                      showCursor: false,
                      enableInteractiveSelection: false,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.done,
                      autofillHints: const [AutofillHints.oneTimeCode],
                      maxLength: widget.length,
                      maxLines: 1,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(
                        counterText: '',
                        border: InputBorder.none,
                        isCollapsed: true,
                      ),
                      onChanged: _changed,
                      onSubmitted: widget.onSubmitted,
                    ),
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

/// A small drawing of a screen, or of a window on a screen, in the shape of
/// the real one, for picking what to show.
class KdScreenGlyph extends StatelessWidget {
  const KdScreenGlyph({
    super.key,
    required this.width,
    required this.height,
    this.window = false,
    this.selected = false,
    this.size = 64,
  });

  /// Pixel size of what it stands for; only the shape counts.
  final int width;
  final int height;

  /// A window is drawn with a title bar; a screen with a stand.
  final bool window;
  final bool selected;

  /// The longest side of the drawing.
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final ratio = (width <= 0 || height <= 0 ? 16 / 9 : width / height).clamp(0.5, 2.4).toDouble();
    final w = ratio >= 1 ? size : size * ratio;
    final h = ratio >= 1 ? size / ratio : size;
    final tone = selected ? t.accent : t.textTertiary;
    return ExcludeSemantics(
      child: SizedBox(
        width: size,
        height: size * 0.75 + (window ? 0 : 5),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: w.clamp(0.0, size),
                height: h.clamp(0.0, size * 0.75),
                decoration: BoxDecoration(
                  color: selected ? t.accentSoft : t.surfaceSunken,
                  borderRadius: BorderRadius.circular(window ? 4 : 5),
                  border: Border.all(color: tone, width: 1.5),
                ),
                child: window
                    ? Align(
                        alignment: Alignment.topCenter,
                        child: Container(
                          height: 7,
                          decoration: BoxDecoration(
                            color: tone.withValues(alpha: 0.3),
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(2.5)),
                          ),
                        ),
                      )
                    : null,
              ),
              if (!window) ...[
                Container(width: 2, height: 3, color: tone),
                Container(
                  width: (w * 0.4).clamp(8.0, 26.0),
                  height: 2,
                  decoration: BoxDecoration(
                    color: tone,
                    borderRadius: BorderRadius.circular(1),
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

/// A status pill for something that is on its way ("Coming soon"): quiet, so
/// that it reads as a label and not as a state of the device.
class KdSoonBadge extends StatelessWidget {
  const KdSoonBadge(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: t.outline),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(color: t.textTertiary),
      ),
    );
  }
}

/// A side of a main screen.
enum KdSide { left, right, top, bottom }

/// Picks on which side of the main screen another screen sits, drawn the way the screens would
/// lie on a desk: the main screen in the middle and a place on each side, the chosen one filled.
///
/// [labels] names the four places (for the eye and for screen readers); [centerLabel] names the
/// main screen.
class KdSidePicker extends StatelessWidget {
  const KdSidePicker({
    super.key,
    required this.value,
    required this.onChanged,
    required this.labels,
    required this.centerLabel,
    this.enabled = true,
    this.width = 240,
  });

  final KdSide value;
  final ValueChanged<KdSide>? onChanged;
  final Map<KdSide, String> labels;
  final String centerLabel;
  final bool enabled;

  /// Width of the drawing; its height follows.
  final double width;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final unit = width / 6;
    const gap = 6.0;
    final side = unit * 1.6;
    final centerW = unit * 2.6;
    final centerH = unit * 1.7;
    final height = centerH + 2 * (side * 0.75) + 2 * gap;
    Widget slot(KdSide s, double w, double h) {
      final selected = s == value;
      return Semantics(
        button: true,
        selected: selected,
        enabled: enabled && onChanged != null,
        // The label is spoken once: the text inside repeats it.
        excludeSemantics: true,
        onTap: enabled && onChanged != null ? () => onChanged!(s) : null,
        label: labels[s],
        child: KdHover(
          cursor: enabled && onChanged != null
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          builder: (context, hovered) => GestureDetector(
            key: ValueKey('side-${s.name}'),
            behavior: HitTestBehavior.opaque,
            onTap: enabled && onChanged != null ? () => onChanged!(s) : null,
            child: AnimatedContainer(
              duration: KdTokens.fast,
              width: w,
              height: h,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? t.accentSoft
                    : (hovered && enabled ? t.surfaceSunken : Colors.transparent),
                borderRadius: BorderRadius.circular(KdTokens.rSmall),
                border: Border.all(
                  color: selected ? t.accent : t.outlineStrong,
                  width: selected ? 1.5 : 1,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(
                  labels[s] ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelSmall!.copyWith(
                    color: selected ? t.accent : t.textSecondary,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      container: true,
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          alignment: Alignment.center,
          children: [
            ExcludeSemantics(
              child: Container(
                width: centerW,
                height: centerH,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: t.surfaceSunken,
                  borderRadius: BorderRadius.circular(KdTokens.rSmall),
                  border: Border.all(color: t.outline),
                ),
                child: Text(
                  centerLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelSmall!.copyWith(color: t.textTertiary),
                ),
              ),
            ),
            Positioned(
              left: (width - centerW) / 2 - gap - side * 0.7,
              child: slot(KdSide.left, side * 0.7, centerH),
            ),
            Positioned(
              right: (width - centerW) / 2 - gap - side * 0.7,
              child: slot(KdSide.right, side * 0.7, centerH),
            ),
            Positioned(
              top: 0,
              child: slot(KdSide.top, centerW, side * 0.75),
            ),
            Positioned(
              bottom: 0,
              child: slot(KdSide.bottom, centerW, side * 0.75),
            ),
          ],
        ),
      ),
    );
  }
}
