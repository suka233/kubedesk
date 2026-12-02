import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';

/// The image the sign-in form asks to be read once several attempts have failed, with the box
/// for the answer. Selecting the picture, or "Try another", asks for a new one; the answer
/// ignores case, so the box leaves it alone.
class SignInCaptchaField extends StatelessWidget {
  const SignInCaptchaField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.captcha,
    required this.loading,
    required this.failed,
    required this.enabled,
    required this.onRefresh,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// The image on screen, or null while one is being fetched or when that failed.
  final AccountCaptcha? captcha;
  final bool loading;
  final bool failed;

  /// False while a request is running.
  final bool enabled;
  final VoidCallback onRefresh;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('sign-in-captcha'),
                controller: controller,
                focusNode: focusNode,
                enabled: enabled && captcha != null,
                maxLength: 8,
                textInputAction: TextInputAction.done,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => onSubmitted?.call(),
                style: monoStyle(context, size: 18, weight: FontWeight.w600, letterSpacing: 3),
                decoration: InputDecoration(
                  labelText: l.signInCaptchaLabel,
                  counterText: '',
                  prefixIcon: Icon(Icons.shield_outlined, size: 18, color: t.textTertiary),
                ),
              ),
            ),
            const SizedBox(width: KdTokens.s12),
            _CaptchaPicture(
              captcha: captcha,
              loading: loading,
              failed: failed,
              onTap: loading ? null : onRefresh,
            ),
          ],
        ),
        const SizedBox(height: KdTokens.s4),
        Row(
          children: [
            Expanded(
              child: Text(
                l.signInCaptchaHint,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
              ),
            ),
            TextButton.icon(
              key: const ValueKey('sign-in-captcha-refresh'),
              onPressed: loading ? null : onRefresh,
              icon: loading
                  ? const SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              label: Text(l.signInCaptchaRefresh),
            ),
          ],
        ),
      ],
    );
  }
}

/// The picture itself. Always light, whatever the theme: the characters are drawn for a
/// light background.
class _CaptchaPicture extends StatelessWidget {
  const _CaptchaPicture({
    required this.captcha,
    required this.loading,
    required this.failed,
    required this.onTap,
  });

  final AccountCaptcha? captcha;
  final bool loading;
  final bool failed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final image = captcha;
    Widget label(String message) => Padding(
      padding: const EdgeInsets.all(KdTokens.s8),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: const Color(0xFF566074)),
      ),
    );
    return Semantics(
      button: true,
      label: l.signInCaptchaImageLabel,
      child: Material(
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          side: BorderSide(color: t.outlineStrong),
        ),
        child: InkWell(
          key: const ValueKey('sign-in-captcha-image'),
          onTap: onTap,
          child: SizedBox(
            width: 148,
            height: 56,
            child: image != null
                ? Image.memory(
                    image.imageBytes,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => Center(child: label(l.signInCaptchaLoadFailed)),
                  )
                : Center(
                    child: failed && !loading
                        ? label(l.signInCaptchaLoadFailed)
                        : const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                  ),
          ),
        ),
      ),
    );
  }
}
