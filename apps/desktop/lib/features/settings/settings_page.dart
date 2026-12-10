import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../util/labels.dart';
import '../account/account_settings.dart';
import '../home/home_styles.dart' show Reveal;
import '../home/host_support.dart';
import '../install/install_entries.dart';
import '../install/windows_install.dart';
import '../onboarding/server_setup.dart';
import 'device_name_editor.dart';
import 'fixed_password_dialog.dart';
import 'maintenance_settings.dart';
import 'settings_about.dart';
import 'settings_accept.dart';
import 'settings_assist.dart';
import 'settings_background.dart';
import 'settings_display.dart';
import 'settings_drm_capture.dart';
import 'settings_errors.dart';
import 'settings_fraud_note.dart';
import 'settings_host_security.dart';
import 'settings_lock.dart';
import 'settings_lock_section.dart';
import 'settings_proxy.dart';
import 'settings_read_only.dart';
import 'settings_remote_apps.dart';
import 'settings_server_tile.dart';
import 'settings_widgets.dart';
import 'unattended_status.dart';
import 'unattended_wizard.dart';

/// Application settings. Every change is saved immediately.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.onBack});

  final VoidCallback onBack;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  StreamSubscription<ServerStatus>? _statusSub;
  final ScrollController _scroll = ScrollController();
  ServerStatus _status = const ServerStatus.offline();

  /// The user just chose "connect directly when the password is correct": the scam reminder
  /// shows under the options until they choose something else or leave the page.
  bool _acceptNote = false;

  /// The install controls, when this is Windows; their state decides whether
  /// the uninstall tile shows.
  WindowsInstall? _install;

  KubeDeskClient get _client => KubeDeskClient.instance;
  SettingsController get _settings => SettingsController.instance;

  @override
  void initState() {
    super.initState();
    _status = _client.currentServerStatus;
    _statusSub = _client.serverStatus.listen((s) {
      if (mounted) setState(() => _status = s);
    });
    _install = WindowsInstall.of(_client)?..addListener(_onInstallChanged);
  }

  void _onInstallChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    unawaited(_statusSub?.cancel());
    _install?.removeListener(_onInstallChanged);
    _scroll.dispose();
    super.dispose();
  }

  /// Saves a change. Protected settings ask for the PIN first when it is set;
  /// a failure is explained in plain words.
  void _update(AppSettings Function(AppSettings s) change) => unawaited(() async {
    final l = context.l10n;
    try {
      await runUnlocked(context, () => _settings.update(change));
    } on Object catch (error) {
      // The change was stored, only the server could not be reached with it.
      if (error is KdError && error.code == KdErrorCode.network) {
        await _settings.load();
        if (mounted) showKdToast(context, l.settingsSavedUnreachable);
        return;
      }
      if (mounted) showKdToast(context, settingsErrorText(l, error), tone: KdTone.danger);
    }
  }());

  Future<void> _changeServer() async {
    if (!await ensureUnlocked(context) || !mounted) return;
    final l = context.l10n;
    final changed = await showDialog<bool>(
      context: context,
      builder: (context) => KdDialog(
        title: l.settingsServerChangeTitle,
        icon: Icons.dns_outlined,
        maxWidth: 520,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.actionCancel),
          ),
        ],
        child: ServerSetupPanel(
          initialAddress: _settings.value.serverAddress,
          onTrusted: (_) => Navigator.of(context).pop(true),
        ),
      ),
    );
    if (changed == true && mounted) showKdToast(context, l.settingsServerChanged);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.onBack},
      child: Focus(
        autofocus: true,
        child: ColoredBox(
          color: t.canvas,
          child: Column(
            children: [
              _Header(title: l.settingsTitle, onBack: widget.onBack),
              // A hairline appears under the header once content scrolls beneath it.
              AnimatedBuilder(
                animation: _scroll,
                builder: (context, _) => AnimatedContainer(
                  duration: KdTokens.fast,
                  height: 1,
                  color: _scroll.hasClients && _scroll.offset > 2 ? t.outline : Colors.transparent,
                ),
              ),
              Expanded(
                child: ListenableBuilder(
                  listenable: _settings,
                  // The Linux service starts and stops without the app restarting, and the
                  // body follows it.
                  builder: (context, _) => ServiceReadOnlyBuilder(
                    builder: (context, serviceReadOnly) =>
                        _buildBody(context, _settings.value, serviceReadOnly),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, AppSettings s, bool serviceReadOnly) {
    final l = context.l10n;
    final device = _client.localDevice;
    final hostSupport = _client.hostSupport;
    final hasUnattended = _client is ConnectTargets && UnattendedReadiness.availableTo(_client);
    // The settings the service keeps, as a sign-in that may only look sees them.
    final readOnly = serviceReadOnly && hostSupport.canHost;
    Widget owned(Widget child) => ReadOnlyScope(readOnly: readOnly, child: child);
    return Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(KdTokens.s24, KdTokens.s8, KdTokens.s24, KdTokens.s32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SettingsLockBanner(),
                SettingsSection(
                  title: l.settingsSectionServer,
                  trailing: const ProtectedMark(),
                  children: [
                    ServerTile(address: s.serverAddress, status: _status, onChange: _changeServer),
                    if (_client is ConnectTargets) const DeviceNameTile(),
                    ProxyTile(proxy: s.proxy),
                  ],
                ),
                const AccountSettingsSection(),
                const SizedBox(height: KdTokens.s24),
                SettingsSection(
                  title: l.settingsSectionAppearance,
                  children: [
                    SettingTile(
                      title: l.settingsTheme,
                      hint: l.settingsThemeHint,
                      child: SettingsSegmented<ThemeSetting>(
                        key: const ValueKey('settings-theme'),
                        label: l.settingsTheme,
                        value: s.theme,
                        onChanged: (v) => _update((s) => s.copyWith(theme: v)),
                        options: [
                          KdSegment(
                            ThemeSetting.system,
                            l.settingsThemeSystem,
                            icon: Icons.brightness_auto_rounded,
                          ),
                          KdSegment(
                            ThemeSetting.light,
                            l.settingsThemeLight,
                            icon: Icons.light_mode_outlined,
                          ),
                          KdSegment(
                            ThemeSetting.dark,
                            l.settingsThemeDark,
                            icon: Icons.dark_mode_outlined,
                          ),
                        ],
                      ),
                    ),
                    SettingTile(
                      title: l.settingsTabBar,
                      hint: l.settingsTabBarHint,
                      child: SettingsSegmented<TabBarPosition>(
                        key: const ValueKey('settings-tab-bar'),
                        label: l.settingsTabBar,
                        value: s.tabBarPosition,
                        onChanged: (v) => _update((s) => s.copyWith(tabBarPosition: v)),
                        options: [
                          KdSegment(
                            TabBarPosition.top,
                            l.settingsTabBarTop,
                            icon: Icons.web_asset_rounded,
                          ),
                          KdSegment(
                            TabBarPosition.left,
                            l.settingsTabBarLeft,
                            icon: Icons.view_sidebar_outlined,
                          ),
                        ],
                      ),
                    ),
                    SettingTile(
                      title: l.settingsLanguage,
                      hint: l.settingsLanguageHint,
                      child: SettingsSegmented<LanguageSetting>(
                        key: const ValueKey('settings-language'),
                        label: l.settingsLanguage,
                        value: s.language,
                        onChanged: (v) => _update((s) => s.copyWith(language: v)),
                        options: [
                          KdSegment(LanguageSetting.system, l.settingsLanguageSystem),
                          KdSegment(LanguageSetting.zh, l.settingsLanguageZh),
                          KdSegment(LanguageSetting.en, l.settingsLanguageEn),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: KdTokens.s24),
                SettingsSection(
                  title: l.settingsSectionConnection,
                  children: [
                    SettingTile(
                      title: l.settingsQuality,
                      hint: l.settingsQualityHint,
                      child: SettingsSegmented<QualityPreset>(
                        key: const ValueKey('settings-quality'),
                        label: l.settingsQuality,
                        value: s.defaultQuality,
                        onChanged: (v) => _update((s) => s.copyWith(defaultQuality: v)),
                        options: [
                          KdSegment(QualityPreset.auto, l.settingsQualityAuto),
                          KdSegment(QualityPreset.speed, l.settingsQualitySpeed),
                          KdSegment(QualityPreset.balanced, l.settingsQualityBalanced),
                          KdSegment(QualityPreset.quality, l.settingsQualityQuality),
                        ],
                      ),
                    ),
                    SettingTile(
                      title: l.settingsKeyboard,
                      hint: l.settingsKeyboardHint,
                      child: SettingsSegmented<KeyboardMode>(
                        key: const ValueKey('settings-keyboard'),
                        label: l.settingsKeyboard,
                        value: s.keyboardMode,
                        onChanged: (v) => _update((s) => s.copyWith(keyboardMode: v)),
                        options: [
                          KdSegment(KeyboardMode.mapped, l.settingsKeyboardMapped),
                          KdSegment(KeyboardMode.translate, l.settingsKeyboardTranslate),
                        ],
                      ),
                    ),
                    SettingTile(
                      title: l.settingsMacShortcuts,
                      hint: l.settingsMacShortcutsHint,
                      child: Switch(
                        key: const ValueKey('settings-mac-shortcuts'),
                        value: s.macShortcutMapping,
                        onChanged: (v) => _update((s) => s.copyWith(macShortcutMapping: v)),
                      ),
                    ),
                    ...displayPreferenceTiles(context, s, _update),
                  ],
                ),
                const RemoteAppsSettingsSection(),
                const SizedBox(height: KdTokens.s24),
                if (!hostSupport.canHost)
                  SettingsSection(
                    title: l.settingsSectionSecurity,
                    children: [HostUnavailableNote(support: hostSupport, framed: false)],
                  )
                else
                  SettingsSection(
                    title: l.settingsSectionSecurity,
                    trailing: const ProtectedMark(),
                    children: [
                      if (readOnly) const ServiceReadOnlyNote(),
                      owned(
                        SettingTile(
                          title: l.settingsAcceptTitle,
                          hint: l.settingsAcceptHint,
                          block: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ApprovalManagedBuilder(
                                builder: (context, managed) => AcceptModeOptions(
                                  value: s.approvalMode,
                                  managed: managed,
                                  onChanged: (m) {
                                    setState(() => _acceptNote = m == ApprovalMode.passwordDirect);
                                    _update((s) => s.copyWith(approvalMode: m));
                                  },
                                ),
                              ),
                              Reveal(
                                show: _acceptNote && s.approvalMode == ApprovalMode.passwordDirect,
                                child: Padding(
                                  padding: const EdgeInsets.only(top: KdTokens.s12),
                                  child: FraudNote(
                                    key: const ValueKey('settings-fraud-note-accept'),
                                    message: l.settingsFraudNoteAccept,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      owned(
                        SettingTile(
                          title: l.settingsDefaultPermissions,
                          hint: l.settingsDefaultPermissionsHint,
                          block: true,
                          child: Wrap(
                            spacing: KdTokens.s8,
                            runSpacing: KdTokens.s8,
                            children: [
                              for (final p in Permission.values)
                                PermissionToggleChip(
                                  icon: permissionIcon(p),
                                  label: permissionLabel(context, p),
                                  selected:
                                      p == Permission.view || s.defaultPermissions.contains(p),
                                  locked: p == Permission.view,
                                  lockedTooltip: l.settingsPermissionLocked,
                                  onChanged: (on) => _update(
                                    (s) => s.copyWith(
                                      defaultPermissions: {
                                        for (final q in Permission.values)
                                          if (q == Permission.view ||
                                              (q == p ? on : s.defaultPermissions.contains(q)))
                                            q,
                                      },
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      owned(
                        SettingTile(
                          title: l.settingsOtpLength,
                          hint: l.settingsOtpLengthHint,
                          child: SettingsSegmented<int>(
                            key: const ValueKey('settings-otp-length'),
                            label: l.settingsOtpLength,
                            value: s.otpLength,
                            onChanged: (v) => _update((s) => s.copyWith(otpLength: v)),
                            options: const [
                              KdSegment(6, '6'),
                              KdSegment(8, '8'),
                              KdSegment(10, '10'),
                            ],
                          ),
                        ),
                      ),
                      owned(_FixedPasswordTile(client: _client)),
                      if (hasUnattended) const UnattendedSettingTile(),
                      // Only a Linux desktop with the background service offers it.
                      if (hasUnattended) const DrmCaptureTile(),
                    ],
                  ),
                if (hostSupport.canHost) owned(const HostSecuritySection()),
                owned(const SettingsLockSection()),
                if (hostSupport.canHost) owned(const AssistSettingsSection()),
                const SizedBox(height: KdTokens.s24),
                SettingsSection(
                  title: l.settingsSectionSystem,
                  children: [
                    if (BackgroundRunTile.shownFor(_client))
                      BackgroundRunTile(
                        enabled: s.launchAtLogin,
                        onChanged: (v) => _update((s) => s.copyWith(launchAtLogin: v)),
                      ),
                    if (_install case final install?
                        when install.state == WindowsInstallState.installed)
                      const UninstallTile(),
                    if (_client.desktopMaintenance != null)
                      MaintenanceSettings(maintenance: _client.desktopMaintenance!),
                  ],
                ),
                const SizedBox(height: KdTokens.s24),
                SettingsSection(
                  title: l.settingsSectionAbout,
                  children: [AboutTile(device: device)],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.onBack});

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(KdTokens.s24, KdTokens.s16, KdTokens.s24, KdTokens.s8),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Row(
          children: [
            KdIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: context.l10n.actionBack,
              onPressed: onBack,
              size: 36,
              iconSize: 20,
            ),
            const SizedBox(width: KdTokens.s8),
            Semantics(
              header: true,
              child: Text(title, style: Theme.of(context).textTheme.headlineSmall),
            ),
          ],
        ),
      ),
    ),
  );
}

class _FixedPasswordTile extends StatefulWidget {
  const _FixedPasswordTile({required this.client});

  final KubeDeskClient client;

  @override
  State<_FixedPasswordTile> createState() => _FixedPasswordTileState();
}

class _FixedPasswordTileState extends State<_FixedPasswordTile> {
  Future<void> _set() async {
    await showFixedPasswordDialog(context);
    if (mounted) setState(() {});
  }

  Future<void> _clear() async {
    await confirmClearFixedPassword(context);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final isSet = widget.client.hasFixedPassword;
    return SettingTile(
      title: l.settingsFixedPassword,
      hint: l.settingsFixedPasswordHint,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          KdStatusPill(
            label: isSet ? l.settingsFixedPasswordIsSet : l.settingsFixedPasswordNotSet,
            tone: isSet ? KdTone.success : KdTone.neutral,
          ),
          const SizedBox(width: KdTokens.s12),
          OutlinedButton(
            onPressed: _set,
            child: Text(
              isSet ? l.settingsFixedPasswordChangeAction : l.settingsFixedPasswordSetAction,
            ),
          ),
          if (isSet) ...[
            const SizedBox(width: KdTokens.s8),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: context.kd.danger),
              onPressed: _clear,
              child: Text(l.settingsFixedPasswordClearAction),
            ),
          ],
        ],
      ),
    );
  }
}
