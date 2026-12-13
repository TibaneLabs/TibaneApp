import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/settings/app_lock_settings_tile.dart';
import 'package:tibaneapp/screens/settings/security_center_screen.dart';
import 'package:tibaneapp/screens/settings_screen.dart';
import 'package:tibaneapp/screens/wallet/backup_check_screen.dart';
import 'package:tibaneapp/screens/wallet/token_allowances_screen.dart';
import 'package:tibaneapp/screens/wallet/web3_connections_screen.dart';
import 'package:tibaneapp/services/app_lock_controller.dart';
import 'package:tibaneapp/services/wallet/accounts_service.dart';
import 'package:tibaneapp/services/wallet/auto_backup_store.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/normal_wallet_biometrics.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

import 'helpers/app_lock_fakes.dart';
import 'helpers/normal_biometrics_fixtures.dart';

const _address = '0x1111111111111111111111111111111111111111';
final _seed = normalBiometricWallet(id: 'seed');
final _mpc = normalBiometricWallet(
  id: 'mpc',
  protocol: 'frost',
  threshold: 1,
  types: ['Password', 'StoreKey', 'RemoteKey'],
);

class _Client implements LibwalletClient, WalletApi, Transport {
  int scans = 0;
  bool connected = true;
  @override
  WalletApi get wallets => this;
  @override
  Future<List<Wallet>> list() async => [_seed, _mpc];
  @override
  late final web3Connections = Web3ConnectionApi(this);
  @override
  late final walletConnect = WalletConnectApi(this);
  @override
  late final tokens = TokenApi(this);

  @override
  Future<dynamic> request(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) async {
    switch (path) {
      case 'Web3/Connection':
        return [
          if (connected)
            {
              'Id': 'grant',
              'Host': 'https://gallery.example',
              'Account': 'mpc-account',
              'Created': '2026-11-01T00:00:00Z',
            },
        ];
      case 'WalletConnect:sessions':
        return [];
      case 'Token:allowances':
        scans++;
        return {
          'owner': _address,
          'network': 'eth',
          'chainId': '1',
          'approvals': [
            {
              'kind': 'erc20',
              'token': '0x2222222222222222222222222222222222222222',
              'spender': '0x3333333333333333333333333333333333333333',
              'symbol': 'ABC',
              'unlimited': true,
            },
          ],
          'scan': {
            'fromBlock': 7,
            'toBlock': 10,
            'headBlock': 10,
            'complete': true,
          },
        };
      default:
        fail('Unexpected request $path');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends LibwalletBackend {
  _Backend(this.fixture)
    : super(
        client: fixture,
        normalBiometrics: NormalWalletBiometrics(
          vault: FakeNormalBiometricVault(),
        ),
      );
  final _Client fixture;
  bool seed = false;
  @override
  String get walletId => seed ? 'seed' : 'mpc';
  @override
  String get accountId => '$walletId-account';
  @override
  String get publicKey => seed ? 'SolanaAddress' : _address;
  @override
  Network get currentNetwork => Network.fromJson({
    'Id': seed ? 'sol' : 'eth',
    'Type': seed ? 'solana' : 'evm',
    'Name': seed ? 'Solana' : 'Ethereum',
    'ChainId': seed ? 'mainnet' : '1',
  });
  @override
  Future<List<AutoBackupEntry>> listAutoBackups() async => [];
}

class _Accounts implements AccountsService {
  @override
  Map<String, String> get walletGroups => {};
  @override
  Map<String, String> get attachedWalletParents => {};
  @override
  Map<String, Wallet> get walletsById => {'seed': _seed, 'mpc': _mpc};
  @override
  List<Account> get rawAccounts => [
    for (final id in ['seed', 'mpc'])
      Account.fromJson({
        'Id': '$id-account',
        'Wallet': id,
        'Address': id == 'seed' ? 'SolanaAddress' : _address,
        'Type': id == 'seed' ? 'solana' : 'ethereum',
        'Created': '2026-10-01T00:00:00Z',
        'Updated': '2026-10-01T00:00:00Z',
      }),
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Service extends ChangeNotifier implements WalletService {
  @override
  final _Backend libwallet = _Backend(_Client());
  @override
  final accountsService = _Accounts();
  @override
  bool get isConnected => true;
  @override
  String get walletName => libwallet.walletId;
  @override
  String get publicKey => libwallet.publicKey;
  @override
  WalletKind kind = WalletKind.inapp;
  @override
  UnifiedAccount? get currentAccount => kind == WalletKind.mwa
      ? null
      : UnifiedAccount(
          backend: AccountBackend.inapp,
          chain: libwallet.seed ? 'solana' : 'ethereum',
          address: publicKey,
          label: 'Current account',
          walletId: walletName,
          accountId: libwallet.accountId,
        );

  void useSeed() {
    libwallet.seed = true;
    notifyListeners();
  }

  void useExternal() {
    kind = WalletKind.mwa;
    notifyListeners();
  }

  @override
  void dispose() {
    libwallet.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<(_Service, AppLockController, AppLocalizations)> _pump(
  WidgetTester tester,
  Locale locale, {
  bool settings = false,
}) async {
  tester.view.physicalSize = const Size(640, 1136);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final wallet = _Service();
  final lock = AppLockController(authenticator: FakeAppLockAuthenticator());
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
        theme: TibaneTheme.darkTheme,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: settings
            ? const Scaffold(body: SettingsScreen())
            : const SecurityCenterScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (wallet, lock, tester.element(find.byType(Scaffold)).l10n);
}

Future<void> _tap(WidgetTester tester, Finder item) async {
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('wallet and lock states update in $locale', (tester) async {
      final (wallet, lock, l10n) = await _pump(tester, locale);
      expect(find.text(l10n.appLockOff), findsOneWidget);
      expect(find.text(l10n.backupCheckMissing), findsOneWidget);
      expect(find.byKey(const Key('center-mpc')), findsOneWidget);
      expect(find.text(l10n.securityCenterConnections(1)), findsOneWidget);
      expect(wallet.libwallet.fixture.scans, 0);
      wallet.useSeed();
      await tester.pumpAndSettle();
      expect(find.text(l10n.backupCheckPhrase), findsOneWidget);
      expect(find.byKey(const Key('normal-biometrics-switch')), findsOneWidget);
      expect(find.byKey(const Key('center-mpc')), findsNothing);
      expect(find.byKey(const Key('center-approvals')), findsNothing);
      expect(find.text(l10n.web3Empty), findsOneWidget);
      wallet.useExternal();
      await tester.pumpAndSettle();
      expect(find.text(l10n.securityExternalWalletNotice), findsOneWidget);
      expect(find.byKey(const Key('center-recovery')), findsNothing);
      await lock.setMode(AppLockMode.biometric, l10n.appLockEnableReason);
      await lock.setIdleMinutes(10);
      await tester.pumpAndSettle();
      expect(
        find.text(
          l10n.securityCenterLock(
            l10n.appLockMinutes(10),
            l10n.appLockBiometrics,
          ),
        ),
        findsOneWidget,
      );
      await _tap(tester, find.byKey(const Key('center-lock-now')));
      expect(lock.needsUnlock, isTrue);
      expect(lock.requiresUnlockTap, isTrue);
    });
  }

  testWidgets('Settings opens live controls and refreshes after management', (
    tester,
  ) async {
    final (wallet, _, l10n) = await _pump(
      tester,
      const Locale('en'),
      settings: true,
    );
    await _tap(tester, find.byKey(const Key('settings-security-center')));
    expect(find.byType(SecurityCenterScreen), findsOneWidget);
    for (final (key, page) in [
      ('center-lock-settings', AppLockSettingsScreen),
      ('center-recovery', BackupCheckScreen),
      ('center-sites', Web3ConnectionsScreen),
    ]) {
      await _tap(tester, find.byKey(Key(key)));
      expect(find.byType(page), findsOneWidget);
      if (page == Web3ConnectionsScreen) {
        wallet.libwallet.fixture.connected = false;
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    expect(find.text(l10n.web3Empty), findsOneWidget);
    expect(find.textContaining(l10n.securityCenterNoScan), findsOneWidget);
    await _tap(tester, find.byKey(const Key('center-approvals')));
    expect(find.byType(TokenAllowancesScreen), findsOneWidget);
    expect(wallet.libwallet.fixture.scans, 0);
    await _tap(tester, find.text(l10n.allowanceCheck));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(wallet.libwallet.fixture.scans, 1);
    expect(
      find.textContaining(l10n.securityCenterApprovalCount(1, 1)),
      findsOneWidget,
    );
    expect(find.textContaining(l10n.securityCenterPartial), findsOneWidget);
    wallet.useSeed();
    await tester.pumpAndSettle();
    expect(
      find.textContaining(l10n.securityCenterApprovalCount(1, 1)),
      findsNothing,
    );
  });
}
