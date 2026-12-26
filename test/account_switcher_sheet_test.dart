import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart'
    show Network, NetworkType, Wallet, WalletKey;
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/accounts_management_screen.dart';
import 'package:tibaneapp/screens/wallet/add_hardware_wallet_screen.dart';
import 'package:tibaneapp/screens/wallet/create_account_screen.dart';
import 'package:tibaneapp/screens/wallet/inapp_import_private_key_screen.dart';
import 'package:tibaneapp/screens/wallet/inapp_import_screen.dart';
import 'package:tibaneapp/screens/wallet/receive_screen.dart';
import 'package:tibaneapp/screens/wallet/wallet_create_options_screen.dart';
import 'package:tibaneapp/screens/wallet/widgets/account_switcher_sheet.dart';
import 'package:tibaneapp/screens/wallet/widgets/account_switcher_view_model.dart';
import 'package:tibaneapp/screens/wallet/widgets/orange_network_mark.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart';
import 'package:tibaneapp/services/wallet/accounts_service.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

final _accounts = [
  for (final chain in [
    'solana',
    'ethereum',
    'bitcoin',
    'bitcoin-cash',
    'dogecoin',
    'litecoin',
  ])
    UnifiedAccount(
      backend: AccountBackend.inapp,
      chain: chain,
      address: 'public-$chain-address-for-display-testing',
      label: 'Account 1',
      walletId: 'wallet',
      accountId: 'native-$chain',
      accountName: 'Account 1',
      accountIndex: 0,
      isMainWalletContext: true,
    ),
  const UnifiedAccount(
    backend: AccountBackend.inapp,
    chain: 'solana',
    address: 'public-added-account-address-for-display-testing',
    label: 'Account 2',
    walletId: 'wallet',
    accountId: 'added-solana',
    accountName: 'Account 2',
    accountIndex: 1,
  ),
];

class _FixtureAccounts extends AccountsService {
  _FixtureAccounts(
    super.libwallet,
    super.mwa,
    this.walletsById,
    this.attachedWalletParents,
    this.walletGroups,
  );

  @override
  final Map<String, Wallet> walletsById;

  @override
  final Map<String, String> attachedWalletParents;

  @override
  final Map<String, String> walletGroups;
}

class _Backend extends LibwalletBackend {
  final networks = [
    for (final (type, chainId, name, symbol, decimals) in [
      (NetworkType.solana, 'mainnet', 'Solana', 'SOL', 9),
      (NetworkType.evm, '1', 'Ethereum', 'ETH', 18),
    ])
      Network(
        id: '${type.name}.$chainId',
        type: type,
        chainId: chainId,
        name: name,
        rpc: '',
        currencySymbol: symbol,
        currencyDecimals: decimals,
        blockExplorer: '',
        testNet: false,
        priority: 0,
        created: DateTime.utc(2026),
        updated: DateTime.utc(2026),
      ),
  ];

  @override
  Network? currentNetwork;

  @override
  Future<List<Network>> listNetworks() async => networks;
}

class _Service extends WalletService {
  _Service({
    List<UnifiedAccount>? accounts,
    this.fixtureWallets,
    this.attachedWalletParents = const {},
    this.walletGroups = const {},
  }) : visibleAccounts = accounts ?? _accounts,
       super(libwalletBackend: _Backend());

  final List<UnifiedAccount> visibleAccounts;
  final Map<String, Wallet>? fixtureWallets;
  final Map<String, String> attachedWalletParents;
  final Map<String, String> walletGroups;
  late final _fixtureAccounts = _FixtureAccounts(
    libwallet,
    mwa,
    fixtureWallets!,
    attachedWalletParents,
    walletGroups,
  );
  final selections = <UnifiedAccount>[];
  UnifiedAccount? _selected;

  @override
  List<UnifiedAccount> get accounts => visibleAccounts;

  @override
  UnifiedAccount get currentAccount =>
      _selected ??
      (fixtureWallets == null && visibleAccounts.contains(_accounts[2])
          ? _accounts[2]
          : visibleAccounts.first);

  @override
  WalletKind get kind => WalletKind.inapp;

  @override
  AccountsService get accountsService =>
      fixtureWallets == null ? super.accountsService : _fixtureAccounts;

  @override
  Future<void> refreshAccounts() async {}

  @override
  Future<bool> setCurrentAccount(
    UnifiedAccount acct, {
    String? networkId,
  }) async {
    selections.add(acct);
    _selected = acct;
    final backend = libwallet as _Backend;
    backend.currentNetwork = backend.networks
        .where((n) => n.id == networkId)
        .firstOrNull;
    notifyListeners();
    return true;
  }
}

Finder _receiveRow(UnifiedAccount account) =>
    find.byKey(ValueKey('receive-account-${account.id}'));

Future<void> _openReceive(WidgetTester tester) async {
  final close = AppLocalizations.of(
    tester.element(find.byType(AccountSwitcherSheet)),
  ).actionClose;
  await tester.tap(find.byTooltip(close));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open receive'));
  await tester.pumpAndSettle();
}

Future<_Service> _open(
  WidgetTester tester, {
  String language = 'en',
  Size size = const Size(393, 852),
  List<UnifiedAccount>? accounts,
  Map<String, Wallet>? wallets,
  Map<String, String> attachedWalletParents = const {},
  Map<String, String> walletGroups = const {},
  GlobalKey<NavigatorState>? navigatorKey,
  VoidCallback? onOpenWallet,
}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final service = _Service(
    accounts: accounts,
    fixtureWallets: wallets,
    attachedWalletParents: attachedWalletParents,
    walletGroups: walletGroups,
  );
  addTearDown(service.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider<WalletService>.value(
      value: service,
      child: MaterialApp(
        navigatorKey: navigatorKey,
        locale: Locale(language),
        theme: TibaneTheme.darkTheme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () =>
                      showAccountSwitcher(context, onOpenWallet: onOpenWallet),
                  child: const Text('Open accounts'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => const ReceiveAccountsScreen(),
                    ),
                  ),
                  child: const Text('Open receive'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => const AccountsManagementScreen(),
                    ),
                  ),
                  child: const Text('Manage test accounts'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open accounts'));
  await tester.pumpAndSettle();
  return service;
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  testWidgets(
    'a lone private key offers wallet creation or independent import',
    (tester) async {
      final imported = Wallet(
        id: 'wallet',
        name: 'Imported',
        curve: 'ed25519',
        protocol: 'frost',
        threshold: 0,
        gen: 0,
        pubkey: '',
        chaincode: '',
        created: DateTime(2020),
        modified: DateTime(2020),
        keys: const [
          WalletKey(
            id: 'key',
            wallet: 'wallet',
            type: 'StoreKey',
            key: '',
            gen: 0,
          ),
        ],
      );
      await _open(
        tester,
        accounts: [_accounts.first],
        wallets: {'wallet': imported},
      );

      Future<void> openMenu() async {
        final add = find.text('Add New');
        await tester.ensureVisible(add);
        await tester.tap(add);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Add New'), findsOneWidget);
        expect(find.text('Wallets & Accounts'), findsOneWidget);
        expect(find.text('Create New Account'), findsNothing);
      }

      await openMenu();
      await tester.tap(find.text('Create wallet'));
      await tester.pumpAndSettle();
      expect(find.byType(WalletCreateOptionsScreen), findsOneWidget);
      expect(
        find.byKey(const Key('wallet-create-seed-option')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('wallet-create-mpc-option')), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await openMenu();
      await tester.tap(find.text('Import wallet'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('wallet-import-seed-option')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('wallet-import-backup-option')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('wallet-import-private-key-option')),
        findsNothing,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();

      await openMenu();
      await tester.tap(find.text('Import account'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check), findsNothing);
      final screen = tester.widget<InAppImportPrivateKeyScreen>(
        find.byType(InAppImportPrivateKeyScreen),
      );
      expect(screen.groups, isEmpty);
    },
  );

  testWidgets(
    'an imported selection offers wallet creation even beside an MPC wallet',
    (tester) async {
      const imported = UnifiedAccount(
        backend: AccountBackend.inapp,
        chain: 'solana',
        address: 'imported-public-address',
        label: 'Imported account',
        accountId: 'imported-account',
        walletId: 'imported',
      );
      Wallet wallet(String id, int threshold) => Wallet(
        id: id,
        name: id,
        curve: 'ed25519',
        protocol: 'frost',
        threshold: threshold,
        gen: 0,
        pubkey: '',
        chaincode: '',
        created: DateTime(2020),
        modified: DateTime(2020),
        keys: const [],
      );
      await _open(
        tester,
        accounts: [imported, _accounts.first],
        wallets: {
          'wallet': wallet('wallet', 1),
          'imported': wallet('imported', 0),
        },
        attachedWalletParents: const {'imported': 'wallet'},
      );
      final add = find.text('Add New');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.text('Create New Account'), findsNothing);
      expect(find.text('Import account'), findsOneWidget);
      expect(find.text('Import wallet'), findsOneWidget);

      await tester.tap(find.text('Create wallet'));
      await tester.pumpAndSettle();
      expect(find.byType(WalletCreateOptionsScreen), findsOneWidget);
    },
  );

  testWidgets('Add New orders account actions first and opens each flow', (
    tester,
  ) async {
    final wallet = Wallet(
      id: 'wallet',
      name: 'Wallet',
      curve: 'ed25519',
      threshold: 1,
      gen: 0,
      pubkey: '',
      chaincode: '',
      keys: const [],
      created: DateTime.utc(2026),
      modified: DateTime.utc(2026),
    );
    await _open(tester, accounts: _accounts, wallets: {'wallet': wallet});
    Future<void> showMenu() async {
      final add = find.text('Add New');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
    }

    const actions = [
      ('Create New Account', CreateAccountScreen),
      ('Import account', InAppImportPrivateKeyScreen),
      ('Create wallet', WalletCreateOptionsScreen),
      ('Import wallet', InAppImportScreen),
    ];
    await showMenu();
    var top = 0.0;
    for (final (title, _) in actions) {
      final next = tester.getTopLeft(find.text(title)).dy;
      expect(next, greaterThan(top));
      top = next;
    }
    for (final (title, type) in actions) {
      await tester.ensureVisible(find.text(title));
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(find.byType(type), findsOneWidget);
      if (type == InAppImportPrivateKeyScreen) {
        final form = tester.widget<InAppImportPrivateKeyScreen>(
          find.byType(type),
        );
        expect(form.target?.walletId, wallet.id);
        expect(form.groups.single.containsWallet(wallet.id), isTrue);
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
      if (title != actions.last.$1) await showMenu();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('manage accounts keeps native rows out of the sidebar', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    Wallet wallet(String id, String curve) => Wallet(
      id: id,
      name: 'Combined wallet',
      curve: curve,
      threshold: 1,
      gen: 0,
      pubkey: '',
      chaincode: '',
      created: DateTime.utc(2026),
      modified: DateTime.utc(2026),
      keys: const [],
    );
    UnifiedAccount account(
      String name,
      String chain,
      String walletId,
      int day, {
      bool main = false,
    }) => UnifiedAccount(
      backend: AccountBackend.inapp,
      chain: chain,
      address: 'public-$name-account-address',
      label: 'Combined wallet - $name',
      accountName: name,
      walletName: 'Combined wallet',
      accountId: name,
      walletId: walletId,
      createdAt: DateTime.utc(2026, 1, day),
      isMainWalletContext: main,
    );
    final eth = account('Ethereum account', 'ethereum', 'evm', 1, main: true);
    final sol = account('Solana account', 'solana', 'sol', 2, main: true);
    final added = account('Added account', 'solana', 'sol', 3);
    final service = await _open(
      tester,
      size: const Size(320, 568),
      accounts: [sol, added, eth],
      wallets: {
        'sol': wallet('sol', 'ed25519'),
        'evm': wallet('evm', 'secp256k1'),
      },
      walletGroups: const {'sol': 'group', 'evm': 'group'},
    );
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AccountSwitcherSheet)),
    );
    await tester.tap(find.byTooltip(l10n.actionClose));
    await tester.pumpAndSettle();
    Future<void> open(String name) async {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await open('Manage test accounts');
    expect(find.text('Combined wallet (MPC)'), findsOneWidget);
    expect(find.textContaining('Combined wallet -'), findsNothing);
    expect(find.text('Added accounts'), findsNothing);
    expect(find.textContaining('From wallet:'), findsNothing);
    expect(find.byIcon(Icons.copy), findsNothing);
    final rows = [
      for (final a in [eth, sol, added])
        find.byKey(ValueKey('managed-account-${a.id}')),
    ];
    expect(
      tester.getTopLeft(rows[0]).dy,
      lessThan(tester.getTopLeft(rows[1]).dy),
    );
    expect(
      tester.getTopLeft(rows[1]).dy,
      lessThan(tester.getTopLeft(rows[2]).dy),
    );
    final address = find.descendant(
      of: rows[1],
      matching: find.text(abbreviateAccountAddress(sol.address)),
    );
    expect(tester.widget<Text>(address).style!.fontSize, 13.2);
    final hide = find.byTooltip(l10n.accountsHideInSidebar);
    expect(hide, findsOneWidget);
    expect(find.descendant(of: rows[2], matching: hide), findsOneWidget);
    expect(find.byTooltip(l10n.accountsShowInSidebar), findsNothing);
    expect(service.currentAccount, same(sol));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await open('Open accounts');
    expect(find.text('Combined wallet'), findsOneWidget);
    expect(find.text('Added account'), findsOneWidget);
    expect(find.text('Solana account'), findsNothing);
    expect(find.text('Ethereum account'), findsNothing);
    expect(service.selections, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CatCard shortcut opens the supported hardware setup', (
    tester,
  ) async {
    await _open(tester);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(AccountSwitcherSheet)),
    );
    final connect = find.widgetWithText(
      OutlinedButton,
      l10n.accountSwitcherConnectCatCard,
    );
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(find.byType(AccountSwitcherSheet), findsNothing);
    expect(find.byType(AddHardwareWalletScreen), findsOneWidget);
    expect(find.text('CatCard'), findsOneWidget);
    expect(find.text(l10n.hwCatCardStart), findsOneWidget);
  });

  testWidgets(
    'sidebar shows extras under the owning wallet and selects a wallet',
    (tester) async {
      final other = UnifiedAccount(
        backend: AccountBackend.inapp,
        chain: 'ethereum',
        address: 'sample-other-wallet',
        label: 'Other account',
        accountName: 'Other account',
        accountId: 'other-account',
        walletId: 'other',
        isMainWalletContext: true,
      );
      Wallet wallet(String id, String name) => Wallet(
        id: id,
        name: name,
        curve: 'ed25519',
        threshold: 1,
        gen: 0,
        pubkey: '',
        chaincode: '',
        created: DateTime.utc(2026),
        modified: DateTime.utc(2026),
        keys: const [],
      );
      final service = await _open(
        tester,
        accounts: [..._accounts, other],
        size: const Size(320, 568),
        wallets: {
          'wallet': wallet('wallet', 'Main wallet'),
          'other': wallet('other', 'Other wallet'),
        },
      );
      expect(find.text('Main wallet'), findsOneWidget);
      expect(find.text('Other wallet'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.copy), findsNothing);
      Finder marks(String walletName) => find.descendant(
        of: find.widgetWithText(ListTile, walletName),
        matching: find.byType(OrangeNetworkMark),
      );
      final mainMarks = marks('Main wallet');
      expect(
        tester
            .widgetList<OrangeNetworkMark>(mainMarks)
            .map((mark) => mark.chain),
        _accounts.take(6).map((account) => account.chain),
      );
      expect(
        tester.widget<OrangeNetworkMark>(marks('Other wallet')).chain,
        'ethereum',
      );
      final firstMark = tester.getRect(mainMarks.first);
      final lastMark = tester.getRect(mainMarks.last);
      expect(firstMark.size, const Size(17, 17));
      expect(firstMark.center.dy, lastMark.center.dy);
      expect(firstMark.left, lessThan(lastMark.left));
      expect(
        firstMark.top,
        greaterThanOrEqualTo(tester.getRect(find.text('Main wallet')).bottom),
      );
      final derived = find.byKey(
        ValueKey('account-switcher-account-${_accounts.last.id}'),
      );
      expect(derived, findsOneWidget);
      final derivedMark = find.descendant(
        of: derived,
        matching: find.byType(OrangeNetworkMark),
      );
      expect(tester.getSize(derivedMark).width, OrangeNetworkMark.regularSize);
      expect(
        tester.getTopLeft(derived).dy,
        greaterThan(tester.getTopLeft(find.text('Main wallet')).dy),
      );
      expect(
        tester.getTopLeft(derived).dy,
        lessThan(tester.getTopLeft(find.text('Other wallet')).dy),
      );
      await tester.tap(find.text('Other wallet'));
      await tester.pumpAndSettle();
      expect(service.selections, [other]);
      expect(find.byType(AccountSwitcherSheet), findsNothing);
    },
  );

  for (final (chain, curve, chainId) in [
    ('solana', 'ed25519', 'mainnet'),
    ('ethereum', 'secp256k1', '1'),
  ]) {
    testWidgets('standalone $chain import has only one top-level row', (
      tester,
    ) async {
      final account = UnifiedAccount(
        backend: AccountBackend.inapp,
        chain: chain,
        address: 'sample-imported-address-for-display-testing',
        label: 'Imported account',
        accountName: 'Imported account',
        walletId: 'private-key-wallet',
        accountId: 'private-key-account',
      );
      Wallet fixture(
        String id,
        String name, {
        int threshold = 1,
        List<WalletKey> keys = const [],
      }) => Wallet(
        id: id,
        name: name,
        curve: curve,
        threshold: threshold,
        gen: 0,
        pubkey: '',
        chaincode: '',
        created: DateTime.utc(2026),
        modified: DateTime.utc(2026),
        keys: keys,
      );
      var opened = 0;
      final service = await _open(
        tester,
        accounts: [account, ..._accounts],
        wallets: {
          'wallet': fixture('wallet', 'Main wallet'),
          'private-key-wallet': fixture(
            'private-key-wallet',
            account.accountName,
            threshold: 0,
            keys: const [
              WalletKey(
                id: 'test-key',
                wallet: 'private-key-wallet',
                type: 'StoreKey',
                key: '',
                gen: 0,
              ),
            ],
          ),
        },
        onOpenWallet: () => opened++,
      );
      final importedRow = find.byKey(
        const ValueKey('account-switcher-account-private-key-account'),
      );
      final walletRow = find.byKey(
        const ValueKey('account-switcher-wallet-wallet'),
      );
      expect(find.text(account.accountName), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey('account-switcher-wallet-private-key-wallet'),
        ),
        findsNothing,
      );
      expect(
        tester.getTopLeft(importedRow).dx,
        tester.getTopLeft(walletRow).dx,
      );
      expect(
        tester.getSize(importedRow).width,
        tester.getSize(walletRow).width,
      );
      expect(
        find.descendant(
          of: importedRow,
          matching: find.text(abbreviateAccountAddress(account.address)),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<OrangeNetworkMark>(
              find.descendant(
                of: importedRow,
                matching: find.byType(OrangeNetworkMark),
              ),
            )
            .chain,
        chain,
      );
      expect(
        find.descendant(
          of: importedRow,
          matching: find.byIcon(Icons.check_circle),
        ),
        findsOneWidget,
      );
      final groups = walletAccountGroups(service, 'Unnamed');
      // The selected signer is restored on startup without an explicit focus.
      expect(service.focusedWalletAccountId, isNull);
      expect(
        focusedAdditionalWalletAccount(
          service,
          activeWalletGroup(service, groups),
        ),
        account,
      );

      await tester.tap(walletRow);
      await tester.pumpAndSettle();
      expect(
        focusedAdditionalWalletAccount(
          service,
          activeWalletGroup(service, groups),
        ),
        isNull,
      );
      await tester.tap(find.text('Open accounts'));
      await tester.pumpAndSettle();
      await tester.tap(importedRow);
      await tester.pumpAndSettle();
      expect(service.focusedWalletAccountId, account.id);
      expect(service.libwallet.currentNetwork?.chainId, chainId);
      expect(opened, 1);
      expect(find.byType(AccountSwitcherSheet), findsNothing);
    });
  }

  testWidgets(
    'sidebar keeps derived and attached accounts visible without an expander',
    (tester) async {
      Wallet fixture(String id, String name) => Wallet(
        id: id,
        name: name,
        curve: 'ed25519',
        threshold: 1,
        gen: 0,
        pubkey: '',
        chaincode: '',
        created: DateTime.utc(2026),
        modified: DateTime.utc(2026),
        keys: const [],
      );
      const imported = UnifiedAccount(
        backend: AccountBackend.inapp,
        chain: 'ethereum',
        address: '0xabcdef1234567890',
        label: 'Imported ETH',
        accountName: 'Imported ETH',
        walletId: 'attached',
        accountId: 'imported-eth',
        isMainWalletContext: true,
      );
      var opened = 0;
      final service = await _open(
        tester,
        accounts: [..._accounts, imported],
        wallets: {
          'wallet': fixture('wallet', 'Main wallet'),
          'attached': fixture('attached', 'Imported ETH'),
        },
        attachedWalletParents: {'attached': 'wallet'},
        onOpenWallet: () => opened++,
      );
      expect(find.byIcon(Icons.expand_more), findsNothing);
      expect(find.byIcon(Icons.expand_less), findsNothing);
      expect(find.text('Account 2'), findsOneWidget);
      expect(find.text('Imported ETH'), findsOneWidget);
      for (final account in [_accounts.last, imported]) {
        final row = find.byKey(
          ValueKey('account-switcher-account-${account.id}'),
        );
        expect(
          find.descendant(
            of: row,
            matching: find.text(abbreviateAccountAddress(account.address)),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<OrangeNetworkMark>(
                find.descendant(
                  of: row,
                  matching: find.byType(OrangeNetworkMark),
                ),
              )
              .chain,
          account.chain,
        );
      }
      await tester.tap(find.text('Imported ETH'));
      await tester.pumpAndSettle();
      expect(service.focusedWalletAccountId, imported.id);
      expect(service.libwallet.currentNetwork?.chainId, '1');
      expect(opened, 1);
      expect(find.byType(AccountSwitcherSheet), findsNothing);

      await tester.tap(find.text('Open accounts'));
      await tester.pumpAndSettle();
      expect(find.text('Imported ETH'), findsOneWidget);
      await tester.tap(find.text('Main wallet'));
      await tester.pumpAndSettle();
      expect(service.focusedWalletAccountId, isNull);
    },
  );

  testWidgets('Receive opens the individual view for a derived account', (
    tester,
  ) async {
    final service = await _open(tester);
    await _openReceive(tester);
    final added = _accounts.last;
    final name = find.descendant(
      of: _receiveRow(added),
      matching: find.text('Account 2'),
    );
    await tester.ensureVisible(name);
    await tester.tap(name);
    await tester.pumpAndSettle();
    expect(service.focusedWalletAccountId, added.id);
    expect(service.libwallet.currentNetwork?.chainId, 'mainnet');
    expect(find.byType(ReceiveAccountsScreen), findsNothing);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.text('Open receive'), findsOneWidget);
  });

  testWidgets('Receive lists the six networks before named accounts', (
    tester,
  ) async {
    final service = await _open(tester);
    await _openReceive(tester);
    expect(find.byType(QrImageView), findsNothing);
    for (final account in _accounts.take(6)) {
      final row = _receiveRow(account);
      expect(
        find.descendant(
          of: row,
          matching: find.text(chainLabel(account.chain)),
        ),
        findsOneWidget,
      );
      final mark = tester.widget<OrangeNetworkMark>(
        find.descendant(of: row, matching: find.byType(OrangeNetworkMark)),
      );
      expect(mark.chain, account.chain);
      expect(
        find.descendant(
          of: row,
          matching: find.text(abbreviateAccountAddress(account.address)),
        ),
        findsOneWidget,
      );
    }
    final added = _accounts.last;
    expect(
      find.descendant(of: _receiveRow(added), matching: find.text('Account 2')),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(_receiveRow(added)).dy,
      greaterThan(tester.getTopLeft(_receiveRow(_accounts[5])).dy),
    );
    await tester.tap(find.text('Ethereum'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text(_accounts[1].address), findsOneWidget);
    expect(
      tester.widget<ReceiveScreen>(find.byType(ReceiveScreen)).account,
      same(_accounts[1]),
    );
    expect(service.selections, isEmpty);
  });

  testWidgets(
    'copy uses full addresses without opening QR or switching accounts',
    (tester) async {
      final copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final service = await _open(tester);
      await _openReceive(tester);
      for (final account in [_accounts.first, _accounts.last]) {
        final copy = find.byKey(ValueKey('receive-copy-${account.id}'));
        await tester.ensureVisible(copy);
        await tester.tap(copy);
        await tester.pumpAndSettle();
      }
      expect(copied, [_accounts.first.address, _accounts.last.address]);
      expect(find.byType(ReceiveAccountsScreen), findsOneWidget);
      expect(find.byType(QrImageView), findsNothing);
      expect(service.selections, isEmpty);
    },
  );
}
