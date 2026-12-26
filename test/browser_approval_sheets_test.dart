import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/browser/approval_sheets.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart'
    show abbreviateAccountAddress;
import 'package:tibaneapp/theme/tibane_theme.dart';

const _origin = 'https://gallery.example';
const _account = '0x1111111111111111111111111111111111111111';
const _recipient = '0x2222222222222222222222222222222222222222';

Future<BuildContext> _screen(WidgetTester tester, Locale locale) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(750, 1624);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      theme: TibaneTheme.darkTheme,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(),
    ),
  );
  return tester.element(find.byType(Scaffold));
}

Future<void> _choose(WidgetTester tester, String label) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('connection shows the site and selected account in $locale', (
      tester,
    ) async {
      final context = await _screen(tester, locale);
      final l10n = context.l10n;
      final result = showConnectSheet(
        context,
        host: _origin,
        accountAddress: _account,
      );
      await tester.pumpAndSettle();
      expect(find.text(_origin), findsOneWidget);
      expect(find.text(_account), findsOneWidget);
      expect(find.text(l10n.actionConnect), findsOneWidget);
      await _choose(tester, l10n.actionReject);
      expect(await result, isFalse);
    });

    testWidgets('typed message separates domain and signed fields in $locale', (
      tester,
    ) async {
      final context = await _screen(tester, locale);
      final l10n = context.l10n;
      final request =
          PendingRequest.fromJson({
                'Type': 'message_sign',
                'Host': _origin,
                'Value': {
                  'method': 'eth_signTypedData_v4',
                  'structuredPrimaryType': 'Greeting',
                  'structuredDomain': {'name': 'Gallery', 'chainId': 1},
                  'structuredData': {
                    'message': {'text': 'Welcome to the gallery'},
                  },
                },
              })
              as MessageSignRequest;
      final result = showMessageSignSheet(
        context,
        req: request,
        accountAddress: _account,
      );
      await tester.pumpAndSettle();
      expect(find.text(_origin), findsOneWidget);
      expect(find.text(_account), findsOneWidget);
      expect(find.text('Greeting'), findsOneWidget);
      final domain = find.text('chainId: 1', findRichText: true);
      final message = find.text(
        'text: Welcome to the gallery',
        findRichText: true,
      );
      final domainTitle = find.text(l10n.browserApprovalDomain.toUpperCase());
      final messageTitle = find.text(l10n.browserApprovalMessage.toUpperCase());
      double top(Finder item) => tester.getTopLeft(item).dy;
      expect(top(domainTitle), lessThan(top(domain)));
      expect(top(domain), lessThan(top(messageTitle)));
      expect(top(messageTitle), lessThan(top(message)));
      await _choose(tester, l10n.actionSign);
      expect(await result, isTrue);
    });

    testWidgets(
      'transaction shows effects, fee and simulation outcome in $locale',
      (tester) async {
        final context = await _screen(tester, locale);
        final l10n = context.l10n;
        final request =
            PendingRequest.fromJson({
                  'Type': 'transaction_sign',
                  'Host': _origin,
                  'Value': {
                    'networkName': 'Ethereum',
                    'decodedMethod': 'native_transfer',
                    'effects': [
                      {
                        'type': 'native_transfer',
                        'to': _recipient,
                        'amount': '123456789',
                      },
                    ],
                    'feeAmount': '21000000000000',
                    'feeDecimals': 18,
                    'feeSymbol': 'ETH',
                    'simulated': true,
                    'willRevert': true,
                    'revertReason': 'Insufficient balance',
                  },
                })
                as TransactionSignRequest;
        final result = showTransactionSignSheet(
          context,
          req: request,
          payload: Uint8List(0),
          accountAddress: _account,
        );
        await tester.pumpAndSettle();
        for (final text in [
          _origin,
          abbreviateAccountAddress(_account),
          'Ethereum',
          _recipient,
          '123456789',
          '0.000021 ETH',
          'Insufficient balance',
        ]) {
          expect(find.text(text), findsOneWidget);
        }
        final approve = find.widgetWithText(FilledButton, l10n.actionApprove);
        expect(tester.widget<FilledButton>(approve).onPressed, isNull);
        await _choose(tester, l10n.actionReject);
        expect(await result, isFalse);
      },
    );
  }
}
