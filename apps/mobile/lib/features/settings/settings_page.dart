import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart';
import '../../shell/routes.dart';
import '../../shell/settings_controller.dart';
import '../account/account_settings.dart';
import '../account/account_support.dart';
import '../home/list_refresh.dart';
import '../home/server_error_detail.dart';
import '../onboarding/server_setup.dart';
import '../session/touch_mode_choices.dart';
import 'about_section.dart';
import 'accept_mode.dart';
import 'device_name_sheet.dart';
import 'display_prefs.dart';
import 'fixed_password_sheet.dart';
import 'fraud_note.dart';
import 'host_security_section.dart';
import 'proxy_sheet.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';
import 'settings_write.dart';

/// Application settings. Every change is saved at once.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  StreamSubscription<ServerStatus>? _statusSub;
  StreamSubscription<HostSecuritySettings>? _securitySub;
  final SettingsLockView _lock = SettingsLockView();
  ServerStatus _status = const ServerStatus.offline();

  /// The user just chose "connect directly when the password is correct": the scam reminder
  /// shows under the row until they choose something else or leave the page.
  bool _acceptNote = false;

  KubeDeskClient get _client => KubeDeskClient.instance;
  SettingsController get _settings => SettingsController.instance;
  MobilePrefs get _prefs => MobilePrefs.instance;

  @override
  void initState() {
    super.initState();
    _status = _client.currentServerStatus;
    _statusSub = _client.serverStatus.listen((s) {
      if (mounted) setState(() => _status = s);
    });
    // Administrator-fixed fields can change while the page is open.
    _securitySub = _client.hostSecurityAccess?.hostSecurityChanges.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_statusSub?.cancel());
    unawaited(_securitySub?.cancel());
    _lock.dispose();
    super.dispose();
  }

  void _update(AppSettings Function(AppSettings s) change) =>
      unawaited(writeSettingsQuietly(context, change));

  Future<void> _changeServer() async {
    final l = context.l10n;
    // The server is behind the settings lock; ask before the panel is shown.
    if (!await ensureUnlocked(context) || !mounted) return;
    final changed = await showKdSheet<bool>(
      context,
      title: l.settingsServerChangeTitle,
      builder: (sheet) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
        child: ServerSetupPanel(
          initialAddress: _settings.value.serverAddress,
          onTrusted: (_) => Navigator.of(sheet).pop(true),
        ),
      ),
    );
    if (changed == true && mounted) showKdToast(context, l.settingsServerChanged);
  }

  Future<void> _pickQuality(QualityPreset current) async {
    final l = context.l10n;
    final picked = await showKdSheet<QualityPreset>(
      context,
      title: l.settingsQuality,
      builder: (sheet) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        children: [
          KdListGroup(
            children: [
              for (final preset in _qualityChoices)
                KdNavRow(
                  title: _qualityLabel(l, preset),
                  trailing: preset == current
                      ? Icon(Icons.check_rounded, color: context.kd.accent)
                      : const SizedBox(width: 24),
                  onTap: () => Navigator.of(sheet).pop(preset),
                ),
            ],
          ),
        ],
      ),
    );
    if (picked != null) _update((s) => s.copyWith(defaultQuality: picked));
  }

  static const _qualityChoices = [
    QualityPreset.auto,
    QualityPreset.speed,
    QualityPreset.balanced,
    QualityPreset.quality,
  ];

  static String _qualityLabel(AppLocalizations l, QualityPreset p) => switch (p.kind) {
    QualityKind.auto => l.settingsQualityAuto,
    QualityKind.speed => l.settingsQualitySpeed,
    QualityKind.balanced => l.settingsQualityBalanced,
    QualityKind.quality => l.settingsQualityQuality,
    QualityKind.custom => l.settingsQualityCustom,
  };

  Future<void> _openFixedPassword() async {
    await showFixedPasswordSheet(context);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdPage(
      title: l.settingsTitle,
      body: ListenableBuilder(
        listenable: Listenable.merge([_settings, _prefs, _lock]),
        builder: (context, _) => LayoutBuilder(
          builder: (context, c) {
            // Keep the content readable in landscape and on tablets.
            final side = c.maxWidth > 640 + 2 * KdTokens.s16
                ? (c.maxWidth - 640) / 2
                : KdTokens.s16;
            return ListView(
              padding: EdgeInsets.fromLTRB(side, KdTokens.s4, side, KdTokens.s32),
              children: _sections(context, _settings.value),
            );
          },
        ),
      ),
    );
  }

  List<Widget> _sections(BuildContext context, AppSettings s) {
    final l = context.l10n;
    final device = _client.localDevice;
    final access = _client.hostSecurityAccess;
    final locked = _lock.hasPin && _lock.locked;
    final lockedBadge = locked ? const LockedBadge() : null;
    const gap = SizedBox(height: KdTokens.s24);
    return [
      SettingsLockBanner(view: _lock),
      SettingsSection(
        title: l.settingsSectionServer,
        footer: l.settingsServerNote,
        trailing: lockedBadge,
        children: [
          _ServerInfoRow(address: s.serverAddress, status: _status),
          KdNavRow(
            icon: Icons.swap_horiz_rounded,
            title: s.serverAddress.isEmpty ? l.settingsServerSetUp : l.settingsServerChange,
            onTap: _changeServer,
          ),
          ProxyRow(proxy: s.proxy),
        ],
      ),
      gap,
      if (accountServiceOrNull() != null) ...[const AccountSettingsSection(), gap],
      SettingsSection(
        title: l.settingsSectionAppearance,
        children: [
          SettingsBlock(
            title: l.settingsTheme,
            hint: l.settingsThemeHint,
            child: SettingsChoice<ThemeSetting>(
              key: const ValueKey('settings-theme'),
              semanticLabel: l.settingsTheme,
              value: s.theme,
              onChanged: (v) => _update((s) => s.copyWith(theme: v)),
              options: [
                SettingsChoiceOption(ThemeSetting.system, l.settingsThemeSystem),
                SettingsChoiceOption(ThemeSetting.light, l.settingsThemeLight),
                SettingsChoiceOption(ThemeSetting.dark, l.settingsThemeDark),
              ],
            ),
          ),
          SettingsBlock(
            title: l.settingsLanguage,
            hint: l.settingsLanguageHint,
            child: SettingsChoice<LanguageSetting>(
              key: const ValueKey('settings-language'),
              semanticLabel: l.settingsLanguage,
              value: s.language,
              onChanged: (v) => _update((s) => s.copyWith(language: v)),
              options: [
                SettingsChoiceOption(LanguageSetting.system, l.settingsLanguageSystem),
                SettingsChoiceOption(LanguageSetting.zh, l.settingsLanguageZh),
                SettingsChoiceOption(LanguageSetting.en, l.settingsLanguageEn),
              ],
            ),
          ),
        ],
      ),
      gap,
      SettingsSection(
        title: l.settingsSectionTouch,
        children: [
          _TouchModeBlock(prefs: _prefs),
          _PointerSpeedBlock(prefs: _prefs),
          SettingsSwitchRow(
            switchKey: const ValueKey('settings-natural-scroll'),
            title: l.settingsNaturalScroll,
            subtitle: l.settingsNaturalScrollHint,
            value: _prefs.naturalScroll,
            onChanged: (v) => unawaited(_prefs.setNaturalScroll(v)),
          ),
          SettingsSwitchRow(
            switchKey: const ValueKey('settings-haptics'),
            title: l.settingsHaptics,
            subtitle: l.settingsHapticsHint,
            value: _prefs.haptics,
            onChanged: (v) => unawaited(_prefs.setHaptics(v)),
          ),
        ],
      ),
      gap,
      SettingsSection(
        title: l.settingsSectionConnection,
        children: [
          KdNavRow(
            key: const ValueKey('settings-quality'),
            title: l.settingsQuality,
            subtitle: l.settingsQualityHint,
            trailing: SettingsValueChevron(_qualityLabel(l, s.defaultQuality)),
            onTap: () => _pickQuality(s.defaultQuality),
          ),
          SettingsBlock(
            title: l.settingsKeyboard,
            hint: l.settingsKeyboardHint,
            child: SettingsChoice<KeyboardMode>(
              key: const ValueKey('settings-keyboard'),
              semanticLabel: l.settingsKeyboard,
              value: s.keyboardMode,
              onChanged: (v) => _update((s) => s.copyWith(keyboardMode: v)),
              options: [
                SettingsChoiceOption(KeyboardMode.mapped, l.settingsKeyboardMapped),
                SettingsChoiceOption(KeyboardMode.translate, l.settingsKeyboardTranslate),
              ],
            ),
          ),
          ...displayPreferenceRows(context, s),
        ],
      ),
      if (device.platform == DevicePlatform.android) ...[
        gap,
        _hostSection(context, s, lockedBadge),
        if (access != null) ...[gap, HostSecuritySection(access: access, view: _lock)],
      ],
      if (access != null) ...[gap, SettingsLockSection(view: _lock)],
      gap,
      SettingsSection(
        title: l.settingsSectionAbout,
        children: [
          AboutGroup(
            device: device,
            nameLocked: locked,
            onRename: _canRename ? () => unawaited(_rename()) : null,
          ),
        ],
      ),
    ];
  }

  /// Renaming needs the connect-target interface; clients without it keep the
  /// name read-only.
  bool get _canRename => _client is ConnectTargets;

  Future<void> _rename() async {
    await showDeviceNameSheet(context);
    if (mounted) setState(() {});
  }

  Widget _hostSection(BuildContext context, AppSettings s, Widget? lockedBadge) {
    final l = context.l10n;
    final hasFixed = _client.hasFixedPassword;
    return SettingsSection(
      title: l.settingsSectionHost,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?lockedBadge,
          if (lockedBadge != null) const SizedBox(width: KdTokens.s8),
          KdStatusPill(label: l.settingsExperimental, tone: KdTone.warning, dot: false),
        ],
      ),
      children: [
        KdNavRow(
          key: const ValueKey('settings-host-entry'),
          icon: Icons.phone_android_rounded,
          title: l.settingsHostEntry,
          subtitle: l.settingsHostEntryHint,
          onTap: () => AppRoutes.openHostEntry(context),
        ),
        AcceptModeRow(
          key: const ValueKey('settings-accept-mode'),
          mode: s.approvalMode,
          managed: acceptModeManaged(),
          onPicked: (m) => setState(() => _acceptNote = m == ApprovalMode.passwordDirect),
        ),
        if (_acceptNote && s.approvalMode == ApprovalMode.passwordDirect)
          Padding(
            padding: const EdgeInsets.all(KdTokens.s12),
            child: FraudNote(
              key: const ValueKey('settings-fraud-note-accept'),
              message: l.settingsFraudNoteAccept,
            ),
          ),
        SettingsBlock(
          title: l.settingsOtpLength,
          hint: l.settingsOtpLengthHint,
          child: SettingsChoice<int>(
            key: const ValueKey('settings-otp-length'),
            semanticLabel: l.settingsOtpLength,
            value: s.otpLength,
            onChanged: (v) => _update((s) => s.copyWith(otpLength: v)),
            options: const [
              SettingsChoiceOption(6, '6'),
              SettingsChoiceOption(8, '8'),
              SettingsChoiceOption(10, '10'),
            ],
          ),
        ),
        KdNavRow(
          key: const ValueKey('settings-fixed-password'),
          icon: Icons.password_rounded,
          title: l.settingsFixedPassword,
          subtitle: l.settingsFixedPasswordHint,
          trailing: KdStatusPill(
            label: hasFixed ? l.settingsFixedPasswordIsSet : l.settingsFixedPasswordNotSet,
            tone: hasFixed ? KdTone.success : KdTone.neutral,
          ),
          onTap: _openFixedPassword,
        ),
      ],
    );
  }
}

class _ServerInfoRow extends StatelessWidget {
  const _ServerInfoRow({required this.address, required this.status});

  final String address;
  final ServerStatus status;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final configured = address.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: t.accentSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
            ),
            child: Icon(Icons.dns_outlined, size: 20, color: t.accent),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.settingsServerAddress,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
                const SizedBox(height: 2),
                Text(
                  configured ? address : l.settingsServerNotConfigured,
                  style: text.bodyLarge!.copyWith(
                    fontWeight: FontWeight.w600,
                    color: configured ? t.textPrimary : t.textSecondary,
                  ),
                ),
                if (configured) ...[
                  const SizedBox(height: KdTokens.s8),
                  _statusPill(l),
                  if (status.kind == ServerStatusKind.error) ...[
                    const SizedBox(height: KdTokens.s8),
                    ServerErrorDetail(status: status),
                  ],
                  // Not connected, and no attempt running right now: try at once.
                  if (!status.isOnline &&
                      !(status.kind == ServerStatusKind.connecting && status.retryAt == null))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const ValueKey('settings-server-reconnect'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
                          minimumSize: const Size(kdMinTouchTarget, kdMinTouchTarget),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => unawaited(requestServerReconnect()),
                        child: Text(l.settingsServerReconnect),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(AppLocalizations l) => switch (status.kind) {
    ServerStatusKind.online => KdStatusPill(label: l.settingsServerOnline, tone: KdTone.success),
    ServerStatusKind.connecting => KdStatusPill(
      label: l.settingsServerConnecting,
      tone: KdTone.warning,
      pulse: true,
    ),
    ServerStatusKind.offline => KdStatusPill(label: l.settingsServerOffline),
    ServerStatusKind.error => KdStatusPill(label: l.settingsServerError, tone: KdTone.danger),
  };
}

class _TouchModeBlock extends StatelessWidget {
  const _TouchModeBlock({required this.prefs});

  final MobilePrefs prefs;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsBlock(
      title: l.settingsTouchMode,
      child: TouchModeChoices(
        key: const ValueKey('settings-touch-mode'),
        value: prefs.touchMode,
        onChanged: (v) => unawaited(prefs.setTouchMode(v)),
      ),
    );
  }
}

class _PointerSpeedBlock extends StatelessWidget {
  const _PointerSpeedBlock({required this.prefs});

  final MobilePrefs prefs;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final speed = prefs.pointerSpeed;
    final isDefault = (speed - 1.0).abs() < 0.001;
    return SettingsBlock(
      title: l.settingsPointerSpeed,
      hint: l.settingsPointerSpeedHint,
      trailing: Text(
        l.settingsPointerSpeedValue(speed.toStringAsFixed(1)),
        key: const ValueKey('settings-pointer-speed-value'),
        style: Theme.of(context).textTheme.labelLarge!.copyWith(
          color: t.accent,
          fontFeatures: KdTheme.tabularFigures,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Slider(
              key: const ValueKey('settings-pointer-speed'),
              value: speed,
              min: MobilePrefs.minSpeed,
              max: MobilePrefs.maxSpeed,
              divisions: 20,
              label: speed.toStringAsFixed(1),
              onChanged: (v) => unawaited(prefs.setPointerSpeed(v)),
            ),
          ),
          TextButton(
            key: const ValueKey('settings-pointer-speed-reset'),
            onPressed: isDefault ? null : () => unawaited(prefs.setPointerSpeed(1.0)),
            child: Text(l.settingsPointerSpeedReset),
          ),
        ],
      ),
    );
  }
}
