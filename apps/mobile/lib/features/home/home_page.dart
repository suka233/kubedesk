import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../../shell/routes.dart';
import '../account/account_header.dart';
import '../account/my_devices.dart';
import '../connect/connect_flow.dart';
import '../debug/mock_debug_menu.dart';
import '../nearby/nearby_entry.dart';
import '../onboarding/brand_mark.dart';
import '../scan/scan_page.dart';
import '../session/open_session_widgets.dart';
import 'connect_card.dart';
import 'device_card.dart';
import 'list_refresh.dart';
import 'recent_list.dart';
import 'server_status.dart';

/// Width from which the home page uses two columns (a phone in landscape).
const double kHomeWideBreakpoint = 720;

/// The home page: the open sessions, server status, the connect card, recent
/// connections and, on Android, the "this device" card.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final TextEditingController _id = TextEditingController();
  final FocusNode _idFocus = FocusNode();
  bool _viewOnly = false;
  ConnectPath _path = ConnectPath.auto;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the background the connection may have dropped without a sound, and so may
    // that of a session whose page lies on top of this one.
    if (state == AppLifecycleState.resumed) unawaited(_reconnectAndReload());
  }

  /// Tries the server again at once, then reads the lists again. Ends when they are in or have
  /// failed, so a pull-to-refresh spinner never keeps turning.
  Future<void> _reconnectAndReload() async {
    await requestServerReconnect();
    await ListRefresh.home.run();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _id.dispose();
    _idFocus.dispose();
    super.dispose();
  }

  void _connect({String? peerId, bool? viewOnly, bool openApps = false}) {
    final id = (peerId ?? _id.text).trim();
    if (id.isEmpty) return;
    _idFocus.unfocus();
    if (GuestShare.looksLikeLink(id) && KubeDeskClient.instance is ClientAssistance) {
      unawaited(ConnectFlow.runGuest(context, id));
      return;
    }
    unawaited(
      ConnectFlow.run(
        context,
        ConnectRequest(peerId: id, path: _path, viewOnly: viewOnly ?? _viewOnly),
        openApps: openApps,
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

  bool get _isAndroid => KubeDeskClient.instance.localDevice.platform == DevicePlatform.android;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Scaffold(
      backgroundColor: t.canvas,
      // The list scrolls under the home indicator; its end padding keeps the
      // last row clear of it.
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _Header(
              onQuickConnect: (id) => _connect(peerId: id),
              onScan: () => unawaited(AppRoutes.openScan(context)),
              onNearby: () => unawaited(AppRoutes.openNearby(context)),
              onSettings: () => unawaited(AppRoutes.openSettings(context)),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= kHomeWideBreakpoint;
                  const gutter = KdTokens.s16;
                  final status = ServerStatusRow(
                    onOpenSettings: () => unawaited(AppRoutes.openSettings(context)),
                  );
                  final connect = ConnectCard(
                    controller: _id,
                    focusNode: _idFocus,
                    viewOnly: _viewOnly,
                    path: _path,
                    onViewOnlyChanged: (v) => setState(() => _viewOnly = v),
                    onPathChanged: (p) => setState(() => _path = p),
                    onSubmit: (id) => _connect(peerId: id),
                    onScan: () => unawaited(AppRoutes.openScan(context, intent: ScanIntent.any)),
                  );
                  final recent = RecentSection(
                    onConnect: (r, {bool viewOnly = false}) =>
                        _connect(peerId: r.peerId, viewOnly: viewOnly || _viewOnly),
                    onOpenApp: (r) => _connect(peerId: r.peerId, viewOnly: false, openApps: true),
                    onFill: (r) => _fill(r.peerId),
                  );
                  final myDevices = MyDevicesSection(
                    gap: gutter,
                    onConnect: (id) => _connect(peerId: id),
                    onOpenApp: (id) => _connect(peerId: id, viewOnly: false, openApps: true),
                  );
                  const device = DeviceCard();
                  const open = OpenSessionsSection(gap: gutter);
                  final body = wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  open,
                                  status,
                                  const SizedBox(height: gutter),
                                  connect,
                                  const SizedBox(height: gutter),
                                  const NearbyEntryCard(),
                                  if (_isAndroid) ...[const SizedBox(height: gutter), device],
                                ],
                              ),
                            ),
                            const SizedBox(width: gutter),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [myDevices, recent],
                              ),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            open,
                            status,
                            const SizedBox(height: gutter),
                            connect,
                            const SizedBox(height: gutter),
                            const NearbyEntryCard(),
                            const SizedBox(height: KdTokens.s24),
                            myDevices,
                            recent,
                            if (_isAndroid) ...[const SizedBox(height: KdTokens.s24), device],
                          ],
                        );
                  return RefreshIndicator(
                    key: const ValueKey('home-refresh'),
                    onRefresh: _reconnectAndReload,
                    color: t.accent,
                    backgroundColor: t.surface,
                    child: SingleChildScrollView(
                      // A page shorter than the screen can still be pulled down.
                      physics: const AlwaysScrollableScrollPhysics(),
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: EdgeInsets.fromLTRB(
                        KdTokens.s16,
                        KdTokens.s4,
                        KdTokens.s16,
                        KdTokens.s32 + MediaQuery.paddingOf(context).bottom,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1000),
                          child: body,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.onQuickConnect,
    required this.onScan,
    required this.onNearby,
    required this.onSettings,
  });

  final ValueChanged<String> onQuickConnect;
  final VoidCallback onScan;
  final VoidCallback onNearby;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s8, KdTokens.s8, KdTokens.s4),
      child: Row(
        children: [
          const BrandMark(size: 32),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Text(
              Brand.productName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium!.copyWith(color: t.textPrimary),
            ),
          ),
          MockDebugMenu(onQuickConnect: onQuickConnect),
          const AccountHeaderEntry(),
          KdIconButton(
            icon: Icons.qr_code_scanner_rounded,
            tooltip: l.homeScanTooltip,
            size: kdMinTouchTarget,
            iconSize: 22,
            onPressed: onScan,
          ),
          KdIconButton(
            key: const ValueKey('home-nearby-button'),
            icon: Icons.devices_rounded,
            tooltip: l.nearbyEntryTooltip,
            size: kdMinTouchTarget,
            iconSize: 22,
            onPressed: onNearby,
          ),
          KdIconButton(
            icon: Icons.settings_outlined,
            tooltip: l.homeSettingsTooltip,
            size: kdMinTouchTarget,
            iconSize: 22,
            onPressed: onSettings,
          ),
        ],
      ),
    );
  }
}
