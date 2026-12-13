import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/browser/approval_sheets.dart';
import 'package:tibaneapp/screens/settings/security_center_screen.dart';
import 'package:tibaneapp/screens/settings_screen.dart';
import 'package:tibaneapp/services/app_lock_controller.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/app_lock_gate.dart';

import 'app_lock_fakes.dart';

// Avoid constructing a wallet backend or reading any saved account state.
class _DisconnectedWallet extends ChangeNotifier implements WalletService {
  @override
  WalletKind get kind => WalletKind.mwa;
  @override
  bool get isConnected => false;
  @override
  String? get publicKey => null;
  @override
  UnifiedAccount? get currentAccount => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// Runs the same production widgets on the host and the mobile test binding.
/// Authentication and preferences stay in memory for the whole scenario.
Future<void> runSecurityCenterSmoke(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final fetching = GoogleFonts.config.allowRuntimeFetching;
  final systemFont = TibaneTheme.useSystemDetailFont;
  addTearDown(() {
    GoogleFonts.config.allowRuntimeFetching = fetching;
    TibaneTheme.useSystemDetailFont = systemFont;
  });
  GoogleFonts.config.allowRuntimeFetching = false;
  TibaneTheme.useSystemDetailFont = true;
  final wallet = _DisconnectedWallet();
  final auth = FakeAppLockAuthenticator()
    ..kind = AppLockBiometricKind.other
    ..supportsPasscodeOnly = false;
  final lock = AppLockController(authenticator: auth);
  addTearDown(wallet.dispose);
  addTearDown(lock.dispose);
  await lock.load();

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<WalletService>.value(value: wallet),
        ChangeNotifierProvider<AppLockController>.value(value: lock),
      ],
      child: MaterialApp(
        theme: ThemeData.dark(),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => AppLockGate(controller: lock, child: child!),
        home: const Scaffold(body: SafeArea(child: SettingsScreen())),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final l10n = tester.element(find.byType(SettingsScreen)).l10n;
  await _tap(tester, find.byKey(const Key('settings-security-center')));
  expect(find.text(l10n.securityCenterTitle), findsOneWidget);
  expect(find.text(l10n.walletDetailsNoWallet), findsOneWidget);
  expect(find.text(l10n.appLockOff), findsOneWidget);

  await _tap(tester, find.byKey(const Key('center-lock-settings')));
  await _tap(tester, find.byKey(const Key('app-lock-mode-biometric')));
  expect(auth.policies, [AppLockAuthentication.biometricOnly]);
  expect(find.text(l10n.appLockIdle), findsOneWidget);
  await _tap(tester, find.byKey(const Key('app-lock-idle')));
  await _tap(tester, find.text(l10n.appLockMinutes(10)).last);
  await tester.pageBack();
  await tester.pumpAndSettle();
  expect(
    find.text(
      l10n.securityCenterLock(l10n.appLockMinutes(10), l10n.appLockBiometrics),
    ),
    findsOneWidget,
  );

  await _tap(tester, find.byKey(const Key('center-lock-now')));
  expect(find.text(l10n.appLockLockedTitle), findsOneWidget);
  await _tap(tester, find.text(l10n.appLockUnlock));
  expect(auth.policies.last, AppLockAuthentication.deviceOwner);
  expect(find.text(l10n.securityCenterTitle), findsOneWidget);

  // Render a local sample directly. No browser, provider or request dispatch.
  const origin = 'https://gallery.example:8443';
  const address = '0x1111111111111111111111111111111111111111';
  final request =
      PendingRequest.fromJson({
            'Type': 'connect',
            'Host': origin,
            'Value': {
              'requestedPermissions': ['eth_accounts'],
              'disclosure': {
                'accountRead': true,
                'requestSignatures': true,
                'requestTransactions': true,
              },
            },
          })
          as ConnectRequest;
  final result = showConnectSheet(
    tester.element(find.byType(SecurityCenterScreen)),
    host: request.host,
    accountId: 'demo',
    accountAddress: address,
    request: request,
  );
  await tester.pumpAndSettle();
  for (final text in [
    origin,
    address,
    'eth_accounts',
    l10n.connectConsentNew,
    l10n.connectConsentUnknown,
    l10n.connectConsentRead,
    l10n.connectConsentSignAndSend,
  ]) {
    expect(find.text(text), findsOneWidget);
  }
  await _tap(tester, find.text(l10n.actionReject));
  expect(await result, isFalse);
  expect(find.text(origin), findsNothing);
  expect(find.text(l10n.securityCenterTitle), findsOneWidget);

  // Dispose the idle timer before handing control back to the test binding.
  await tester.pumpWidget(const SizedBox.shrink());
}
