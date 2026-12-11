import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'virtual_display_sizes.dart';

/// Asks for the size of a virtual display that the menu has no entry for.
/// Closes with the width and height in pixels, or null when it is cancelled.
class VirtualSizeDialog extends StatefulWidget {
  const VirtualSizeDialog({super.key, this.initialWidth = 1920, this.initialHeight = 1080});

  final int initialWidth;
  final int initialHeight;

  @override
  State<VirtualSizeDialog> createState() => _VirtualSizeDialogState();
}

class _VirtualSizeDialogState extends State<VirtualSizeDialog> {
  late final TextEditingController _width = TextEditingController(text: '${widget.initialWidth}');
  late final TextEditingController _height = TextEditingController(text: '${widget.initialHeight}');

  @override
  void initState() {
    super.initState();
    // Typing replaces what is there.
    _width.selection = TextSelection(baseOffset: 0, extentOffset: _width.text.length);
  }

  @override
  void dispose() {
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  /// The size typed, when both sides and the whole of it are fine.
  (int, int)? get _valid {
    if (checkVirtualSide(_width.text) != null || checkVirtualSide(_height.text) != null) {
      return null;
    }
    final size = (int.parse(_width.text.trim()), int.parse(_height.text.trim()));
    return virtualSizeFits(size.$1, size.$2) ? size : null;
  }

  void _submit() {
    final size = _valid;
    if (size != null) Navigator.pop(context, size);
  }

  void _swap() {
    final width = _width.text;
    _width.text = _height.text;
    _height.text = width;
  }

  String? _sideError(AppLocalizations l, String text) {
    if (text.trim().isEmpty) return null;
    return switch (checkVirtualSide(text)) {
      null || VirtualSideProblem.missing => null,
      VirtualSideProblem.tooSmall => l.sessionVirtualCustomErrMin(kVirtualMinSide),
      VirtualSideProblem.tooLarge => l.sessionVirtualCustomErrMax(kVirtualMaxSide),
      VirtualSideProblem.odd => l.sessionVirtualCustomErrEven,
    };
  }

  Widget _field(
    AppLocalizations l,
    TextEditingController controller,
    String label, {
    bool autofocus = false,
  }) {
    return TextField(
      controller: controller,
      autofocus: autofocus,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(5),
      ],
      style: const TextStyle(fontFeatures: KdTheme.tabularFigures),
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(
        labelText: label,
        suffixText: 'px',
        errorText: _sideError(l, controller.text),
        errorMaxLines: 2,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdDialog(
      title: l.sessionVirtualCustomTitle,
      icon: Icons.add_to_queue_rounded,
      maxWidth: 460,
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context), child: Text(l.actionCancel)),
        ListenableBuilder(
          listenable: Listenable.merge([_width, _height]),
          builder: (context, _) => FilledButton(
            key: const ValueKey('virtual-size-add'),
            onPressed: _valid == null ? null : _submit,
            child: Text(l.sessionVirtualCustomAdd),
          ),
        ),
      ],
      child: ListenableBuilder(
        listenable: Listenable.merge([_width, _height]),
        builder: (context, _) {
          final size = _valid;
          final sidesFine =
              checkVirtualSide(_width.text) == null && checkVirtualSide(_height.text) == null;
          final tooManyPixels = sidesFine && size == null;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l.sessionVirtualCustomIntro,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
              const SizedBox(height: KdTokens.s16),
              LayoutBuilder(
                builder: (context, box) {
                  final swap = KdIconButton(
                    key: const ValueKey('virtual-size-swap'),
                    icon: Icons.swap_horiz_rounded,
                    tooltip: l.sessionVirtualCustomSwap,
                    onPressed: _swap,
                  );
                  final width = _field(l, _width, l.sessionVirtualCustomWidth, autofocus: true);
                  final height = _field(l, _height, l.sessionVirtualCustomHeight);
                  // A narrow dialog stacks the two.
                  if (box.maxWidth < 340) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        width,
                        const SizedBox(height: KdTokens.s12),
                        height,
                        Align(alignment: Alignment.centerRight, child: swap),
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: width),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          KdTokens.s8,
                          KdTokens.s12,
                          KdTokens.s8,
                          0,
                        ),
                        child: Text('×', style: text.titleMedium!.copyWith(color: t.textTertiary)),
                      ),
                      Expanded(child: height),
                      Padding(
                        padding: const EdgeInsets.only(left: KdTokens.s4, top: KdTokens.s4),
                        child: swap,
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: KdTokens.s12),
              if (tooManyPixels)
                Text(
                  l.sessionVirtualCustomErrPixels('33.5'),
                  key: const ValueKey('virtual-size-pixels-error'),
                  style: text.bodySmall!.copyWith(color: t.danger),
                )
              else
                Text(
                  l.sessionVirtualCustomHelp(kVirtualMinSide, kVirtualMaxSide),
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              const SizedBox(height: KdTokens.s16),
              _ShapePreview(size: size),
              const SizedBox(height: KdTokens.s8),
            ],
          );
        },
      ),
    );
  }
}

/// A little screen drawn in the shape of the size typed, and the name of that
/// shape.
class _ShapePreview extends StatelessWidget {
  const _ShapePreview({required this.size});

  final (int, int)? size;

  static const double _box = 56;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final size = this.size;
    final ratio = size == null ? null : aspectRatioLabel(size.$1, size.$2);
    var width = _box;
    var height = _box;
    if (size != null) {
      final aspect = size.$1 / size.$2;
      if (aspect >= 1) {
        height = _box / aspect;
      } else {
        width = _box * aspect;
      }
    }
    return Row(
      children: [
        SizedBox.square(
          dimension: _box,
          child: Center(
            child: AnimatedContainer(
              key: const ValueKey('virtual-size-preview'),
              duration: KdTokens.medium,
              curve: KdTokens.curve,
              width: size == null ? _box * 0.6 : width.clamp(6, _box),
              height: size == null ? _box * 0.6 : height.clamp(6, _box),
              decoration: BoxDecoration(
                color: size == null ? t.surfaceSunken : t.accentSoft,
                borderRadius: BorderRadius.circular(KdTokens.rSmall),
                border: Border.all(color: size == null ? t.outline : t.accent, width: 1.5),
              ),
            ),
          ),
        ),
        const SizedBox(width: KdTokens.s12),
        if (size != null)
          Expanded(
            child: Text(
              [
                '${size.$1}×${size.$2}',
                if (ratio != null) l.sessionVirtualCustomRatio(ratio),
              ].join(' · '),
              style: text.bodyMedium!.copyWith(
                color: t.textSecondary,
                fontFeatures: KdTheme.tabularFigures,
              ),
            ),
          ),
      ],
    );
  }
}
