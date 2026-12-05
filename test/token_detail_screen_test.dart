import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/constants/solana_constants.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/models/staking_pool.dart';
import 'package:tibaneapp/models/token_account.dart';
import 'package:tibaneapp/screens/fee_sharing_screen.dart';
import 'package:tibaneapp/screens/staking/staking_detail_screen.dart';
import 'package:tibaneapp/screens/token_detail_screen.dart';
import 'package:tibaneapp/services/chiefstaker_api.dart';
import 'package:tibaneapp/services/jupiter_service.dart';
import 'package:tibaneapp/services/rpc_service.dart';
import 'package:tibaneapp/services/uk_compliance_service.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/wallet_portfolio.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/gradient_button.dart';
import 'package:tibaneapp/widgets/tibane_card.dart';
import 'package:tibaneapp/widgets/token_icon.dart';
import 'package:tibaneapp/widgets/token_picker_tile.dart';

class _VerifiedBackend extends LibwalletBackend {
  @override
  Future<Set<String>> verifiedCuratedTokenAddresses({String? network}) async =>
      network == 'solana.mainnet' ? {chiefPussyMint} : {};
}

class _Wallet extends WalletService {
  @override
  final libwallet = _VerifiedBackend();

  @override
  void dispose() {
    libwallet.dispose();
    super.dispose();
  }
}

class _Rpc extends RpcService {
  _Rpc() : super.real();

  int? holderLimit;

  @override
  Future<TokenMetadata?> getAssetFromModChain(String mint) async =>
      TokenMetadata(
        mint: mint,
        name: 'Tibanne Thecat',
        symbol: 'ChiefPussy',
        pricePerToken: 0.00016272,
        supply: BigInt.from(969900000000000),
      );

  @override
  Future<List<TokenHolder>> getTopHolders(String mint, {int limit = 10}) async {
    holderLimit = limit;
    return List.generate(
      10,
      (i) =>
          TokenHolder(address: 'holder-$i', amount: BigInt.one, percentage: 1),
    ).take(limit).toList();
  }

  @override
  Future<Uint8List?> getSharingConfig(String mint) async => null;
}

class _Pools extends ChiefStakerApi {
  _Pools() : super.real();

  @override
  Future<StakingPool?> getByMint(String mint) async => StakingPool.fromApi({
    'Mint': mint,
    'Pool_Address': 'test-pool',
    'Name': 'Tibanne Thecat',
  });
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final (chain, units, price, amountLabel, usdLabel, priceLabel) in [
    ('bitcoin', 10000, 50800.0, '0.00010', r'$5.08', r'$50,800.00'),
    ('ethereum', 5000000000000000, 2300.0, '0.0050', r'$11.50', r'$2,300.00'),
  ]) {
    testWidgets(
      '$chain details keep the wallet precision and group USD prices',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final wallet = _Wallet();
        final compliance = UkComplianceService();
        addTearDown(wallet.dispose);
        addTearDown(compliance.dispose);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<WalletService>.value(value: wallet),
              ChangeNotifierProvider<UkComplianceService>.value(
                value: compliance,
              ),
            ],
            child: MaterialApp(
              locale: const Locale('en'),
              theme: TibaneTheme.darkTheme,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: TokenDetailScreen.native(
                holding: portfolioNativeHolding(
                  chain,
                  balance: BigInt.from(units),
                  price: price,
                  change: 3.45,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final amount = find.text(amountLabel);
        final usd = find.text(usdLabel);
        final pill = find.text('+3.45%');
        final priceText = find.text(priceLabel);
        expect(amount, findsOneWidget);
        expect(usd, findsOneWidget);
        expect(pill, findsOneWidget);
        expect(priceText, findsOneWidget);
        expect(
          tester.getRect(amount).right,
          lessThan(tester.getRect(usd).left),
        );
        expect(tester.getRect(usd).right, lessThan(tester.getRect(pill).left));
        expect(
          tester.widget<Text>(usd).style!.fontSize!,
          lessThan(tester.widget<Text>(priceText).style!.fontSize!),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'token info shows market stats and routes Fee Sharing via staking',
    (tester) async {
      tester.view.physicalSize = const Size(786, 1704);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final rpc = _Rpc();
      RpcService.testInstance = rpc;
      ChiefStakerApi.testInstance = _Pools();
      addTearDown(() {
        RpcService.testInstance = null;
        ChiefStakerApi.testInstance = null;
      });
      final wallet = _Wallet();
      final compliance = UkComplianceService();
      addTearDown(wallet.dispose);
      addTearDown(compliance.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<WalletService>.value(value: wallet),
            ChangeNotifierProvider<UkComplianceService>.value(
              value: compliance,
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            theme: TibaneTheme.darkTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: TokenDetailScreen(
              mint: chiefPussyMint,
              initialHolding: TokenHolding(
                mint: chiefPussyMint,
                symbol: 'ChiefPussy',
                name: 'Tibanne Thecat',
                balance: BigInt.from(12320000000000),
                decimals: 6,
                uiBalance: 12320000,
                priceChange24h: -2.5,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(rpc.holderLimit, 5);
      expect(find.text('#5'), findsOneWidget);
      expect(find.text('#6'), findsNothing);
      final viewHolders = find.widgetWithText(
        SecondaryButton,
        'View all holders',
      );
      expect(tester.widget<SecondaryButton>(viewHolders).icon, isNull);
      expect(find.text('Fee Sharing'), findsNothing);
      expect(
        tester.widget<TokenIcon>(find.byType(TokenIcon)).useOnlyProvidedImage,
        isTrue,
      );
      expect(
        tester.widget<Text>(find.text(r'$ChiefPussy')).style!.color,
        TibaneColors.textMuted,
      );
      expect(
        tester.widget<Text>(find.text('DRtvT...hpump')).style!.color,
        TibaneColors.orange,
      );
      expect(
        tester.widget<Icon>(find.byIcon(Icons.copy)).color,
        TibaneColors.orange,
      );

      final cap = find.text('MARKET CAP');
      final price = find.text('PRICE');
      expect(find.text('SUPPLY'), findsNothing);
      expect(find.text('969.9M'), findsNothing);
      expect(tester.getTopLeft(cap).dx, lessThan(tester.getTopLeft(price).dx));
      expect(tester.getTopLeft(cap).dy, tester.getTopLeft(price).dy);
      for (final title in ['BALANCE', 'MARKET CAP', 'PRICE', 'Staking Pool']) {
        final style = tester.widget<Text>(find.text(title)).style!;
        expect(style.fontSize, 15);
        expect(style.fontWeight, FontWeight.w600);
      }
      expect(
        tester.widget<Text>(find.text('TOP HOLDERS')).style!.fontSize,
        13.75,
      );
      expect(find.byIcon(Icons.account_balance), findsNothing);
      expect(tester.widget<Text>(find.text('#5')).style!.fontSize, 13.2);
      expect(tester.widget<Text>(find.text('holder-0')).style!.fontSize, 14.4);
      final percentage = tester.widget<Text>(find.text('1.00%').first).style!;
      expect(percentage.fontSize, 14.4);
      expect(percentage.fontWeight, FontWeight.w500);
      expect(
        tester.widget<Text>(find.text(r'$157.82K')).style!.color,
        TibaneColors.text,
      );
      final capCard = find.widgetWithText(TibaneCard, r'$157.82K');
      final balanceCard = find.widgetWithText(TibaneCard, 'BALANCE');
      expect(
        tester.getSize(balanceCard).height,
        tester.getSize(capCard).height,
      );
      expect(
        tester.getSize(balanceCard).width,
        greaterThan(tester.getSize(capCard).width),
      );
      final quantity = find.text('12.32M');
      final fiat = find.text(r'$2.00k');
      expect(
        tester.getTopLeft(quantity).dx,
        lessThan(tester.getTopLeft(fiat).dx),
      );
      expect(
        tester.widget<Text>(find.text('-2.50%')).style?.color,
        TibaneColors.error,
      );
      expect(find.byType(VerifiedTokenBadge), findsOneWidget);
      for (final value in [r'$157.82K', r'<$0.01']) {
        final card = find.widgetWithText(TibaneCard, value);
        expect(card, findsOneWidget);
        expect(tester.getSize(card), tester.getSize(capCard));
        expect(
          tester.widget<Text>(find.text(value)).style!.fontSize,
          closeTo(25.3, 0.01),
        );
      }
      expect(
        tester.getTopLeft(price).dy,
        lessThan(tester.getTopLeft(find.text(r'<$0.01')).dy),
      );
      expect(find.byIcon(Icons.attach_money), findsNothing);
      expect(find.byIcon(Icons.pie_chart), findsNothing);
      expect(tester.takeException(), isNull);

      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      final launchedUrls = <String>[];
      messenger.setMockMethodCallHandler(launcher, (call) async {
        expect(call.method, 'launch');
        launchedUrls.add(call.arguments['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
      await tester.ensureVisible(viewHolders);
      await tester.tap(viewHolders);
      await tester.pumpAndSettle();
      expect(find.text('Open Solscan?'), findsOneWidget);
      expect(launchedUrls, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(launchedUrls, isEmpty);

      await tester.tap(viewHolders);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(launchedUrls, [
        'https://solscan.io/token/$chiefPussyMint#holders',
      ]);

      await tester.ensureVisible(find.text('Staking Pool'));
      await tester.tap(find.text('Staking Pool'));
      await tester.pumpAndSettle();
      expect(find.byType(StakingDetailScreen), findsOneWidget);
      await tester.ensureVisible(find.text('Fee Sharing'));
      await tester.tap(find.text('Fee Sharing'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FeeSharingScreen>(find.byType(FeeSharingScreen)).mint,
        chiefPussyMint,
      );
    },
  );
}
