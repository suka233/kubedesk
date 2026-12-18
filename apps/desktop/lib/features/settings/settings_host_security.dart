import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_navigation.dart' show SettingsItem;
import '../home/home_styles.dart';
import '../home/host_support.dart' show isLinuxDesktop;
import '../nearby/virtual_display_driver_texts.dart' show currentVirtualDisplayDriver;
import 'settings_anchor.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_virtual_display_driver.dart';
import 'settings_widgets.dart';

/// Most entries the allowlist takes.
const int kMaxAllowlistEntries = 256;

/// The smaller of the non-zero idle limits; 0 when neither is set.
int effectiveIdleMinutes(int local, int server) {
  if (local == 0) return server;
  if (server == 0) return local;
  return local < server ? local : server;
}

/// Whether [value] is an IPv4 or IPv6 address with an optional prefix length.
bool isValidAllowlistEntry(String value) {
  try {
    final parts = value.split('/');
    if (parts.length > 2 || parts[0].isEmpty) return false;
    final v6 = parts[0].contains(':');
    if (v6) {
      Uri.parseIPv6Address(parts[0]);
    } else {
      Uri.parseIPv4Address(parts[0]);
    }
    if (parts.length == 1) return true;
    if (!RegExp(r'^\d{1,3}$').hasMatch(parts[1])) return false;
    return int.parse(parts[1]) <= (v6 ? 128 : 32);
  } on FormatException {
    return false;
  }
}

/// Text for a failed host-security write; names the field when the core did.
String hostSecurityErrorText(AppLocalizations l, KdError error) {
  if (error.code == KdErrorCode.invalidArgument) {
    final field = error.message;
    if (field.contains('idleDisconnectMinutes')) return l.settingsHostSecErrIdle;
    if (field.contains('ipAllowlist')) return l.settingsHostSecErrAllowlist;
    if (field.contains('recordingDirectory')) return l.settingsHostSecErrDirectory;
  }
  return settingsErrorText(l, error);
}

/// "Protection while controlled": limits and side effects of incoming sessions.
/// Renders nothing when the client has no host security controls.
class HostSecuritySection extends StatefulWidget {
  const HostSecuritySection({super.key});

  @override
  State<HostSecuritySection> createState() => _HostSecuritySectionState();
}

class _HostSecuritySectionState extends State<HostSecuritySection> {
  HostSecurityAccess? get _access => KubeDeskClient.instance.hostSecurityAccess;

  /// Writes the change through the core. Returns an error text, or null on success.
  Future<String?> _apply(HostSecuritySettings Function(HostSecuritySettings s) change) async {
    final access = _access!;
    final l = context.l10n;
    try {
      final done = await runUnlocked(
        context,
        () => access.setHostSecurity(change(access.hostSecurity)),
      );
      return done ? null : '';
    } on Object catch (error) {
      final message = error is KdError
          ? hostSecurityErrorText(l, error)
          : settingsErrorText(l, error);
      if (mounted) showKdToast(context, message, tone: KdTone.danger);
      return message;
    }
  }

  @override
  Widget build(BuildContext context) {
    final access = _access;
    if (access == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: KdTokens.s24),
      child: StreamBuilder<HostSecuritySettings>(
        initialData: access.hostSecurity,
        stream: access.hostSecurityChanges,
        builder: (context, snapshot) {
          final s = snapshot.data ?? access.hostSecurity;
          final l = context.l10n;
          // A Linux desktop cannot keep the computer awake or share its camera.
          final linux = isLinuxDesktop(KubeDeskClient.instance);
          return SettingsSection(
            title: l.settingsHostSecTitle,
            trailing: const ProtectedMark(),
            children: [
              _SwitchTile(
                switchKey: const ValueKey('settings-fraud-warnings'),
                title: l.settingsFraudTitle,
                hint: l.settingsFraudHint,
                value: s.fraudWarnings,
                managed: s.managed.contains('fraudWarnings'),
                managedLabel: l.settingsFraudManaged,
                managedKey: const ValueKey('settings-fraud-managed'),
                onChanged: (v) => _apply((s) => s.copyWith(fraudWarnings: v)),
              ),
              _IdleTile(settings: s, apply: _apply),
              _AllowlistTile(settings: s, apply: _apply),
              _SwitchTile(
                switchKey: const ValueKey('settings-host-lock-on-end'),
                title: l.settingsHostSecLockTitle,
                hint: l.settingsHostSecLockHint,
                value: s.lockOnSessionEnd,
                managed: s.managed.contains('lockOnSessionEnd'),
                onChanged: (v) => _apply((s) => s.copyWith(lockOnSessionEnd: v)),
              ),
              if (!linux)
                _SwitchTile(
                  switchKey: const ValueKey('settings-keep-awake'),
                  title: l.settingsHostSecAwakeTitle,
                  hint: l.settingsHostSecAwakeHint,
                  value: s.keepAwake,
                  managed: s.managed.contains('keepAwake'),
                  onChanged: (v) => _apply((s) => s.copyWith(keepAwake: v)),
                ),
              _SwitchTile(
                switchKey: const ValueKey('settings-auto-record'),
                title: l.settingsHostSecRecordTitle,
                hint: l.settingsHostSecRecordHint,
                value: s.autoRecord,
                managed: s.managed.contains('autoRecord'),
                onChanged: (v) => _apply((s) => s.copyWith(autoRecord: v)),
              ),
              if (s.autoRecord || s.recordingDirectory.isNotEmpty)
                _DirectoryTile(settings: s, apply: _apply),
              if (!linux)
                _SwitchTile(
                  switchKey: const ValueKey('settings-unattended-camera'),
                  title: l.settingsHostSecCameraTitle,
                  hint: l.settingsHostSecCameraHint,
                  value: s.allowUnattendedCamera,
                  managed: s.managed.contains('allowUnattendedCamera'),
                  onChanged: (v) => _apply((s) => s.copyWith(allowUnattendedCamera: v)),
                ),
              // The virtual phone workspace and its recovery control are macOS features.
              if (defaultTargetPlatform == TargetPlatform.macOS)
                _SwitchTile(
                  switchKey: const ValueKey('settings-workspace-virtual-display'),
                  title: l.settingsHostSecVirtualTitle,
                  hint: l.settingsHostSecVirtualHint,
                  value: s.workspaceVirtualDisplay,
                  managed: s.managed.contains('workspaceVirtualDisplay'),
                  onChanged: (v) => _apply((s) => s.copyWith(workspaceVirtualDisplay: v)),
                ),
              // Virtual displays for controllers (adding one, matching the screen to a window) and
              // for second screens are one switch, where there is a way to make them.
              if (defaultTargetPlatform == TargetPlatform.macOS ||
                  defaultTargetPlatform == TargetPlatform.windows)
                SettingsAnchor(
                  item: SettingsItem.remoteVirtualDisplays,
                  child: _SwitchTile(
                    switchKey: const ValueKey('settings-remote-virtual-displays'),
                    title: defaultTargetPlatform == TargetPlatform.windows
                        ? l.settingsHostSecRemoteVirtualTitleWindows
                        : l.settingsHostSecRemoteVirtualTitle,
                    hint: defaultTargetPlatform == TargetPlatform.windows
                        ? l.settingsHostSecRemoteVirtualHintWindows
                        : l.settingsHostSecRemoteVirtualHint,
                    value: s.allowRemoteVirtualDisplays,
                    managed: s.managed.contains('allowRemoteVirtualDisplays'),
                    onChanged: (v) => _apply((s) => s.copyWith(allowRemoteVirtualDisplays: v)),
                  ),
                ),
              // The driver those virtual displays are made with is added by the person, here.
              if (defaultTargetPlatform == TargetPlatform.windows)
                if (currentVirtualDisplayDriver() case final driver?)
                  VirtualDisplayDriverTile(driver: driver),
              if (defaultTargetPlatform == TargetPlatform.macOS) const _MatchRestoreTile(),
            ],
          );
        },
      ),
    );
  }
}

typedef _Apply = Future<String?> Function(HostSecuritySettings Function(HostSecuritySettings s));

/// What the person at the Mac can do while a controller has the screen match its
/// window: a fixed shortcut, and the button on the real screen. Nothing to
/// change here, so the row only tells.
class _MatchRestoreTile extends StatelessWidget {
  const _MatchRestoreTile();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingTile(
      key: const ValueKey('settings-match-restore-shortcut'),
      title: l.settingsHostSecMatchRestoreTitle,
      hint: l.settingsHostSecMatchRestoreHint(macosMatchWindowRestoreShortcut),
      child: const KdKeyCap(macosMatchWindowRestoreShortcut),
    );
  }
}

/// A pill that says an administrator fixed this field ([label] says what they did, when it is
/// more than "set it").
class ManagedPill extends StatelessWidget {
  const ManagedPill({super.key, this.label});

  final String? label;

  @override
  Widget build(BuildContext context) => KdStatusPill(
    label: label ?? context.l10n.settingsHostSecManaged,
    icon: Icons.admin_panel_settings_outlined,
  );
}

class _SwitchTile extends StatelessWidget {
  const _SwitchTile({
    required this.switchKey,
    required this.title,
    required this.hint,
    required this.value,
    required this.managed,
    required this.onChanged,
    this.managedLabel,
    this.managedKey,
  });

  final Key switchKey;
  final String title;
  final String hint;
  final bool value;
  final bool managed;

  /// What the pill says when [managed]; "Set by your administrator" when null.
  final String? managedLabel;
  final Key? managedKey;
  final Future<String?> Function(bool value) onChanged;

  @override
  Widget build(BuildContext context) => SettingTile(
    title: title,
    hint: hint,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (managed) ...[
          ManagedPill(key: managedKey, label: managedLabel),
          const SizedBox(width: KdTokens.s12),
        ],
        Switch(
          key: switchKey,
          value: value,
          onChanged: managed ? null : (v) => unawaited(onChanged(v)),
        ),
      ],
    ),
  );
}

/// A text field that saves when Enter is pressed or focus leaves it. [onCommit]
/// returns an error text to keep the typed value and explain, or null.
class _CommitField extends StatefulWidget {
  const _CommitField({
    super.key,
    required this.value,
    required this.onCommit,
    required this.enabled,
    this.width,
    this.keyboardType,
    this.formatters,
    this.hint,
    this.suffix,
    this.mono = false,
  });

  final String value;
  final Future<String?> Function(String text) onCommit;
  final bool enabled;
  final double? width;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? formatters;
  final String? hint;
  final String? suffix;
  final bool mono;

  @override
  State<_CommitField> createState() => _CommitFieldState();
}

class _CommitFieldState extends State<_CommitField> {
  late final TextEditingController _controller = TextEditingController(text: widget.value);
  final FocusNode _focus = FocusNode();
  String? _error;
  bool _committing = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) unawaited(_commit());
    });
  }

  @override
  void didUpdateWidget(_CommitField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && !_focus.hasFocus && _controller.text != widget.value) {
      _controller.text = widget.value;
      _error = null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _commit() async {
    final text = _controller.text.trim();
    if (_committing || text == widget.value) return;
    _committing = true;
    final error = await widget.onCommit(text);
    _committing = false;
    if (!mounted) return;
    setState(() => _error = (error == null || error.isEmpty) ? null : error);
    if (error != null && error.isEmpty) _controller.text = widget.value;
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: _controller,
      focusNode: _focus,
      enabled: widget.enabled,
      keyboardType: widget.keyboardType,
      inputFormatters: widget.formatters,
      enableSuggestions: false,
      autocorrect: false,
      style: widget.mono ? monoStyle(context, size: 13.5, weight: FontWeight.w400) : null,
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => unawaited(_commit()),
      decoration: InputDecoration(
        isDense: true,
        hintText: widget.hint,
        suffixText: widget.suffix,
        errorText: _error,
        errorMaxLines: 3,
      ),
    );
    return widget.width == null ? field : SizedBox(width: widget.width, child: field);
  }
}

class _IdleTile extends StatelessWidget {
  const _IdleTile({required this.settings, required this.apply});

  final HostSecuritySettings settings;
  final _Apply apply;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final local = settings.idleDisconnectMinutes;
    final server = settings.serverIdleDisconnectMinutes;
    final effective = effectiveIdleMinutes(local, server);
    final managed = settings.managed.contains('idleDisconnectMinutes');
    final note = effective == 0
        ? l.settingsHostSecIdleNone
        : server == 0
        ? l.settingsHostSecIdleLocalOnly(effective)
        : local == 0
        ? l.settingsHostSecIdleServerOnly(effective)
        : l.settingsHostSecIdleBoth(server, local, effective);
    return SettingTile(
      title: l.settingsHostSecIdleTitle,
      hint: l.settingsHostSecIdleHint,
      block: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: KdTokens.s12,
            runSpacing: KdTokens.s8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _CommitField(
                key: const ValueKey('settings-idle-minutes'),
                width: 150,
                value: '$local',
                enabled: !managed,
                keyboardType: TextInputType.number,
                formatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                suffix: l.settingsHostSecMinutes,
                onCommit: (text) async {
                  final minutes = int.tryParse(text);
                  if (minutes == null || minutes > 1440) return l.settingsHostSecErrIdle;
                  return apply((s) => s.copyWith(idleDisconnectMinutes: minutes));
                },
              ),
              if (managed) const ManagedPill(),
            ],
          ),
          const SizedBox(height: KdTokens.s8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  effective == 0 ? Icons.timer_off_outlined : Icons.timer_outlined,
                  size: 15,
                  color: effective == 0 ? t.textTertiary : t.accent,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  note,
                  key: const ValueKey('settings-idle-effective'),
                  style: Theme.of(context).textTheme.bodySmall!.copyWith(
                    color: effective == 0 ? t.textTertiary : t.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AllowlistTile extends StatefulWidget {
  const _AllowlistTile({required this.settings, required this.apply});

  final HostSecuritySettings settings;
  final _Apply apply;

  @override
  State<_AllowlistTile> createState() => _AllowlistTileState();
}

class _AllowlistTileState extends State<_AllowlistTile> {
  final TextEditingController _input = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  List<String> get _entries => widget.settings.ipAllowlist;

  Future<void> _add() async {
    if (_busy) return;
    final l = context.l10n;
    final value = _input.text.trim();
    if (value.isEmpty) return;
    if (!isValidAllowlistEntry(value)) {
      setState(() => _error = l.settingsHostSecAllowlistInvalid);
      return;
    }
    if (_entries.contains(value)) {
      setState(() => _error = l.settingsHostSecAllowlistDuplicate);
      return;
    }
    if (_entries.length >= kMaxAllowlistEntries) {
      setState(() => _error = l.settingsHostSecAllowlistFull(kMaxAllowlistEntries));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.apply((s) => s.copyWith(ipAllowlist: [...s.ipAllowlist, value]));
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (error == null) _input.clear();
    });
  }

  Future<void> _remove(String entry) =>
      widget.apply((s) => s.copyWith(ipAllowlist: [...s.ipAllowlist.where((e) => e != entry)]));

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final managed = widget.settings.managed.contains('ipAllowlist');
    final entries = _entries;
    return SettingTile(
      title: l.settingsHostSecAllowlistTitle,
      hint: l.settingsHostSecAllowlistHint,
      block: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (managed) ...[
            const Align(alignment: Alignment.centerLeft, child: ManagedPill()),
            const SizedBox(height: KdTokens.s8),
          ],
          if (entries.isNotEmpty)
            Container(
              key: const ValueKey('settings-allowlist-entries'),
              constraints: const BoxConstraints(maxHeight: 220),
              margin: const EdgeInsets.only(bottom: KdTokens.s12),
              decoration: BoxDecoration(
                color: t.surfaceSunken,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                border: Border.all(color: t.outline),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => Divider(height: 1, color: t.outline),
                  itemBuilder: (context, i) => Padding(
                    padding: const EdgeInsets.only(left: KdTokens.s12, right: KdTokens.s4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            entries[i],
                            overflow: TextOverflow.ellipsis,
                            style: monoStyle(context, size: 13, weight: FontWeight.w400),
                          ),
                        ),
                        if (managed)
                          const SizedBox(height: 34)
                        else
                          KdIconButton(
                            icon: Icons.close_rounded,
                            tooltip: l.settingsHostSecAllowlistRemove(entries[i]),
                            size: 34,
                            iconSize: 17,
                            onPressed: () => unawaited(_remove(entries[i])),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (!managed)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('settings-allowlist-input'),
                    controller: _input,
                    enabled: !_busy,
                    enableSuggestions: false,
                    autocorrect: false,
                    style: monoStyle(context, size: 13.5, weight: FontWeight.w400),
                    textInputAction: TextInputAction.done,
                    onChanged: (_) {
                      if (_error != null) setState(() => _error = null);
                    },
                    onSubmitted: (_) => unawaited(_add()),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '192.0.2.10  /  192.0.2.0/24  /  2001:db8::/32',
                      errorText: _error,
                      errorMaxLines: 3,
                    ),
                  ),
                ),
                const SizedBox(width: KdTokens.s8),
                OutlinedButton(
                  key: const ValueKey('settings-allowlist-add'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(64, 42),
                    foregroundColor: t.textPrimary,
                  ),
                  onPressed: _busy ? null : () => unawaited(_add()),
                  child: Text(l.settingsHostSecAllowlistAdd),
                ),
              ],
            ),
          const SizedBox(height: KdTokens.s12),
          if (entries.isEmpty)
            Row(
              key: const ValueKey('settings-allowlist-note'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.info_outline_rounded, size: 15, color: t.warning),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l.settingsHostSecAllowlistProxyWarning,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ),
              ],
            )
          else
            KdBanner(
              key: const ValueKey('settings-allowlist-warning'),
              tone: KdTone.warning,
              title: l.settingsHostSecAllowlistOnTitle,
              message: l.settingsHostSecAllowlistProxyWarning,
            ),
        ],
      ),
    );
  }
}

class _DirectoryTile extends StatelessWidget {
  const _DirectoryTile({required this.settings, required this.apply});

  final HostSecuritySettings settings;
  final _Apply apply;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final managed = settings.managed.contains('recordingDirectory');
    return SettingTile(
      title: l.settingsHostSecDirTitle,
      hint: l.settingsHostSecDirHint,
      block: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _CommitField(
              key: const ValueKey('settings-record-dir'),
              value: settings.recordingDirectory,
              enabled: !managed,
              mono: true,
              hint: l.settingsHostSecDirDefault,
              onCommit: (text) => apply((s) => s.copyWith(recordingDirectory: text)),
            ),
          ),
          if (managed) ...[const SizedBox(width: KdTokens.s12), const ManagedPill()],
          if (!managed && settings.recordingDirectory.isNotEmpty) ...[
            const SizedBox(width: KdTokens.s8),
            TextButton(
              key: const ValueKey('settings-record-dir-reset'),
              onPressed: () => unawaited(apply((s) => s.copyWith(recordingDirectory: ''))),
              child: Text(l.settingsHostSecDirReset),
            ),
          ],
        ],
      ),
    );
  }
}
