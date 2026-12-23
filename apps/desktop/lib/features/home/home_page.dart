import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../account/account_card.dart';
import '../account/account_header.dart';
import '../connect/connect_flow.dart';
import '../debug/mock_debug_menu.dart';
import '../host/host_sessions_card.dart';
import '../nearby/nearby_entry.dart';
import '../nearby/nearby_page.dart';
import '../onboarding/brand_mark.dart';
import '../onboarding/mac_permission_guide.dart';
import '../onboarding/onboarding_page.dart';
import '../rdp/rdp_tunnels_card.dart';
import '../settings/settings_page.dart';
import 'connect_card.dart';
import 'device_card.dart';
import 'home_navigation.dart';
import 'lan_card.dart';
import 'privacy_notice.dart';
import 'recent_list.dart';

/// Content of the pinned home tab: first-run setup, the home view, and the
/// settings page, with the home view kept alive underneath the settings.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late bool _firstRun =
      MacPermissionGuide.available && SettingsController.instance.value.serverAddress.isEmpty;

  void _finishOnboarding({required bool skip}) {
    setState(() => _firstRun = false);
    final restored = MacPermissionGuide.instance.restoredPage;
    if (restored.value?.page == PermissionGuidePage.onboarding) restored.value = null;
    HomeNavigation.onboardingSkipped.value = skip;
  }

  @override
  Widget build(BuildContext context) {
    final restored = MacPermissionGuide.instance.restoredPage;
    return ListenableBuilder(
      listenable: Listenable.merge([
        SettingsController.instance,
        HomeNavigation.route,
        HomeNavigation.onboardingSkipped,
        restored,
      ]),
      builder: (context, _) {
        final needsSetup =
            SettingsController.instance.value.serverAddress.isEmpty &&
            !HomeNavigation.onboardingSkipped.value;
        final resumePermissions = restored.value?.page == PermissionGuidePage.onboarding;
        if (needsSetup ||
            resumePermissions ||
            _firstRun && !HomeNavigation.onboardingSkipped.value) {
          return ColoredBox(
            color: context.kd.canvas,
            child: OnboardingPage(
              startAtPermissions: resumePermissions,
              onFinished: () => _finishOnboarding(skip: false),
              onSkip: () => _finishOnboarding(skip: true),
            ),
          );
        }
        final route = HomeNavigation.route.value;
        final inSettings = route != HomeRoute.home;
        return ColoredBox(
          color: context.kd.canvas,
          child: Stack(
            children: [
              // Stays built (and keeps its field content) while settings show.
              Positioned.fill(
                child: ExcludeFocus(
                  excluding: inSettings,
                  child: Visibility(
                    visible: !inSettings,
                    maintainState: true,
                    maintainAnimation: true,
                    child: const HomeView(),
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: KdTokens.medium,
                  switchInCurve: KdTokens.curve,
                  switchOutCurve: KdTokens.curve,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0.03, 0),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: switch (route) {
                    HomeRoute.settings => ColoredBox(
                      key: const ValueKey('settings'),
                      color: context.kd.canvas,
                      child: const SettingsPage(onBack: HomeNavigation.closeSettings),
                    ),
                    HomeRoute.nearby => ColoredBox(
                      key: const ValueKey('nearby'),
                      color: context.kd.canvas,
                      child: const NearbyPage(onBack: HomeNavigation.openHome),
                    ),
                    HomeRoute.home => const SizedBox.shrink(key: ValueKey('none')),
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The two-column home screen.
class HomeView extends StatefulWidget {
  const HomeView({super.key});

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  final TextEditingController _id = TextEditingController();
  final FocusNode _idFocus = FocusNode();
  final ScrollController _scroll = ScrollController();
  bool _viewOnly = false;
  ConnectPath _path = ConnectPath.auto;

  @override
  void dispose() {
    _id.dispose();
    _idFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _connect({String? peerId, bool? viewOnly, ResolveConnectPeer? resolvePeer}) {
    final id = (peerId ?? _id.text).trim();
    if (id.isEmpty) return;
    if (joinsAsGuest(id)) {
      unawaited(ConnectFlow.runGuest(context, id));
      return;
    }
    unawaited(
      ConnectFlow.run(
        context,
        ConnectRequest(peerId: id, path: _path, viewOnly: viewOnly ?? _viewOnly),
        resolvePeer: resolvePeer,
      ),
    );
  }

  void _fill(String peerId) {
    _id.value = TextEditingValue(
      text: peerId,
      selection: TextSelection.collapsed(offset: peerId.length),
    );
    _idFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _Header(
          onQuickConnect: (id) {
            _fill(id);
            _connect(peerId: id);
          },
        ),
        // Outside the scrolling content, so that a narrow window scrolled to the connect field
        // still shows it.
        LayoutBuilder(
          builder: (context, constraints) => Padding(
            padding: EdgeInsets.symmetric(horizontal: constraints.maxWidth >= 860 ? 28 : 16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: const PrivacyNotice(gap: KdTokens.s8),
              ),
            ),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 860;
              final gutter = wide ? 20.0 : 16.0;
              final connect = ConnectCard(
                controller: _id,
                focusNode: _idFocus,
                viewOnly: _viewOnly,
                path: _path,
                onViewOnlyChanged: (v) => setState(() => _viewOnly = v),
                onPathChanged: (p) => setState(() => _path = p),
                onConnect: (id, {resolvePeer}) => _connect(peerId: id, resolvePeer: resolvePeer),
              );
              final recent = RecentCard(
                onFill: (r) => _fill(r.peerId),
                onConnect: (r, {bool viewOnly = false}) =>
                    _connect(peerId: r.peerId, viewOnly: viewOnly || _viewOnly),
              );
              final right = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  connect,
                  RdpTunnelsCard(gap: gutter),
                  AccountCard(
                    gap: gutter,
                    onConnect: (id) => _connect(peerId: id),
                  ),
                  LanDevicesCard(gap: gutter),
                  SizedBox(height: gutter),
                  recent,
                ],
              );
              final body = wide
                  ? IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: (constraints.maxWidth * 0.38).clamp(340.0, 420.0),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                HostSessionsCard(gap: gutter),
                                const DeviceCard(),
                              ],
                            ),
                          ),
                          SizedBox(width: gutter),
                          Expanded(child: right),
                        ],
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        HostSessionsCard(gap: gutter),
                        const DeviceCard(),
                        SizedBox(height: gutter),
                        right,
                      ],
                    );
              return Scrollbar(
                controller: _scroll,
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: EdgeInsets.fromLTRB(wide ? 28 : 16, 4, wide ? 28 : 16, 28),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1120),
                      child: body,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onQuickConnect});

  final ValueChanged<String> onQuickConnect;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 16, 20, 12),
      child: Row(
        children: [
          const BrandMark(size: 28),
          const SizedBox(width: KdTokens.s12),
          Flexible(
            child: Text(
              Brand.productName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium!.copyWith(color: t.textPrimary),
            ),
          ),
          const Spacer(),
          const AccountHeaderEntry(),
          const SizedBox(width: KdTokens.s8),
          const NearbyEntry(),
          const SizedBox(width: KdTokens.s4),
          MockDebugMenu(onQuickConnect: onQuickConnect),
          KdIconButton(
            icon: Icons.settings_outlined,
            tooltip: context.l10n.homeSettingsTooltip,
            size: 36,
            iconSize: 20,
            onPressed: HomeNavigation.openSettings,
          ),
        ],
      ),
    );
  }
}
