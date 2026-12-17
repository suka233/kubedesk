import 'package:flutter/material.dart';

import 'tokens.dart';
import 'widgets.dart';

/// Smallest touch target of the phone layouts.
const double kdMinTouchTarget = 44;

/// Page frame of the phone screens: a quiet top bar with the title and back
/// button, the canvas colour behind, and the bottom safe area kept clear.
///
/// [body] fills the space under the bar; it scrolls by itself when it needs to.
class KdPage extends StatelessWidget {
  const KdPage({
    super.key,
    required this.title,
    required this.body,
    this.actions = const [],
    this.showBack = true,
    this.bottom,
    this.resizeForKeyboard = true,
  });

  final String title;
  final Widget body;

  /// Icon buttons at the end of the top bar.
  final List<Widget> actions;
  final bool showBack;

  /// Pinned below the body (for example a primary button); sits above the
  /// bottom safe area.
  final Widget? bottom;
  final bool resizeForKeyboard;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    // The app bar only draws a back button when there is a route to pop.
    final back = showBack && (ModalRoute.of(context)?.impliesAppBarDismissal ?? false);
    return Scaffold(
      backgroundColor: t.canvas,
      resizeToAvoidBottomInset: resizeForKeyboard,
      appBar: AppBar(
        backgroundColor: t.canvas,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: false,
        automaticallyImplyLeading: showBack,
        titleSpacing: back ? 0 : KdTokens.s16,
        toolbarHeight: 56,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge!.copyWith(color: t.textPrimary),
        ),
        actions: [...actions, const SizedBox(width: KdTokens.s4)],
      ),
      body: SafeArea(
        top: false,
        bottom: bottom == null,
        child: Column(
          children: [
            Expanded(child: body),
            if (bottom != null)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s16,
                    KdTokens.s8,
                    KdTokens.s16,
                    KdTokens.s12,
                  ),
                  child: bottom,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A [KdCard] holding rows separated by hairlines, the usual shape of a
/// settings or list group on a phone.
class KdListGroup extends StatelessWidget {
  const KdListGroup({super.key, required this.children, this.padding = EdgeInsets.zero});

  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    // A Material (not a decorated box) so that the ink of tappable rows shows.
    return Material(
      color: t.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rCard),
        side: BorderSide(color: t.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) Divider(height: 1, indent: KdTokens.s16, color: t.outline),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// One row of a [KdListGroup]: optional leading icon tile, title, subtitle
/// and a trailing widget (a chevron when it is tappable and none is given).
/// At least [kdMinTouchTarget] high.
class KdNavRow extends StatelessWidget {
  const KdNavRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.leading,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.tone = KdTone.neutral,
    this.minHeight = 56,
    this.semanticsLabel,
  });

  final String title;
  final String? subtitle;

  /// Icon drawn in a small tinted tile; ignored when [leading] is set.
  final IconData? icon;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final KdTone tone;
  final double minHeight;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final lead =
        leading ??
        (icon == null
            ? null
            : Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: tone.background(t),
                  borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: tone == KdTone.neutral ? t.textSecondary : tone.foreground(t),
                ),
              ));
    final end =
        trailing ??
        (onTap == null ? null : Icon(Icons.chevron_right_rounded, color: t.textTertiary));
    return Semantics(
      button: onTap != null,
      label: semanticsLabel,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
            child: Row(
              children: [
                if (lead != null) ...[lead, const SizedBox(width: KdTokens.s12)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: text.bodyLarge!.copyWith(
                          fontWeight: FontWeight.w500,
                          color: onTap == null && trailing == null
                              ? t.textPrimary
                              : (tone == KdTone.danger ? t.danger : t.textPrimary),
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle!, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                      ],
                    ],
                  ),
                ),
                if (end != null) ...[const SizedBox(width: KdTokens.s12), end],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens a modal bottom sheet in the KubeDesk style: rounded top, grabber,
/// optional [title], content kept above the keyboard and the bottom safe area.
///
/// The sheet is scroll-controlled, so tall content (forms, lists) works; it
/// never grows past 90% of the screen height.
Future<T?> showKdSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
  bool isDismissible = true,
  bool enableDrag = true,
}) {
  final t = context.kd;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    backgroundColor: t.surfaceRaised,
    barrierColor: t.scrim,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(KdTokens.rDialog)),
    ),
    builder: (context) => KdSheetBody(title: title, child: builder(context)),
  );
}

/// Content frame used by [showKdSheet].
class KdSheetBody extends StatelessWidget {
  const KdSheetBody({super.key, required this.child, this.title});

  final Widget child;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final insets = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedPadding(
      duration: KdTokens.fast,
      padding: EdgeInsets.only(bottom: insets),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: KdTokens.s8, bottom: KdTokens.s12),
                decoration: BoxDecoration(
                  color: t.outlineStrong,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s20,
                  0,
                  KdTokens.s20,
                  KdTokens.s12,
                ),
                child: Text(
                  title!,
                  style: Theme.of(context).textTheme.titleLarge!.copyWith(color: t.textPrimary),
                ),
              ),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}
