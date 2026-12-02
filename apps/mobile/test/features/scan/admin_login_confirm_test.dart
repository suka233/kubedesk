import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/account_support.dart';
import 'package:kubedesk_mobile/features/scan/admin_block.dart';
import 'package:kubedesk_mobile/features/scan/admin_login_confirm.dart';
import 'package:kubedesk_mobile/features/scan/scan_page.dart';

import '../../support/harness.dart';
import 'scan_support.dart';

const _blockAction = ValueKey('admin-block-action');
const _agent = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/126.0';

QrWebLogin adminLogin({
  Duration validFor = const Duration(minutes: 2),
  String? ip = '203.0.113.7',
  String? agent = _agent,
}) => QrWebLogin(
  requestId: 'admin-1',
  serverAddress: 'https://rd.example.com',
  clientLabel: 'Web browser',
  expiresAt: DateTime(2026, 1, 1, 12).add(validFor),
  isAdmin: true,
  clientIp: ip,
  userAgent: agent,
);

/// The sheet has a ticking countdown, so these pumps never settle.
Future<MockKubeDeskClient> pumpSheet(
  WidgetTester tester,
  QrWebLogin login, {
  String? account = MockAccounts.admin,
  LanguageSetting language = LanguageSetting.en,
  MockKubeDeskClient Function(MockOptions options)? createClient,
  Size size = kPhone,
  double textScale = 1,
  bool twoStepOn = false,
}) async {
  final client = await pumpMobileApp(
    tester,
    Scaffold(
      body: AdminLoginConfirmSheet(login: login, now: () => DateTime(2026, 1, 1, 12)),
    ),
    settings: AppSettings(serverAddress: kTestServer, language: language),
    account: account,
    createClient: createClient,
    size: size,
    textScale: textScale,
    settle: false,
  );
  if (twoStepOn) await turnOnTwoStepKeepingSession(client);
  await tester.pump();
  return client;
}

Finder approveButton() => find.widgetWithText(FilledButton, 'Approve');

class _UntrustedAtApproval extends MockKubeDeskClient {
  _UntrustedAtApproval(MockOptions options) : super(options: options);

  @override
  Future<void> approveWebLogin(String requestId) async =>
      throw const KdError(KdErrorCode.qrApproverUntrusted, 'untrusted');
}

/// A server that does not let an administrator start two-step setup from this session.
class _SetupRefused extends MockKubeDeskClient {
  _SetupRefused(MockOptions options) : super(options: options);

  @override
  Future<AccountTotpSetup> totpSetup() async =>
      throw const KdError(AccountErrorCode.twoStepSetupUntrusted, 'not allowed from here');
}

/// A server that refuses an account as an approver already when the code is read.
class _RefusedAtResolve extends MockKubeDeskClient {
  _RefusedAtResolve(MockOptions options) : super(options: options);

  @override
  Future<QrAction> resolveQr(String payload) async =>
      throw const KdError(KdErrorCode.qrApproverUntrusted, 'untrusted');
}

/// Fills the open sign-in sheet with the mock password and then the verification code.
Future<void> _signInWithCode(WidgetTester tester) async {
  await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
  await settle(tester);
  await tester.enterText(find.byKey(const ValueKey('sign-in-code')), MockAccounts.totpCode);
  await settle(tester);
}

class _FailingApproval extends MockKubeDeskClient {
  _FailingApproval(MockOptions options, this.error) : super(options: options);

  final KdError error;

  @override
  Future<void> approveWebLogin(String requestId) async => throw error;
}

void main() {
  group('administrator code', () {
    testWidgets('warns that approving hands over the whole server, and says who is asking', (
      tester,
    ) async {
      await pumpSheet(tester, adminLogin());

      expect(
        find.text('If you approve, this browser can manage the whole server for 30 minutes.'),
        findsOneWidget,
      );
      expect(find.textContaining('Approve only if you started this sign-in'), findsOneWidget);
      expect(find.text('203.0.113.7'), findsOneWidget);
      expect(find.text('IP address'), findsOneWidget);
      expect(find.text(_agent), findsOneWidget);
      expect(find.text('Browser'), findsOneWidget);
      expect(find.text('https://rd.example.com'), findsOneWidget);
      expect(find.text('Root Admin'), findsOneWidget);
      expect(find.text('Expires in 2:00'), findsOneWidget);
      expect(approveButton(), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);
    });

    testWidgets('says out loud what the server did not tell', (tester) async {
      await pumpSheet(tester, adminLogin(ip: null, agent: ''));

      expect(find.text('Not provided'), findsNWidgets(2));
      expect(find.text('IP address'), findsOneWidget);
      expect(find.text('Browser'), findsOneWidget);
    });

    testWidgets('counts down and disables approval at the end', (tester) async {
      var now = DateTime(2026, 1, 1, 12);
      await pumpMobileApp(
        tester,
        Scaffold(
          body: AdminLoginConfirmSheet(
            login: adminLogin(validFor: const Duration(seconds: 2)),
            now: () => now,
          ),
        ),
        account: MockAccounts.admin,
        settle: false,
      );
      await tester.pump();
      expect(find.text('Expires in 0:02'), findsOneWidget);

      now = now.add(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));

      expect(find.textContaining('Expires in'), findsNothing);
      expect(find.textContaining('has expired'), findsOneWidget);
      expect(tester.widget<FilledButton>(approveButton()).onPressed, isNull);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('one tap is not enough: approval waits for a second confirmation', (tester) async {
      final client = await pumpSheet(tester, adminLogin());

      await tester.tap(approveButton());
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.text('Approve admin sign-in?'), findsOneWidget);
      expect(
        find.text(
          'The browser at 203.0.113.7 will be able to manage the whole server for 30 minutes.',
        ),
        findsOneWidget,
      );
      expect(client.approvedWebLogins, isEmpty);

      // Backing out of the question approves nothing, and the sheet is still there.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.text('Approve admin sign-in?'), findsNothing);
      expect(client.approvedWebLogins, isEmpty);
      expect(approveButton(), findsOneWidget);

      await tester.tap(approveButton());
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Approve')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(client.approvedWebLogins, ['admin-1']);
      expect(find.text('Admin sign-in approved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('a code without an address still asks the second question', (tester) async {
      await pumpSheet(tester, adminLogin(ip: null));

      await tester.tap(approveButton());
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(
        find.text('This browser will be able to manage the whole server for 30 minutes.'),
        findsOneWidget,
      );
    });

    testWidgets('reject tells the server and needs no second question', (tester) async {
      final client = await pumpSheet(tester, adminLogin());

      await tester.tap(find.text('Reject'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(client.rejectedWebLogins, ['admin-1']);
      expect(client.approvedWebLogins, isEmpty);
    });

    testWidgets('a network error can be retried', (tester) async {
      await pumpSheet(
        tester,
        adminLogin(),
        createClient: (o) => _FailingApproval(o, const KdError(KdErrorCode.network)),
      );

      await tester.tap(approveButton());
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Approve')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Sign-in did not go through'), findsOneWidget);
      expect(find.textContaining('Network problem'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('the buttons stay reachable on a short screen with large text', (tester) async {
      await pumpSheet(tester, adminLogin(), size: kPhoneLandscape, textScale: 1.3);

      expect(tester.getBottomLeft(find.text('Reject')).dy, lessThanOrEqualTo(390));
      expect(tester.takeException(), isNull);
    });

    testWidgets('speaks Chinese', (tester) async {
      await pumpSheet(tester, adminLogin(), language: LanguageSetting.zh);

      expect(find.text('批准后，这个浏览器可以管理整个服务端（30 分钟）'), findsOneWidget);
      expect(find.text('IP 地址'), findsOneWidget);
      expect(find.text('批准'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '批准'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.text('确认批准管理登录？'), findsOneWidget);
    });
  });

  group('an account that may not approve', () {
    testWidgets('without two-step verification: what to turn on, and the other way in', (
      tester,
    ) async {
      final client = await pumpSheet(tester, adminLogin(), account: MockAccounts.untrustedAdmin);

      expect(
        find.text('Approving from outside your network needs two-step verification'),
        findsOneWidget,
      );
      expect(
        find.text('Turn it on, then sign out and sign in again with your password and a code.'),
        findsOneWidget,
      );
      expect(
        find.text('You can also sign in to the app on your home or office network.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Turn on two-step verification'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
      expect(approveButton(), findsNothing);
      expect(find.text('Reject'), findsNothing);
      expect(find.textContaining('can manage the whole server'), findsNothing);
      expect(find.textContaining('trusted', findRichText: true), findsNothing);
      expect(client.approvedWebLogins, isEmpty);
    });

    testWidgets('without two-step verification, in Chinese', (tester) async {
      await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.untrustedAdmin,
        language: LanguageSetting.zh,
      );

      expect(find.text('在外网批准管理登录，需要先开启两步验证'), findsOneWidget);
      expect(find.text('开启后退出，再用密码和验证码重新登录。'), findsOneWidget);
      expect(find.text('也可以在家里或公司内网登录 App。'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '去开启两步验证'), findsOneWidget);
      expect(find.text('批准'), findsNothing);
    });

    testWidgets('two-step verification on, but this sign-in used no code', (tester) async {
      final client = await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.untrustedAdmin,
        twoStepOn: true,
      );

      expect(find.text('This sign-in did not use a code'), findsOneWidget);
      expect(
        find.text('Sign out, sign in again with your password and a code, then scan again.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Sign out and sign in again'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
      // Signing in at home is no way out for this one, so the other way is not offered.
      expect(find.textContaining('home or office network'), findsNothing);
      expect(find.textContaining('Turn on two-step verification'), findsNothing);
      expect(approveButton(), findsNothing);
      expect(client.approvedWebLogins, isEmpty);
    });

    testWidgets('two-step verification on, but this sign-in used no code, in Chinese', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.untrustedAdmin,
        language: LanguageSetting.zh,
        twoStepOn: true,
      );

      expect(find.text('这次登录没有用验证码'), findsOneWidget);
      expect(find.text('请退出后，用密码和验证码重新登录，再扫码。'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '退出并重新登录'), findsOneWidget);
    });

    testWidgets('the buttons of a block stay reachable on a small screen with large text', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.untrustedAdmin,
        language: LanguageSetting.zh,
        size: kSmallPhone,
        textScale: 1.3,
      );

      expect(tester.getBottomLeft(find.text('关闭')).dy, lessThanOrEqualTo(640));
      expect(tester.takeException(), isNull);
    });

    testWidgets('turning two-step verification on from the sheet comes back asking to sign in', (
      tester,
    ) async {
      final client = await pumpSheet(tester, adminLogin(), account: MockAccounts.untrustedAdmin);

      await tester.tap(find.byKey(_blockAction));
      await settle(tester);
      expect(client.mockAccountCalls, contains('totpSetup'));
      expect(find.byKey(const ValueKey('two-step-secret')), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('two-step-code')), MockAccounts.totpCode);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('two-step-confirm')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('two-step-later')));
      await settle(tester);

      // Back on the sheet, which now says what is left to do.
      expect(find.byKey(const ValueKey('two-step-secret')), findsNothing);
      expect(client.currentUser!.totpEnabled, isTrue);
      expect(find.text('This sign-in did not use a code'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign out and sign in again'), findsOneWidget);
      expect(approveButton(), findsNothing);
    });

    testWidgets('leaving the setup page unfinished leaves the sheet as it was', (tester) async {
      final client = await pumpSheet(tester, adminLogin(), account: MockAccounts.untrustedAdmin);

      await tester.tap(find.byKey(_blockAction));
      await settle(tester);
      await tester.pageBack();
      await settle(tester);

      expect(client.currentUser!.totpEnabled, isFalse);
      expect(find.byKey(const ValueKey('two-step-secret')), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Turn on two-step verification'), findsOneWidget);
    });

    testWidgets('the setup page refused from outside says where it can be turned on', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.untrustedAdmin,
        createClient: _SetupRefused.new,
      );

      await tester.tap(find.byKey(_blockAction));
      await settle(tester);

      expect(find.text('Not available from this network'), findsOneWidget);
      expect(find.byKey(const ValueKey('two-step-retry')), findsOneWidget);
    });

    testWidgets('"Sign in again now" on the finished page signs in again, and approval opens', (
      tester,
    ) async {
      final client = await pumpSheet(tester, adminLogin(), account: MockAccounts.untrustedAdmin);

      await tester.tap(find.byKey(_blockAction));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('two-step-code')), MockAccounts.totpCode);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('two-step-confirm')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('two-step-sign-in-again')));
      await settle(tester);

      expect(client.mockAccountCalls, contains('signOut'));
      await _signInWithCode(tester);

      expect(client.currentUser!.adminTrusted, isTrue);
      expect(find.text('This sign-in did not use a code'), findsNothing);
      expect(approveButton(), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);
    });

    testWidgets('"Sign out and sign in again" asks for the code, and then approval opens', (
      tester,
    ) async {
      final client = await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.untrustedAdmin,
        twoStepOn: true,
      );

      await tester.tap(find.byKey(_blockAction));
      await settle(tester);

      expect(client.mockAccountCalls, contains('signOut'));
      expect(client.currentUser, isNull);
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('sign-in-username'))).controller!.text,
        MockAccounts.untrustedAdmin,
      );

      await _signInWithCode(tester);

      expect(client.currentUser!.adminTrusted, isTrue);
      expect(find.text('This sign-in did not use a code'), findsNothing);
      expect(approveButton(), findsOneWidget);
      expect(find.text('Public Admin'), findsOneWidget);
    });

    testWidgets('giving up on signing in again leaves the sheet saying the phone is signed out', (
      tester,
    ) async {
      final client = await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.untrustedAdmin,
        twoStepOn: true,
      );

      await tester.tap(find.byKey(_blockAction));
      await settle(tester);
      await tester.tapAt(const Offset(195, 40));
      await settle(tester);

      expect(client.currentUser, isNull);
      expect(find.text('This phone is not signed in'), findsOneWidget);
      expect(find.byKey(_blockAction), findsNothing);
      expect(find.text('Close'), findsOneWidget);
    });

    testWidgets('an account that is not an administrator', (tester) async {
      await pumpSheet(tester, adminLogin(), account: MockAccounts.plain);

      expect(find.text('This account is not an administrator'), findsOneWidget);
      expect(approveButton(), findsNothing);
      expect(find.text('Reject'), findsNothing);
      expect(find.byKey(_blockAction), findsNothing);
      expect(find.text('Close'), findsOneWidget);
    });

    testWidgets('a phone with no account', (tester) async {
      await pumpSheet(tester, adminLogin(), account: null);

      expect(find.text('This phone is not signed in'), findsOneWidget);
      expect(approveButton(), findsNothing);
      expect(find.byKey(_blockAction), findsNothing);
    });

    testWidgets('the server refusing an approver turns the sheet into the matching hint', (
      tester,
    ) async {
      // The profile says this administrator is trusted and has two-step verification on, so
      // what is missing is a code.
      await pumpSheet(tester, adminLogin(), createClient: _UntrustedAtApproval.new);
      expect(approveButton(), findsOneWidget);

      await tester.tap(approveButton());
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Approve')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('This sign-in did not use a code'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign out and sign in again'), findsOneWidget);
      expect(approveButton(), findsNothing);
      expect(find.text('Admin sign-in approved'), findsNothing);
    });
  });

  group('after the server refused', () {
    testWidgets('signing in again with a code gives approval another try', (tester) async {
      final client = await pumpSheet(
        tester,
        adminLogin(),
        account: MockAccounts.admin,
        createClient: _UntrustedAtApproval.new,
      );
      await tester.tap(approveButton());
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Approve')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('This sign-in did not use a code'), findsOneWidget);

      await tester.tap(find.byKey(_blockAction));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), MockAccounts.totpCode);
      await settle(tester);

      expect(client.currentUser!.adminTrusted, isTrue);
      expect(find.text('This sign-in did not use a code'), findsNothing);
      expect(approveButton(), findsOneWidget);
    });
  });

  group('adminBlockFor', () {
    const base = AccountUser(
      id: 'u',
      username: 'u',
      displayName: 'U',
      isAdmin: true,
      totpEnabled: false,
      adminTrusted: true,
    );

    AccountUser user({
      bool isAdmin = true,
      bool totpEnabled = false,
      bool adminTrusted = true,
    }) => AccountUser(
      id: 'u',
      username: 'u',
      displayName: 'U',
      isAdmin: isAdmin,
      totpEnabled: totpEnabled,
      adminTrusted: adminTrusted,
    );

    test('lets only a trusted administrator through', () {
      expect(adminBlockFor(base), isNull);
      expect(adminBlockFor(null), AdminBlock.notSignedIn);
      expect(adminBlockFor(user(isAdmin: false)), AdminBlock.notAdmin);
    });

    test('tells an untrusted administrator apart by two-step verification', () {
      expect(adminBlockFor(user(adminTrusted: false)), AdminBlock.needsTwoStep);
      expect(
        adminBlockFor(user(adminTrusted: false, totpEnabled: true)),
        AdminBlock.needsCodeSignIn,
      );
      expect(AdminBlock.needsTwoStep.isUntrusted, isTrue);
      expect(AdminBlock.needsCodeSignIn.isUntrusted, isTrue);
      expect(AdminBlock.notAdmin.isUntrusted, isFalse);
      expect(AdminBlock.notSignedIn.isUntrusted, isFalse);
    });

    test('a server refusal counts even when the profile says trusted', () {
      expect(adminBlockFor(base, refused: true), AdminBlock.needsTwoStep);
      expect(adminBlockFor(user(totpEnabled: true), refused: true), AdminBlock.needsCodeSignIn);
      expect(adminBlockFor(null, refused: true), AdminBlock.notSignedIn);
      expect(adminBlockFor(user(isAdmin: false), refused: true), AdminBlock.notAdmin);
    });
  });

  group('through the scanner', () {
    final adminPayload = MockQr.loginPayload(
      requestId: 'adm-9',
      isAdmin: true,
      clientIp: '203.0.113.7',
      userAgent: _agent,
    );

    testWidgets('an administrator approves after the second question', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      (KubeDeskClient.instance as MockKubeDeskClient).signedInAccount = MockAccounts.admin;

      await scan(tester, fake, adminPayload);
      expect(find.text('Approve admin sign-in'), findsOneWidget);
      expect(find.text('203.0.113.7'), findsOneWidget);

      await tester.tap(approveButton());
      await settle(tester);
      await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Approve')));
      await settle(tester);

      final client = KubeDeskClient.instance as MockKubeDeskClient;
      expect(client.approvedWebLogins, ['adm-9']);
      expect(find.text('Admin sign-in approved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
    });

    testWidgets('an ordinary sign-in code keeps its own sheet', (tester) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);

      await scan(tester, fake, MockQr.loginPayload(requestId: 'plain-1'));

      expect(find.text('Sign in to web console'), findsOneWidget);
      expect(find.text('Approve admin sign-in'), findsNothing);
      expect(find.text('Approve sign-in'), findsOneWidget);
    });

    testWidgets('an untrusted administrator is told what to do, and cannot approve', (
      tester,
    ) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      (KubeDeskClient.instance as MockKubeDeskClient).signedInAccount = MockAccounts.untrustedAdmin;

      await scan(tester, fake, adminPayload);

      expect(
        find.text('Approving from outside your network needs two-step verification'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Turn on two-step verification'), findsOneWidget);
      expect(approveButton(), findsNothing);
    });

    testWidgets('a code refused when it is read: the explanation follows the account', (
      tester,
    ) async {
      final fake = await openScanner(
        tester,
        intent: ScanIntent.login,
        createClient: _RefusedAtResolve.new,
      );
      final client = KubeDeskClient.instance as MockKubeDeskClient;
      client.signedInAccount = MockAccounts.untrustedAdmin;
      await scan(tester, fake, adminPayload);
      await tester.pump(const Duration(seconds: 7));

      expect(
        find.text('Approving from outside your network needs two-step verification'),
        findsOneWidget,
      );
      expect(
        find.text('You can also sign in to the app on your home or office network.'),
        findsOne,
      );

      // Turning it on in the settings page: back on the explanation, which now asks for a code.
      await tester.tap(find.byKey(_blockAction));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('two-step-code')), MockAccounts.totpCode);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('two-step-confirm')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('two-step-later')));
      await settle(tester);
      expect(find.text('This sign-in did not use a code'), findsOneWidget);
      expect(find.text('Approve admin sign-in'), findsOneWidget);

      // Signing in again with a code leaves nothing to explain: the sheet closes, and the code can
      // be scanned again.
      await tester.tap(find.byKey(_blockAction));
      await settle(tester);
      await _signInWithCode(tester);
      expect(client.currentUser!.adminTrusted, isTrue);
      expect(find.text('This sign-in did not use a code'), findsNothing);
      expect(find.text('Approve admin sign-in'), findsNothing);
    });

    testWidgets('a code refused when it is read, to an account with a code step, asks for it', (
      tester,
    ) async {
      final fake = await openScanner(
        tester,
        intent: ScanIntent.login,
        createClient: _RefusedAtResolve.new,
      );
      final client = KubeDeskClient.instance as MockKubeDeskClient;
      await turnOnTwoStepKeepingSession(client);
      await scan(tester, fake, adminPayload);

      expect(find.text('This sign-in did not use a code'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sign out and sign in again'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('admin-block-close')));
      await settle(tester);
      expect(find.text('This sign-in did not use a code'), findsNothing);
    });

    testWidgets('an account that cannot even read the code gets an explanation that stays', (
      tester,
    ) async {
      final fake = await openScanner(tester, intent: ScanIntent.login);
      // The signed-in account (alex) is not an administrator.

      await scan(tester, fake, adminPayload);
      await tester.pump(const Duration(seconds: 7));

      expect(find.text('This account is not an administrator'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await settle(tester);
      expect(find.text('This account is not an administrator'), findsNothing);
    });
  });
}
