import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/constants/solana_constants.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/send_screen.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/token_icon.dart';
import 'package:tibaneapp/widgets/token_picker_tile.dart';

const _recipient = '9Geyod8NY1iizHWuyghULybsk4WzE3B3PdBToQQmWPXs';

Network _network(NetworkType type, String symbol, {bool testNet = false}) =>
    Network(
      id: type.name,
      type: type,
      chainId: switch (type) {
        NetworkType.evm => '1',
        NetworkType.solana => 'mainnet',
        _ => type.name,
      },
      name: type == NetworkType.solana ? 'Solana' : symbol,
      rpc: '',
      currencySymbol: symbol,
      currencyDecimals: type == NetworkType.evm ? 18 : 9,
      blockExplorer: '',
      testNet: testNet,
      priority: 0,
      created: DateTime.utc(2026),
      updated: DateTime.utc(2026),
    );

Future<void> _pump(
  WidgetTester tester, {
  required TransactionSimulation simulation,
  String language = 'en',
  Size size = const Size(393, 852),
  NetworkType networkType = NetworkType.solana,
  String currency = 'SOL',
  String token = 'SOL',
  String? recipientName,
  double? nativePriceUsd,
  Future<double?>? nativeSpotQuote,
  bool testNet = false,
}) async {
  tester.view.physicalSize = size * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      theme: TibaneTheme.darkTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showModalBottomSheet<bool>(
              context: context,
              isScrollControlled: true,
              builder: (_) => SendReviewSheet(
                to: _recipient,
                recipientName: recipientName,
                amountUi: 0.008927781,
                symbol: token,
                decimals: 9,
                imageUrl: null,
                iconMint: token == 'SOL' ? wsolMint : '',
                net: _network(networkType, currency, testNet: testNet),
                sim: simulation,
                nativePriceUsd: nativePriceUsd,
                nativeSpotQuote: nativeSpotQuote,
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final (type, ticker, logo) in [
    (NetworkType.solana, 'SOL', 'sol'),
    (NetworkType.evm, 'ETH', 'ethereum'),
    (NetworkType.bitcoin, 'BTC', 'bitcoin'),
    (NetworkType.bitcoin, 'BCH', 'bitcoin-cash'),
    (NetworkType.bitcoin, 'DOGE', 'dogecoin'),
    (NetworkType.bitcoin, 'LTC', 'litecoin'),
  ]) {
    testWidgets('send review renders the bundled $ticker logo', (tester) async {
      await _pump(
        tester,
        token: ticker,
        currency: ticker,
        networkType: type,
        simulation: TransactionSimulation(chain: type.name, willRevert: false),
      );
      final smallLogo = find.byKey(const Key('send-review-network-logo'));
      expect(
        tester.widget<TokenIcon>(smallLogo).assetPath,
        'assets/icons/$logo.png',
      );
      final clip = tester.widget<ClipRRect>(
        find.descendant(of: smallLogo, matching: find.byType(ClipRRect)),
      );
      expect(clip.borderRadius, BorderRadius.circular(11));
      expect(find.byType(VerifiedTokenBadge), findsOneWidget);
    });
  }

  testWidgets('BTC fee shows a muted USD approximation underneath', (
    tester,
  ) async {
    await _pump(
      tester,
      token: 'BTC',
      currency: 'BTC',
      networkType: NetworkType.bitcoin,
      nativePriceUsd: 100000,
      simulation: TransactionSimulation(
        chain: 'bitcoin',
        willRevert: false,
        fee: Amount(BigInt.from(846), 8),
      ),
    );
    final native = find.byKey(const Key('send-review-network-fee'));
    final usd = find.byKey(const Key('send-review-network-fee-usd'));
    expect(tester.widget<Text>(native).data, '0.00000846 BTC');
    final text = tester.widget<Text>(usd);
    expect(text.data, '≈ \$0.85');
    expect(text.style?.color, TibaneColors.textMuted);
    expect(
      tester.getTopLeft(usd).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(native).dy),
    );
    expect(
      tester.getTopRight(usd).dx,
      closeTo(tester.getTopRight(native).dx, .01),
    );
  });

  testWidgets(
    'a late SOL quote shows a sub-cent fee without rounding to zero',
    (tester) async {
      final quote = Completer<double?>();
      await _pump(
        tester,
        token: 'USDC',
        nativeSpotQuote: quote.future,
        simulation: TransactionSimulation(
          chain: 'solana',
          willRevert: false,
          fee: Amount(BigInt.from(5000), 9),
        ),
      );
      expect(find.text('0.000005 SOL'), findsOneWidget);
      expect(
        find.byKey(const Key('send-review-network-fee-usd')),
        findsNothing,
      );
      quote.complete(150);
      await tester.pumpAndSettle();
      expect(find.text('< \$0.01'), findsOneWidget);
    },
  );

  testWidgets('does not display mainnet USD values for testnet fees', (
    tester,
  ) async {
    await _pump(
      tester,
      testNet: true,
      nativePriceUsd: 150,
      simulation: TransactionSimulation(
        chain: 'solana',
        willRevert: false,
        fee: Amount(BigInt.from(5000), 9),
      ),
    );
    expect(find.text('0.000005 SOL'), findsOneWidget);
    expect(find.byKey(const Key('send-review-network-fee-usd')), findsNothing);
  });

  testWidgets('hides token-account advisory but shows blocking warnings', (
    tester,
  ) async {
    await _pump(
      tester,
      simulation: TransactionSimulation.fromJson({
        'chain': 'solana',
        'warnings': [
          {
            'code': 'recipient_new_account',
            'severity': 'warn',
            'message': 'Recipient needs a token account.',
          },
          {
            'code': 'test_block',
            'severity': 'block',
            'message': 'This transfer is blocked.',
          },
        ],
      }),
    );
    expect(find.text('Recipient needs a token account.'), findsNothing);
    expect(find.text('This transfer is blocked.'), findsOneWidget);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(SendReviewSheet)),
    );
    final confirm = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text(l10n.sendCannotSend),
        matching: find.byType(FilledButton),
      ),
    );
    expect(confirm.onPressed, isNull);
  });

  for (final language in ['en', 'pt', 'fr', 'ja']) {
    for (final size in [const Size(375, 667), const Size(393, 852)]) {
      testWidgets('review typography and fee fit $language at $size', (
        tester,
      ) async {
        await _pump(
          tester,
          language: language,
          size: size,
          simulation: TransactionSimulation(
            chain: 'solana',
            willRevert: false,
            fee: Amount(BigInt.from(5000), 9),
          ),
        );
        final context = tester.element(find.byType(SendReviewSheet));
        final l10n = AppLocalizations.of(context);
        expect(
          tester
              .widget<Text>(find.text(l10n.sendReviewSubtitle))
              .style!
              .fontSize,
          closeTo(14.95, 0.001),
        );
        expect(
          tester.widget<Text>(find.text(l10n.labelTo)).style!.fontSize,
          closeTo(16.9, 0.001),
        );
        expect(
          tester.widget<Text>(find.text(_recipient)).style!.fontSize,
          closeTo(18.6875, 0.001),
        );
        expect(
          tester.widget<Text>(find.text(_recipient)).style!.fontWeight,
          FontWeight.w500,
        );
        expect(find.text(l10n.sendRecipientPill), findsNothing);
        expect(find.text('0.000005 SOL'), findsOneWidget);
        final fee = find.byKey(const Key('send-review-network-fee'));
        await tester.ensureVisible(fee);
        await tester.pumpAndSettle();
        final feeLabel = find.text(l10n.sendEstimatedNetworkFee);
        expect(
          tester.getRect(feeLabel).right,
          lessThanOrEqualTo(tester.getRect(fee).left),
        );
        await tester.ensureVisible(find.text(l10n.actionConfirm));
        await tester.pumpAndSettle();
        final confirm = tester.widget<FilledButton>(
          find.ancestor(
            of: find.text(l10n.actionConfirm),
            matching: find.byType(FilledButton),
          ),
        );
        expect(confirm.onPressed, isNotNull);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Token-2022 review separates the deduction, net and SOL fee', (
    tester,
  ) async {
    await _pump(
      tester,
      token: 'FLASH',
      simulation: TransactionSimulation(
        chain: 'solana',
        willRevert: false,
        fee: Amount(BigInt.from(12345), 9),
        transferFee: Amount(BigInt.from(1), 9),
        recipientAmount: Amount(BigInt.from(8927780), 9),
      ),
    );
    expect(find.text('0.008927781 FLASH'), findsOneWidget);
    expect(find.text('0.000000001 FLASH'), findsOneWidget);
    expect(find.text('0.00892778 FLASH'), findsOneWidget);
    expect(find.text('0.000012345 SOL'), findsOneWidget);
  });

  for (final currency in ['BTC', 'BCH', 'LTC', 'DOGE', 'ETH']) {
    testWidgets('review shows the official fee in $currency', (tester) async {
      final evm = currency == 'ETH';
      await _pump(
        tester,
        token: evm ? 'USDC' : currency,
        currency: currency,
        networkType: evm ? NetworkType.evm : NetworkType.bitcoin,
        simulation: TransactionSimulation.fromJson({
          'chain': evm ? 'evm' : 'bitcoin',
          'fee': {'v': evm ? '21000000000001' : '1234', 'e': evm ? 18 : 8},
        }),
      );
      expect(
        find.text(evm ? '0.000021000000000001 ETH' : '0.00001234 $currency'),
        findsOneWidget,
      );
    });
  }

  testWidgets('missing fee is unavailable, not zero or a gas-unit amount', (
    tester,
  ) async {
    await _pump(
      tester,
      token: 'ETH',
      currency: 'ETH',
      networkType: NetworkType.evm,
      nativePriceUsd: 3000,
      simulation: const TransactionSimulation(
        chain: 'evm',
        willRevert: false,
        gasEstimate: 21000,
      ),
    );
    expect(find.text('Unavailable'), findsOneWidget);
    expect(find.text('0 ETH'), findsNothing);
    expect(find.textContaining('21000'), findsNothing);
    expect(find.byKey(const Key('send-review-network-fee-usd')), findsNothing);
  });

  testWidgets('resolved name remains visible without a recipient pill', (
    tester,
  ) async {
    await _pump(
      tester,
      recipientName: 'recipient.sol',
      simulation: const TransactionSimulation(
        chain: 'solana',
        willRevert: true,
      ),
    );
    expect(find.text('recipient.sol'), findsOneWidget);
    expect(find.text(_recipient), findsOneWidget);
    expect(find.text('Recipient'), findsNothing);
    await tester.ensureVisible(find.text('Cannot send'));
    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Cannot send'),
        matching: find.byType(FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
  });
}
