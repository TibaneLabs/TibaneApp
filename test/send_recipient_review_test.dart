import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/wallet/send_screen.dart';
import 'package:tibaneapp/services/balances_store.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

const _to = 'HSYatVptUXtn4f5JeDBzRhceG5LoMnsL4CizfFjxS83y';
const _similar = 'HSYatVptUXtn4f5JeDBzRhceG5LoMnsL4CizfFjyS83y';
const _first = Warning(
  code: 'recipient_first_time',
  severity: 'info',
  message: 'First time',
);
const _newRecipient = RecipientCheck(
  address: _to,
  chain: 'solana',
  firstTime: true,
  historyCovered: true,
  warnings: [_first],
);

Future<AppLocalizations> _review(
  WidgetTester tester, {
  RecipientCheck? recipient,
  Locale locale = const Locale('en'),
  List<Warning> warnings = const [],
  double? amountPriceUsd,
  bool testNet = false,
}) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(640, 1136);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      theme: TibaneTheme.darkTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SendReviewSheet(
          to: _to,
          recipientName: 'gallery.sol',
          recipient: recipient,
          amountUi: 2,
          amountPriceUsd: amountPriceUsd,
          nativePriceUsd: 150,
          symbol: 'FLASH',
          decimals: 9,
          imageUrl: null,
          iconMint: 'flash',
          net: Network.fromJson({
            'Id': 'solana-mainnet',
            'Name': 'Solana',
            'Type': 'solana',
            'TestNet': testNet,
          }),
          sim: TransactionSimulation(
            chain: 'solana',
            willRevert: false,
            warnings: warnings,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(SendReviewSheet)).l10n;
}

class _Recipients extends Fake implements RecipientApi {
  final response = Completer<RecipientCheck>();
  (String, String?, String?)? destination;
  @override
  Future<RecipientCheck> check(
    String address, {
    String? chain,
    String? network,
    String? account,
  }) {
    destination = (address, network, account);
    return response.future;
  }
}

class _Client extends Fake implements LibwalletClient {
  @override
  final _Recipients recipients = _Recipients();
}

class _Backend extends LibwalletBackend {
  final client = _Client();
  @override
  Future<LibwalletClient> ensureClient() async => client;
  @override
  String accountId = 'source';
  @override
  final currentNetwork = Network.fromJson({'Id': 'sol', 'Type': 'solana'});
  @override
  Future<Network?> refreshCurrentNetwork() async => currentNetwork;
  @override
  Future<TransactionSimulation> simulateSend({
    required String to,
    required Amount amount,
    String? asset,
    MaxSendableResult? maxPlan,
  }) async => const TransactionSimulation(chain: 'solana', willRevert: false);
}

class _Wallet extends WalletService {
  @override
  final _Backend libwallet = _Backend();
  @override
  WalletKind get kind => WalletKind.inapp;
  @override
  String get publicKey => '11111111111111111111111111111111';
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
      'new recipient is shown once with the full address in $locale',
      (tester) async {
        final l10n = await _review(
          tester,
          recipient: _newRecipient,
          locale: locale,
          warnings: [_first],
        );
        expect(find.text('gallery.sol'), findsOneWidget);
        expect(find.text(_to), findsOneWidget);
        expect(find.text(l10n.sendRecipientFirstTime), findsOneWidget);
        expect(find.text(_first.message), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'distinguishes own account, contact, prior send and unknown history',
    (tester) async {
      for (final (fields, label) in [
        ({'isOwnAccount': true}, 'One of your accounts'),
        (
          {
            'isContact': true,
            'contact': {'name': 'Gallery'},
          },
          'Saved contact',
        ),
        ({'sentBefore': true}, 'Previously sent to this address'),
        (
          {'firstTime': true, 'historyCovered': false},
          'Recipient history unavailable. Check the full address.',
        ),
      ]) {
        final recipient = RecipientCheck.fromJson({
          'chain': 'solana',
          'address': _to,
          ...fields,
        });
        await _review(tester, recipient: recipient);
        expect(find.text(label), findsOneWidget);
        if (recipient.isContact) expect(find.text('Gallery'), findsOneWidget);
      }
    },
  );

  testWidgets(
    'local blocked list and lookalike results are visible before confirmation',
    (tester) async {
      final l10n = await _review(
        tester,
        recipient: const RecipientCheck(
          address: _to,
          chain: 'solana',
          denylisted: true,
          denylistLabel: 'Blocked by policy',
          lookalikes: [
            RecipientLookalike(address: _similar, source: 'contact'),
            RecipientLookalike(address: _similar, source: 'sent'),
          ],
        ),
        warnings: const [
          Warning(
            code: 'recipient_lookalike',
            severity: 'warn',
            message: 'Similar address',
          ),
        ],
      );
      expect(find.text(l10n.sendRecipientBlocked), findsOneWidget);
      expect(find.text('Blocked by policy'), findsOneWidget);
      expect(find.text(l10n.sendRecipientSimilarAddress), findsOneWidget);
      expect(find.text(_similar), findsOneWidget);
      expect(find.text('Similar address'), findsNothing);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'simulation can still block a payment when history is unavailable',
    (tester) async {
      final l10n = await _review(
        tester,
        warnings: const [
          Warning(
            code: 'recipient_denylisted',
            severity: 'block',
            message: 'Blocked',
          ),
        ],
      );
      expect(find.text(l10n.sendRecipientBlocked), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
    },
  );

  testWidgets('USD estimate uses only the selected asset quote on mainnet', (
    tester,
  ) async {
    final usd = find.byKey(const Key('send-review-amount-usd'));
    await _review(tester);
    expect(usd, findsNothing);
    await _review(tester, amountPriceUsd: 2.25);
    expect(tester.widget<Text>(usd).data, '≈ \$4.50');
    await _review(tester, amountPriceUsd: 2.25, testNet: true);
    expect(usd, findsNothing);
  });

  testWidgets('a changed source account invalidates the pending local check', (
    tester,
  ) async {
    final wallet = _Wallet();
    final balances = BalancesStore(wallet);
    addTearDown(wallet.dispose);
    addTearDown(wallet.libwallet.dispose);
    addTearDown(balances.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WalletService>.value(value: wallet),
          ChangeNotifierProvider<BalancesStore>.value(value: balances),
        ],
        child: MaterialApp(
          theme: TibaneTheme.darkTheme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const SendScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('send-recipient-input'));
    await tester.enterText(field, _to);
    await tester.enterText(find.byKey(const Key('send-amount-input')), '0.01');
    await tester.tap(find.text('Send'));
    await tester.pump();
    final lookup = wallet.libwallet.client.recipients;
    expect(lookup.destination, (_to, 'sol', 'source'));
    expect(tester.widget<TextField>(field).enabled, isFalse);
    wallet.libwallet.accountId = 'another-source';
    lookup.response.complete(_newRecipient);
    await tester.pumpAndSettle();
    expect(find.byType(SendReviewSheet), findsNothing);
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(lookup.destination, (_to, 'sol', 'another-source'));
    expect(find.byType(SendReviewSheet), findsOneWidget);
    expect(
      tester.widget<SendReviewSheet>(find.byType(SendReviewSheet)).recipient,
      _newRecipient,
    );
  });
}
