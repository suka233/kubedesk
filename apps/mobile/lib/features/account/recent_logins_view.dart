import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'account_support.dart';

/// How many sign-ins are asked for.
const int kRecentLoginsLimit = 20;

/// The latest sign-ins to the signed-in account, newest first: when, how, from where and how
/// each one ended. Loads them itself, and offers a retry when that fails. It is a plain column,
/// so the caller decides how it scrolls.
class RecentLoginsView extends StatefulWidget {
  const RecentLoginsView({super.key});

  @override
  State<RecentLoginsView> createState() => _RecentLoginsViewState();
}

class _RecentLoginsViewState extends State<RecentLoginsView> {
  late Future<List<AccountLoginRecord>> _records = _load();

  Future<List<AccountLoginRecord>> _load() {
    final account = accountServiceOrNull();
    if (account == null) return Future.value(const []);
    return account.recentLogins(limit: kRecentLoginsLimit);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FutureBuilder<List<AccountLoginRecord>>(
      future: _records,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: KdTokens.s32),
            child: Center(
              key: ValueKey('recent-logins-loading'),
              child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
            ),
          );
        }
        if (snapshot.hasError) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
            child: KdBanner(
              key: const ValueKey('recent-logins-error'),
              tone: KdTone.danger,
              title: l.recentLoginsFailed,
              actions: [
                OutlinedButton(
                  key: const ValueKey('recent-logins-retry'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(64, KdTokens.compactControlHeight),
                  ),
                  onPressed: () => setState(() {
                    _records = _load();
                  }),
                  child: Text(l.actionRetry),
                ),
              ],
            ),
          );
        }
        final records = snapshot.data!;
        if (records.isEmpty) {
          return KdEmptyState(
            key: const ValueKey('recent-logins-empty'),
            icon: Icons.history_rounded,
            title: l.recentLoginsEmpty,
          );
        }
        return Column(
          key: const ValueKey('recent-logins-list'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < records.length; i++) ...[
              if (i > 0) Divider(height: 1, color: context.kd.outline),
              LoginRecordTile(record: records[i]),
            ],
          ],
        );
      },
    );
  }
}

final DateFormat _when = DateFormat('yyyy-MM-dd HH:mm');

/// One sign-in: the result in words with its icon, when it happened, and below it the method,
/// the client and the address.
class LoginRecordTile extends StatelessWidget {
  const LoginRecordTile({super.key, required this.record});

  final AccountLoginRecord record;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final style = loginResultStyle(record.result);
    final client = loginClientLabel(record.userAgent);
    final details = [
      loginMethodLabel(l, record.method),
      client.isEmpty ? l.recentLoginsUnknownDevice : client,
      (record.ip ?? '').isEmpty ? l.recentLoginsIpUnknown : record.ip!,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: style.tone.background(t),
              borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
            ),
            child: Icon(style.icon, size: 20, color: style.tone.foreground(t)),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(
                      child: Text(
                        loginResultLabel(l, record.result),
                        style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    Text(
                      _when.format(record.at.toLocal()),
                      style: text.bodySmall!.copyWith(
                        color: t.textTertiary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  details,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
