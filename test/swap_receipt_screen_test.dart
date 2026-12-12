import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/constants/solana_constants.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/swap_screen.dart';
import 'package:tibaneapp/services/rpc_service.dart';
import 'package:tibaneapp/services/swap_receipt_journal.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/token_icon.dart';

class _SolanaRpc extends RpcService {
  _SolanaRpc() : super.real();

  bool confirmed = false;

  @override
  Future<List<SolanaSignatureStatus>> getSignatureStatuses(
    List<String> signatures,
  ) async => [
    confirmed ? SolanaSignatureStatus.confirmed : SolanaSignatureStatus.pending,
  ];

  @override
  void dispose() {}
}

class _Wallet extends WalletService {
  bool confirmed = false;

  @override
  Future<SwapProviderStatus> swapOrderStatus(String orderId) async {
    expect(orderId, 'provider-order');
    return (
      txHash: confirmed ? 'example-confirmed-hash' : '',
      isSuccess: confirmed,
      isFailed: false,
    );
  }
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final solana in [true, false]) {
    testWidgets(
      'full swap receipt stays on screen through confirmation (Solana: $solana)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final rpc = _SolanaRpc();
        if (solana) RpcService.testInstance = rpc;
        addTearDown(() => RpcService.testInstance = null);
        final wallet = _Wallet();
        addTearDown(wallet.dispose);
        final symbol = solana ? 'SOL' : 'ETH';

        await tester.pumpWidget(
          ChangeNotifierProvider<WalletService>.value(
            value: wallet,
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: TibaneTheme.darkTheme,
              home: SwapReceiptScreen(
                receipt: SwapReceipt(
                  id: 'test-swap',
                  isSolana: solana,
                  hash: solana ? 'solana-example-transaction' : '',
                  orderId: solana ? '' : 'provider-order',
                ),
                scope: null,
                net: null,
                inputSymbol: symbol,
                outputSymbol: 'USDC',
                inputAmount: 1,
                outputAmount: 10,
                inputMint: solana ? wsolMint : 'native-eth',
                inputImageUrl: null,
                outputMint: 'test-usdc',
                outputImageUrl: null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Swap submitted'), findsOneWidget);
        expect(find.byIcon(Icons.schedule), findsOneWidget);
        expect(find.byType(TokenIcon), findsNWidgets(2));
        expect(find.text('1 $symbol'), findsOneWidget);
        expect(find.text('~10 USDC'), findsOneWidget);
        if (!solana) expect(find.text('Order ID'), findsOneWidget);

        rpc.confirmed = true;
        wallet.confirmed = true;
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(find.text('Swap submitted'), findsNothing);
        expect(find.text('Swap Complete'), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
        expect(find.byType(TokenIcon), findsNWidgets(2));
        expect(find.text('10 USDC'), findsOneWidget);
        expect(find.text('Back to home'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
