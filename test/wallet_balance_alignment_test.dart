import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart' show Network, NetworkType, Asset;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibaneapp/constants/solana_constants.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/wallet_dashboard.dart';
import 'package:tibaneapp/services/balances_store.dart';
import 'package:tibaneapp/services/jupiter_service.dart';
import 'package:tibaneapp/services/uk_compliance_service.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/tibane_card.dart';
import 'package:tibaneapp/widgets/token_picker_tile.dart';

class _Backend extends LibwalletBackend {
  String chainId = 'mainnet';
  final catalogRequests = <String?>[];

  @override
  Future<List<TokenSearchResult>> searchCuratedTokens(
    String query, {
    String? network,
    int limit = 20,
  }) async {
    if (network != 'solana.mainnet' || query != 'Chief') return [];
    return [
      TokenSearchResult(
        mint: chiefPussyMint,
        name: 'Tibanne Thecat',
        symbol: 'ChiefPussy',
      ),
    ];
  }

  @override
  Future<Set<String>> verifiedCuratedTokenAddresses({String? network}) async {
    catalogRequests.add(network);
    return network == 'solana.mainnet' ? {wsolMint, chiefPussyMint} : {};
  }

  @override
  Network? get currentNetwork => Network(
    id: 'solana',
    type: NetworkType.solana,
    chainId: chainId,
    name: 'Solana',
    rpc: '',
    currencySymbol: 'SOL',
    currencyDecimals: 9,
    blockExplorer: '',
    testNet: false,
    priority: 0,
    created: DateTime.utc(2026),
    updated: DateTime.utc(2026),
  );
}

class _Wallet extends WalletService {
  final backend = _Backend();
  void switchChain(String chainId) {
    backend.chainId = chainId;
    notifyListeners();
  }

  @override
  LibwalletBackend get libwallet => backend;
  @override
  List<Asset> get assets => const [];
  @override
  void dispose() {
    backend.dispose();
    super.dispose();
  }
}

class _Balances extends BalancesStore {
  final double change;
  final int nativeUnits;
  @override
  List<TokenHolding> holdings;

  _Balances(super.wallet, this.change, this.nativeUnits, this.holdings);

  void replaceHoldings(List<TokenHolding> next) {
    holdings = next;
    notifyListeners();
  }

  @override
  TokenHolding? get nativeSolHolding => TokenHolding(
    mint: 'SOL',
    symbol: 'SOL',
    name: 'Solana',
    balance: BigInt.from(nativeUnits),
    decimals: 9,
    uiBalance: nativeUnits / 1e9,
    priceUsd: 100,
    valueUsd: nativeUnits / 1e9 * 100,
    priceChange24h: change,
  );
}

Future<_Balances> _pumpDashboard(
  WidgetTester tester, {
  _Wallet? fixtureWallet,
  double change = 0,
  int nativeUnits = 1000000000,
  List<TokenHolding> holdings = const [],
}) async {
  final wallet = fixtureWallet ?? _Wallet();
  final balances = _Balances(wallet, change, nativeUnits, holdings);
  final compliance = UkComplianceService();
  addTearDown(wallet.dispose);
  addTearDown(balances.dispose);
  addTearDown(compliance.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<WalletService>.value(value: wallet),
        ChangeNotifierProvider<BalancesStore>.value(value: balances),
        ChangeNotifierProvider<UkComplianceService>.value(value: compliance),
      ],
      child: MaterialApp(
        theme: TibaneTheme.darkTheme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: WalletDashboard()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return balances;
}

TokenHolding _chiefPussy(int raw, {double? valueUsd}) => TokenHolding(
  mint: chiefPussyMint,
  symbol: 'ChiefPussy',
  name: 'Tibanne Thecat',
  balance: BigInt.from(raw),
  decimals: 6,
  uiBalance: raw / 1e6,
  valueUsd: valueUsd,
);

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('balance privacy masks wallet amounts and persists on reopen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final holdings = [_chiefPussy(2000000, valueUsd: 4.25)];
    await _pumpDashboard(tester, holdings: holdings, change: 8);
    final headline = find.byKey(const Key('wallet-total-balance'));
    final headlineTap = tester.widget<InkWell>(headline);
    expect(headlineTap.splashFactory, NoSplash.splashFactory);
    expect(headlineTap.highlightColor, Colors.transparent);
    final faces = find.byKey(const Key('wallet-hidden-balance-faces'));
    final search = find.byKey(const Key('wallet-token-search'));
    final token = find.byKey(ValueKey('wallet-coin-$chiefPussyMint'));
    final originalPositions = [
      headline,
      search,
      token,
    ].map(tester.getRect).toList();
    expect(find.text(r'$104.25'), findsOneWidget);
    expect(find.text('1.0425 SOL'), findsOneWidget);
    expect(find.text(r'$4.25'), findsOneWidget);

    await tester.tap(headline);
    await tester.pumpAndSettle();
    expect(
      tester.widget<Row>(faces).children.length,
      9,
    ); // Five faces, four gaps.
    expect(find.bySemanticsLabel(r'$104.25'), findsNothing);
    expect(find.bySemanticsLabel('1.0425 SOL'), findsNothing);
    expect(find.bySemanticsLabel(r'$4.25'), findsNothing);
    expect(find.bySemanticsLabel('2.0000'), findsNothing);
    expect(
      find.descendant(of: token, matching: find.text('******')),
      findsNWidgets(2),
    );
    expect([headline, search, token].map(tester.getRect), originalPositions);

    await tester.pumpWidget(const SizedBox());
    await _pumpDashboard(tester, holdings: holdings);
    expect(faces, findsOneWidget);
    await tester.tap(headline);
    await tester.pumpAndSettle();
    expect(faces, findsNothing);
    expect(find.text(r'$104.25'), findsOneWidget);
    expect(find.text(r'$4.25'), findsOneWidget);
  });

  testWidgets(
    'coin list hides spam, supports overrides and isolates networks',
    (tester) async {
      final wallet = _Wallet();
      final holdings = [
        _chiefPussy(1000000, valueUsd: 2),
        TokenHolding(
          mint: 'test-spam-mint',
          symbol: 'DROP',
          name: 'Claim airdrop now',
          balance: BigInt.one,
          decimals: 0,
          uiBalance: 1,
        ),
      ];
      await _pumpDashboard(tester, fixtureWallet: wallet, holdings: holdings);
      final menu = find.byKey(const Key('wallet-hide-coins'));
      Finder checkbox(String mint) => find.descendant(
        of: find.byKey(ValueKey('wallet-coin-$mint')),
        matching: find.byType(Checkbox),
      );
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      expect(find.text('DROP'), findsNothing);
      expect(find.text('ChiefPussy'), findsOneWidget);
      expect(find.text('Hide coins (1)'), findsOneWidget);
      await tap(menu);
      final spam = checkbox('test-spam-mint');
      final chief = checkbox(chiefPussyMint);
      expect(tester.widget<Checkbox>(spam).value, isTrue);
      expect(tester.widget<Checkbox>(chief).value, isFalse);
      await tap(spam);
      await tap(chief);
      expect(find.text('Hide coins (1)'), findsOneWidget);
      await tap(menu);
      expect(find.text('DROP'), findsOneWidget);
      expect(find.text('ChiefPussy'), findsNothing);
      expect(find.text(r'$102.00'), findsOneWidget);

      wallet.switchChain('devnet');
      await tester.pumpAndSettle();
      expect(find.text('DROP'), findsNothing);
      expect(find.text('ChiefPussy'), findsOneWidget);
      wallet.switchChain('mainnet');
      await tester.pumpAndSettle();
      expect(find.text('DROP'), findsOneWidget);
      expect(find.text('ChiefPussy'), findsNothing);
    },
  );

  testWidgets('wallet search opens focused and finds a token by ticker', (
    tester,
  ) async {
    await _pumpDashboard(tester);
    final search = find.byKey(const Key('wallet-token-search'));
    await tester.ensureVisible(search);
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(find.byType(TextField), 'Chief');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('Tibanne Thecat'), findsOneWidget);
  });
  testWidgets('wallet badges follow the active catalog and exact mint', (
    tester,
  ) async {
    final wallet = _Wallet();
    final holdings = [
      _chiefPussy(1000000),
      TokenHolding(
        mint: chiefPussyMint.toLowerCase(),
        symbol: 'FAKE',
        name: 'Tibanne Thecat',
        balance: BigInt.from(1000000),
        decimals: 6,
        uiBalance: 1,
      ),
    ];
    final balances = await _pumpDashboard(
      tester,
      fixtureWallet: wallet,
      holdings: holdings,
    );
    Finder badgeFor(String symbol) => find.descendant(
      of: find.ancestor(
        of: find.text(symbol),
        matching: find.byType(TibaneCard),
      ),
      matching: find.byType(VerifiedTokenBadge),
    );

    expect(badgeFor('SOL'), findsOneWidget);
    expect(badgeFor('ChiefPussy'), findsOneWidget);
    expect(find.text('FAKE'), findsOneWidget);
    expect(badgeFor('FAKE'), findsNothing);
    balances.replaceHoldings([...holdings]);
    await tester.pumpAndSettle();
    expect(wallet.backend.catalogRequests, ['solana.mainnet']);

    wallet.switchChain('devnet');
    await tester.pumpAndSettle();
    expect(wallet.backend.catalogRequests, ['solana.mainnet', 'solana.devnet']);
    expect(find.text('ChiefPussy'), findsOneWidget);
    expect(find.byType(VerifiedTokenBadge), findsNothing);
  });

  testWidgets('portfolio hides zero tokens and insignificant residuals', (
    tester,
  ) async {
    final balances = await _pumpDashboard(
      tester,
      nativeUnits: 0,
      holdings: [_chiefPussy(1000000, valueUsd: 0.02)],
    );
    final token = find.text('ChiefPussy');
    expect(token, findsOneWidget);

    balances.replaceHoldings([_chiefPussy(1, valueUsd: 0.00000002)]);
    await tester.pumpAndSettle();
    expect(token, findsNothing);
    expect(balances.holdings.single.balance, BigInt.one);

    balances.replaceHoldings([_chiefPussy(0)]);
    await tester.pumpAndSettle();
    expect(token, findsNothing);
    expect(find.text('SOL'), findsOneWidget);
  });

  testWidgets('tiny tokens with material or unknown USD value stay visible', (
    tester,
  ) async {
    final balances = await _pumpDashboard(
      tester,
      holdings: [_chiefPussy(1, valueUsd: 0.10)],
    );
    expect(find.text('ChiefPussy'), findsOneWidget);
    expect(find.text('<0.0001'), findsOneWidget);

    balances.replaceHoldings([_chiefPussy(1)]);
    await tester.pumpAndSettle();
    expect(find.text('ChiefPussy'), findsOneWidget);
    expect(find.text('<0.0001'), findsOneWidget);

    balances.replaceHoldings([_chiefPussy(100, valueUsd: 0)]);
    await tester.pumpAndSettle();
    expect(find.text('ChiefPussy'), findsOneWidget);
    expect(find.text('0.0001'), findsOneWidget);
  });

  for (final change in [-5.36, 10.0]) {
    for (final width in [320.0, 393.0]) {
      testWidgets(
        'whole PnL is 3 px left of SOL center at $width, change $change',
        (tester) async {
          tester.view.physicalSize = Size(width * 2, 1704);
          tester.view.devicePixelRatio = 2;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await _pumpDashboard(tester, change: change);
          final sol = find.text('1.0000 SOL');
          final pnl = find.byKey(const Key('wallet-pnl-content'));
          final pill = find.descendant(
            of: pnl,
            matching: find.byType(Container),
          );
          final amount = find.descendant(
            of: pnl,
            matching: find.textContaining(RegExp(r'^\$[0-9.,]+$')),
          );
          final percent = find.descendant(
            of: pnl,
            matching: find.textContaining(RegExp(r'^[+-][0-9.]+%$')),
          );
          final total = find.byKey(const Key('wallet-total-balance'));
          final totalText = tester.widget<Text>(
            find.descendant(of: total, matching: find.byType(Text)),
          );
          expect(
            totalText.style!.fontSize,
            closeTo(
              Theme.of(
                    tester.element(total),
                  ).textTheme.displaySmall!.fontSize! *
                  1.38 *
                  1.15,
              0.001,
            ),
          );
          expect(
            tester.getTopLeft(sol).dy - tester.getBottomLeft(total).dy,
            closeTo(0, 0.01),
          );
          expect(sol, findsOneWidget);
          expect(amount, findsOneWidget);
          expect(percent, findsOneWidget);
          expect(find.descendant(of: pill, matching: amount), findsOneWidget);
          expect(find.descendant(of: pill, matching: percent), findsNothing);
          final amountStyle = tester.widget<Text>(amount).style!;
          expect(amountStyle.fontSize, 12);
          expect(amountStyle.fontWeight, FontWeight.w700);
          expect(
            amountStyle.fontFamily,
            GoogleFonts.dmSans(fontWeight: FontWeight.w700).fontFamily,
          );
          expect(tester.widget<Text>(percent).style!.fontSize, 11);
          expect(
            tester.widget<Text>(percent).style!.fontWeight,
            FontWeight.w800,
          );
          expect(
            tester.getCenter(pnl).dx,
            closeTo(tester.getCenter(sol).dx - 3, 0.01),
          );
          expect(
            tester.getTopRight(pill).dx,
            lessThan(tester.getTopLeft(percent).dx),
          );
          expect(
            tester.getTopLeft(percent).dy,
            greaterThan(tester.getBottomLeft(sol).dy),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
