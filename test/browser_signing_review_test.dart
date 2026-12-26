import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/browser/approval_sheets.dart';
import 'package:tibaneapp/services/balances_store.dart';
import 'package:tibaneapp/services/wallet/unified_account.dart'
    show abbreviateAccountAddress;
import 'package:tibaneapp/theme/tibane_theme.dart';

const _account = '0x1111111111111111111111111111111111111111';
const _spender = '0x2222222222222222222222222222222222222222';
const _token = '0x3333333333333333333333333333333333333333';
const _origin = 'https://gallery.example';
const _network = {
  'Id': 'eth',
  'Type': 'evm',
  'ChainId': '1',
  'CurrencySymbol': 'ETH',
  'CurrencyDecimals': 18,
};

class _Balances extends ChangeNotifier implements BalancesStore {
  _Balances(this.assets);
  @override
  final List<Asset> assets;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<BuildContext> _screen(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  List<Asset> assets = const [],
}) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(720, 1280);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ChangeNotifierProvider<BalancesStore>.value(
      value: _Balances(assets),
      child: MaterialApp(
        theme: TibaneTheme.darkTheme,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(),
      ),
    ),
  );
  return tester.element(find.byType(Scaffold));
}

Future<bool> _message(
  BuildContext context,
  Map<String, dynamic> data, {
  String host = _origin,
}) => showMessageSignSheet(
  context,
  req:
      PendingRequest.fromJson({
            'Type': 'message_sign',
            'Host': host,
            'Value': data,
          })
          as MessageSignRequest,
  accountAddress: _account,
);

Future<bool> _transaction(
  BuildContext context,
  Map<String, dynamic> data, {
  Uint8List? payload,
}) => showTransactionSignSheet(
  context,
  req:
      PendingRequest.fromJson({
            'Type': 'transaction_sign',
            'Host': _origin,
            'Value': {'network': _network, 'networkName': 'Ethereum', ...data},
          })
          as TransactionSignRequest,
  payload: payload ?? Uint8List(0),
  accountAddress: _account,
);

Future<void> _decline(
  WidgetTester tester,
  String label,
  Future<bool> result,
) async {
  final reject = find.text(label);
  await tester.ensureVisible(reject);
  await tester.tap(reject);
  await tester.pumpAndSettle();
  expect(await result, isFalse);
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('Permit2 limits, deadline and review gate in $locale', (
      tester,
    ) async {
      final context = await _screen(tester, locale: locale);
      final l10n = context.l10n;
      final result = _message(context, {
        'method': 'eth_signTypedData_v4',
        'structuredPrimaryType': 'PermitBatch',
        'structuredDomain': {'name': 'Permit2', 'chainId': 1},
        'structuredData': {
          'message': {'spender': _spender, 'sigDeadline': '1893456000'},
        },
        'typedDataSummary': {
          'protocol': 'permit2_permit_batch',
          'spender': _spender,
          'deadline': '1893456000',
          'deadlineTime': '2030-01-01T00:00:00Z',
          'tokens': [
            {
              'token': _token,
              'amount': '1201000',
              'symbol': 'ABC',
              'decimals': 6,
              'expiration': '0',
            },
            {'token': _account, 'amount': '777', 'unlimited': true},
          ],
        },
      });
      await tester.pumpAndSettle();
      for (final text in [
        l10n.browserReviewSpender,
        _spender,
        '1.201 ABC',
        '777 ${l10n.browserReviewBaseUnits}',
        l10n.browserReviewUnlimited,
        l10n.browserReviewCurrentBlock,
        '2030-01-01T00:00:00Z',
        l10n.browserReviewScroll,
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      final sign = find.widgetWithText(FilledButton, l10n.actionSign);
      expect(tester.widget<FilledButton>(sign).onPressed, isNull);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -2200),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(sign).onPressed, isNotNull);
      await tester.tap(sign);
      await tester.pumpAndSettle();
      expect(await result, isTrue);
    });
  }

  testWidgets('Seaport shows both sides of an order and each recipient', (
    tester,
  ) async {
    final context = await _screen(tester);
    final l10n = context.l10n;
    final result = _message(context, {
      'method': 'eth_signTypedData_v4',
      'structuredData': {
        'message': {'offerer': _account},
      },
      'typedDataSummary': {
        'protocol': 'seaport_order',
        'offerer': _account,
        'offer': [
          {'token': _token, 'itemType': 'erc721', 'identifier': '804'},
        ],
        'consideration': [
          {
            'recipient': _spender,
            'startAmount': '41230',
            'endAmount': '29000',
            'decimals': 3,
            'symbol': 'ABC',
          },
        ],
      },
    });
    await tester.pumpAndSettle();
    for (final text in [
      l10n.browserReviewOrder,
      l10n.browserReviewOffer.toUpperCase(),
      '804',
      l10n.browserReviewPayment.toUpperCase(),
      '41.23 ABC',
      '29 ABC',
      _spender,
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    await _decline(tester, l10n.actionReject, result);
  });

  testWidgets(
    'WalletConnect shows unverified peer and complete binary message',
    (tester) async {
      final context = await _screen(tester);
      final l10n = context.l10n;
      final bytes = [...List.filled(132, 255), 1, 2, 3];
      final result = _message(context, {
        'method': 'personal_sign',
        'messageBytes': base64Encode(bytes),
        'claimedPeer': {'url': _origin},
        'warnings': [
          {'severity': 'block', 'message': 'Signing blocked'},
        ],
      }, host: 'wc:example');
      await tester.pumpAndSettle();
      expect(find.text('wc:example'), findsOneWidget);
      expect(find.text(l10n.wcProposalConnectingTo), findsOneWidget);
      expect(find.text(_origin), findsOneWidget);
      expect(find.textContaining('ff 01 02 03'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await _decline(tester, l10n.actionReject, result);
    },
  );

  testWidgets('approval shows spender and exact limit with gas details', (
    tester,
  ) async {
    final context = await _screen(tester);
    final l10n = context.l10n;
    final amount = ((BigInt.one << 256) - BigInt.one).toString();
    final result = _transaction(context, {
      'decodedMethod': 'erc20_approve',
      'decodedArgs': {'token': _token, 'spender': _spender, 'amount': amount},
      'effects': [
        {
          'type': 'erc20_approve',
          'token': _token,
          'to': _spender,
          'amount': amount,
        },
      ],
      'evmTransaction': {
        'gasLimit': 61234,
        'maxFeePerGas': '314',
        'maxPriorityFeePerGas': '41',
      },
    });
    await tester.pumpAndSettle();
    for (final text in [
      l10n.browserReviewUnlimited,
      l10n.browserReviewSpender,
      _spender,
      _token,
      '$amount ${l10n.browserReviewBaseUnits}',
      l10n.sendFeeUnavailable,
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    expect(find.text('61234'), findsNothing);
    final details = find.text(l10n.browserReviewTechnicalDetails);
    await tester.ensureVisible(details);
    await tester.tap(details);
    await tester.pumpAndSettle();
    for (final text in ['61234', '314', '41', _account]) {
      expect(find.text(text), findsOneWidget);
    }
    await _decline(tester, l10n.actionReject, result);
  });

  testWidgets(
    'decoded zero approval shows spender even with no simulation effects',
    (tester) async {
      final context = await _screen(tester);
      final l10n = context.l10n;
      final result = _transaction(context, {
        'decodedMethod': 'erc20_approve',
        'decodedArgs': {'token': _token, 'spender': _spender, 'amount': '0'},
      });
      await tester.pumpAndSettle();
      expect(find.text(l10n.browserReviewZero), findsOneWidget);
      expect(find.text(l10n.browserReviewGrantBody), findsNothing);
      expect(find.text(l10n.browserUnknownEffects), findsOneWidget);
      expect(find.text(_spender), findsOneWidget);
      await _decline(tester, l10n.actionReject, result);
    },
  );

  testWidgets(
    'browser approvals do not require opening or scrolling raw details',
    (tester) async {
      final context = await _screen(tester);
      final l10n = context.l10n;
      final payload = Uint8List(450)..fillRange(0, 450, 0xab);
      final result = _transaction(context, {
        'decodedMethod': 'unknown',
        'effectsUnavailable': 'simulation timed out',
      }, payload: payload);
      await tester.pumpAndSettle();
      final approve = find.widgetWithText(FilledButton, l10n.actionApprove);
      final details = find.text(l10n.browserReviewTechnicalDetails);
      expect(find.text(_origin), findsOneWidget);
      expect(find.text(abbreviateAccountAddress(_account)), findsOneWidget);
      expect(find.text(l10n.sendFeeUnavailable), findsOneWidget);
      expect(find.text(l10n.browserUnknownEffects), findsOneWidget);
      expect(find.text(l10n.browserApproveTrustedSite), findsNothing);
      expect(find.text('unknown'), findsNothing);
      expect(find.text('Action not identified'), findsNothing);
      // Nothing was decoded, so the raw details start open.
      expect(find.textContaining('ab ab ab'), findsOneWidget);
      expect(find.text(l10n.browserReviewScroll), findsNothing);
      expect(tester.widget<FilledButton>(approve).onPressed, isNotNull);
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.textContaining('ab ab ab'), findsNothing);
      expect(tester.widget<FilledButton>(approve).onPressed, isNotNull);
      await tester.tap(approve);
      await tester.pumpAndSettle();
      expect(await result, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a blocking transaction advisory still disables approval', (
    tester,
  ) async {
    final context = await _screen(tester);
    final l10n = context.l10n;
    final result = _transaction(context, {
      'warnings': [
        {'severity': 'block', 'message': 'Transaction blocked'},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text('Transaction blocked'), findsOneWidget);
    final approve = find.widgetWithText(FilledButton, l10n.actionApprove);
    expect(tester.widget<FilledButton>(approve).onPressed, isNull);
    await _decline(tester, l10n.actionReject, result);
  });

  testWidgets(
    'a known native transfer shows the exact amount and fee upfront',
    (tester) async {
      final context = await _screen(tester);
      final l10n = context.l10n;
      final result = _transaction(context, {
        'effects': [
          {
            'type': 'native_transfer',
            'from': _account,
            'to': _spender,
            'amount': '1000000000000000000',
          },
        ],
        'feeAmount': '21000000000000',
        'feeDecimals': 18,
        'feeSymbol': 'ETH',
      });
      await tester.pumpAndSettle();
      expect(find.text(l10n.browserReviewOutgoing), findsOneWidget);
      expect(find.text('1 ETH'), findsOneWidget);
      expect(find.text('0.000021 ETH'), findsOneWidget);
      expect(find.text(_spender), findsOneWidget);
      expect(find.text(l10n.browserReviewScroll), findsNothing);
      await _decline(tester, l10n.actionReject, result);
    },
  );

  testWidgets(
    'transfer directions, exact token units and matching USD quotes',
    (tester) async {
      final asset = Asset.fromJson({
        'key': 'evm.1.$_token',
        'symbol': 'ABC',
        'amount': {'v': '1000000', 'e': 6},
        'fiat_currency': 'USD',
        'fiat_quote': {
          'price': 3,
          'volume_24h': 0,
          'volume_change_24h': 0,
          'percent_change_24h': 0,
          'percent_change_1h': 0,
          'market_cap': 0,
          'last_updated': DateTime.now().toUtc().toIso8601String(),
        },
      });
      final context = await _screen(tester, assets: [asset]);
      final l10n = context.l10n;
      final result = _transaction(context, {
        'effects': [
          {
            'type': 'erc20_transfer',
            'token': _token,
            'amount': '1200000',
            'from': _account,
            'to': _spender,
          },
          {
            'type': 'native_transfer',
            'amount': '9000000000000001',
            'from': _spender,
            'to': _account,
          },
          {
            'type': 'erc20_transfer',
            'amount': '123',
            'token': _spender,
            'to': _token,
          },
        ],
      });
      await tester.pumpAndSettle();
      for (final text in [
        l10n.browserReviewOutgoing,
        l10n.browserReviewIncoming,
        '1.2 ABC',
        '≈ 3.60',
        '0.009000000000000001 ETH',
        '123',
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      await _decline(tester, l10n.actionReject, result);
    },
  );

  testWidgets('a huge raw payload is shown bounded, with what was left out', (
    tester,
  ) async {
    final context = await _screen(tester);
    final l10n = AppLocalizations.of(context);
    final payload = Uint8List(10000)..fillRange(0, 10000, 0xff);
    final result = showSignSheet(
      context,
      host: _origin,
      verb: 'Sign',
      payload: payload,
      accountAddress: _account,
    );
    await tester.pumpAndSettle();
    final shown = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .firstWhere((t) => t.startsWith('ff ff'));
    expect(shown.length, lessThan(4096 * 3 + 100));
    expect(shown, endsWith(l10n.browserPayloadMoreBytes(10000 - 4096)));
    await _decline(tester, l10n.actionReject, result);
  });
}
