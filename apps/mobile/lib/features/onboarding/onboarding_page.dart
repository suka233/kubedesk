import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import 'brand_mark.dart';
import 'server_setup.dart';

/// First-run page: a short welcome and the server setup (address, then
/// fingerprint check). Scrolls above the keyboard.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, this.onSkip, this.onFinished});

  /// Called when the user chooses to set up later.
  final VoidCallback? onSkip;

  /// Called after the server was trusted (the address is already stored).
  final ValueChanged<String>? onFinished;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  ServerSetupPhase _phase = ServerSetupPhase.address;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final step = _phase == ServerSetupPhase.address ? 0 : 1;
    final names = [l.onboardingStepServer, l.onboardingStepVerify];
    return Scaffold(
      backgroundColor: t.canvas,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(KdTokens.s20),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const BrandMark(size: 56),
                      const SizedBox(width: KdTokens.s16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(l.onboardingWelcome(Brand.productName), style: text.headlineSmall),
                            const SizedBox(height: 2),
                            Text(
                              l.onboardingWelcomeBody,
                              style: text.bodyMedium!.copyWith(color: t.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: KdTokens.s24),
                  KdCard(
                    padding: const EdgeInsets.all(KdTokens.s20),
                    radius: KdTokens.rDialog,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _StepIndicator(names: names, current: step),
                        const SizedBox(height: KdTokens.s20),
                        ServerSetupPanel(
                          onPhaseChanged: (p) => setState(() => _phase = p),
                          onTrusted: (a) => widget.onFinished?.call(a),
                        ),
                      ],
                    ),
                  ),
                  if (widget.onSkip != null && _phase == ServerSetupPhase.address) ...[
                    const SizedBox(height: KdTokens.s8),
                    TextButton(onPressed: widget.onSkip, child: Text(l.onboardingLater)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Two bars with the current step named, announced as "Step 1 of 2: Server".
class _StepIndicator extends StatelessWidget {
  const _StepIndicator({required this.names, required this.current});

  final List<String> names;
  final int current;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      label: l.onboardingStepSemantics(current + 1, names.length, names[current]),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (var i = 0; i < names.length; i++) ...[
                if (i > 0) const SizedBox(width: KdTokens.s4),
                Expanded(
                  child: AnimatedContainer(
                    duration: KdTokens.medium,
                    height: 4,
                    decoration: BoxDecoration(
                      color: i <= current ? t.accent : t.surfaceSunken,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: KdTokens.s8),
          Text(
            '${current + 1} / ${names.length}  ${names[current]}',
            style: text.labelMedium!.copyWith(color: t.textSecondary),
          ),
        ],
      ),
    );
  }
}
