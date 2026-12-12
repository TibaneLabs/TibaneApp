import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/wallets_management_screen.dart';
import 'package:tibaneapp/screens/wallet/export_private_key_screen.dart';
import 'package:tibaneapp/services/wallet/accounts_service.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/mwa_wallet_backend.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/tibane_card.dart';

final _wallet = Wallet(
  id: 'wallet',
  name: 'Wallet fixture',
  curve: 'ed25519',
  threshold: 0,
  gen: 0,
  pubkey: '',
  chaincode: '',
  created: DateTime.utc(2026),
  modified: DateTime.utc(2026),
  keys: [],
);
final _account = Account(
  id: 'account',
  wallet: 'wallet',
  name: 'Imported Solana',
  type: 'solana',
  index: 0,
  path: '',
  address: 'HSYatVptUXtn4f5JeDBzRhceG5LoMnsL4CizfFjxS83y',
  uri: '',
  pubkey: '',
  chaincode: '',
  created: DateTime.utc(2026),
  updated: DateTime.utc(2026),
);

class _Accounts extends AccountsService {
  _Accounts(this.attachedWalletParents)
    : super(LibwalletBackend(), MwaWalletBackend());
  @override
  final Map<String, String> attachedWalletParents;
  @override
  List<Account> get rawAccounts => [_account];
}

class _WalletService extends WalletService {
  _WalletService({
    LibwalletBackend? backend,
    Map<String, String> attached = const {},
  }) : _service = _Accounts(attached),
       super(libwalletBackend: backend);

  final _Accounts _service;
  @override
  AccountsService get accountsService => _service;
  @override
  List<UnifiedAccount> get accounts => [
    UnifiedAccount(
      backend: AccountBackend.inapp,
      chain: 'solana',
      address: _account.address,
      label: _account.name,
      accountName: _account.name,
      walletId: _wallet.id,
      accountId: _account.id,
      accountIndex: 0,
    ),
    const UnifiedAccount(
      backend: AccountBackend.inapp,
      chain: 'bitcoin',
      address: 'bc1qrecognizedsidebaraddress',
      label: 'Bitcoin',
      accountName: 'Bitcoin',
      walletId: 'wallet',
      accountId: 'btc',
      isMainWalletContext: true,
    ),
  ];
  @override
  Future<void> refreshAccounts() async {}
  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }
}

class _WalletListBackend extends LibwalletBackend implements Transport {
  _WalletListBackend(this.wallets);
  final List<Wallet> wallets;

  @override
  Future<LibwalletClient> ensureClient() async => _WalletListClient(this);

  @override
  Future<bool> hasLocalDeviceShare([String? walletId]) async => true;

  @override
  Future<dynamic> request(
    String path,
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    if (path != 'Wallet' || method != 'GET') {
      throw StateError('Unexpected wallet request');
    }
    return [for (final wallet in wallets) wallet.toJson()];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WalletListClient implements LibwalletClient {
  _WalletListClient(Transport transport) : wallets = WalletApi(transport);
  @override
  final WalletApi wallets;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  testWidgets('Manage Wallets labels the root, not the attached imported key', (
    tester,
  ) async {
    final seed = Wallet.fromJson({
      ..._wallet.toJson(),
      'Id': 'seed',
      'Name': 'Travel',
      'Curve': 'secp256k1',
      'Protocol': 'mnemonic',
      'Keys': [
        const WalletKey(
          id: 'seed-share',
          wallet: 'seed',
          type: 'Password',
          key: 'public',
          gen: 0,
        ).toJson(),
      ],
    });
    final imported = Wallet.fromJson({
      ..._wallet.toJson(),
      'Id': 'imported',
      'Name': 'Imported key',
    });
    final mpc = Wallet.fromJson({
      ..._wallet.toJson(),
      'Id': 'mpc',
      'Name': 'Reserve',
      'Threshold': 1,
    });
    final service = _WalletService(
      backend: _WalletListBackend([imported, seed, mpc, _wallet]),
      attached: {'imported': 'seed'},
    );
    addTearDown(service.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<WalletService>.value(
        value: service,
        child: MaterialApp(
          theme: TibaneTheme.darkTheme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const WalletsManagementScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Travel (Seed)'), findsOneWidget);
    expect(find.text('Reserve (MPC)'), findsOneWidget);
    expect(find.text('Wallet fixture'), findsOneWidget);
    expect(find.text('Imported key'), findsNothing);
    await tester.tap(find.text('Travel (Seed)'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Travel (Seed)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('eligible imported accounts remain read-only in Manage Wallets', (
    tester,
  ) async {
    final service = _WalletService();
    addTearDown(service.dispose);
    final eligible = Wallet.fromJson({
      ..._wallet.toJson(),
      'Keys': [
        const WalletKey(
          id: 'share',
          wallet: 'wallet',
          type: 'StoreKey',
          key: 'public',
          gen: 0,
        ).toJson(),
      ],
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<WalletService>.value(
        value: service,
        child: MaterialApp(
          theme: TibaneTheme.darkTheme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: WalletGroupDetailsScreen(
            initialWallets: [eligible],
            activeWalletId: 'another-wallet',
            attachedWalletParents: const {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Imported Solana'));
    await tester.pumpAndSettle();
    expect(find.byType(ExportPrivateKeyScreen), findsNothing);
    expect(find.byType(WalletGroupDetailsScreen), findsOneWidget);
    expect(find.byIcon(Icons.key_outlined), findsNothing);
    expect(tester.takeException(), isNull);
  });
  for (final language in ['en', 'pt', 'fr', 'ja']) {
    testWidgets('wallet contents identifies accounts in $language', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(750, 1334);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = _WalletService();
      addTearDown(service.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider<WalletService>.value(
          value: service,
          child: MaterialApp(
            locale: Locale(language),
            theme: TibaneTheme.darkTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: WalletGroupDetailsScreen(
              initialWallets: [_wallet],
              activeWalletId: 'wallet',
              attachedWalletParents: const {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Imported Solana'), findsOneWidget);
      expect(
        find.text(abbreviateAccountAddress(_account.address)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.chevron_right), findsNothing);
      expect(
        find.text(abbreviateAccountAddress('bc1qrecognizedsidebaraddress')),
        findsOneWidget,
      );
      for (final card in tester.widgetList<TibaneCard>(
        find.byType(TibaneCard),
      )) {
        expect(card.onTap, isNull);
      }
      await tester.tap(find.text('Imported Solana'));
      await tester.pumpAndSettle();
      expect(find.byType(WalletGroupDetailsScreen), findsOneWidget);
    });
  }
}
