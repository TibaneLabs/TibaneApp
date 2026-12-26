import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/browser/approval_sheets.dart';
import 'package:tibaneapp/screens/walletconnect/wc_proposal_sheet.dart';
import 'package:tibaneapp/services/wallet/walletconnect_bridge.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

const _origin = 'https://art.gallery.example:8443';
const _address = '0x1111111111111111111111111111111111111111';
const _second = '0x2222222222222222222222222222222222222222';

Future<BuildContext> _screen(WidgetTester tester, Locale locale) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(640, 1136);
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

Future<bool> _connect(BuildContext context, Map<String, dynamic> value) {
  final request =
      PendingRequest.fromJson({
            'Type': 'connect',
            'Host': _origin,
            'Value': value,
          })
          as ConnectRequest;
  return showConnectSheet(
    context,
    host: request.host,
    accountAddress: _address,
    request: request,
  );
}

Future<void> _tap(WidgetTester tester, String text) async {
  final item = find.text(text);
  await tester.ensureVisible(item);
  await tester.tap(item);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('site shows the address reminder and permissions in $locale', (
      tester,
    ) async {
      final context = await _screen(tester, locale);
      final l10n = context.l10n;
      final result = _connect(context, {
        'alreadyConnected': ['different-account'],
        'requestedPermissions': ['eth_accounts'],
        'disclosure': {
          'accountRead': true,
          'requestSignatures': true,
          'requestTransactions': true,
        },
      });
      await tester.pumpAndSettle();
      for (final text in [
        _origin,
        _address,
        'eth_accounts',
        l10n.connectConsentCheckAddress,
        l10n.connectConsentRead,
        l10n.connectConsentSignAndSend,
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      await _tap(tester, l10n.actionConnect);
      expect(await result, isTrue);
    });

    testWidgets('WalletConnect shares only selected accounts in $locale', (
      tester,
    ) async {
      final context = await _screen(tester, locale);
      final l10n = context.l10n;
      final result = showWcSessionProposalSheet(
        context,
        proposal: const WcSessionProposal(
          pairingTopic: 'pairing',
          proposalId: 1,
          proposer: {'name': 'Art Gallery', 'url': _origin},
          proposal: {
            'requiredNamespaces': {
              'eip155': {
                'chains': ['eip155:1'],
                'methods': ['personal_sign'],
                'events': ['accountsChanged'],
              },
            },
            'optionalNamespaces': {
              'eip155': {
                'methods': ['eth_sendTransaction'],
              },
            },
          },
        ),
        candidateAccounts: [
          for (final address in [_address, _second])
            WcCandidateAccount(
              accountId: address,
              address: address,
              chainId: 'eip155:1',
              type: 'ethereum',
              namespace: 'eip155',
              caip10: 'eip155:1:$address',
            ),
        ],
      );
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.wcProposalConnectingTo.toUpperCase()),
        findsOneWidget,
      );
      for (final text in [
        _origin,
        _address,
        _second,
        'personal_sign',
        'accountsChanged',
        'eth_sendTransaction',
        l10n.connectConsentRead,
        l10n.connectConsentChoose,
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      final approve = find.widgetWithText(FilledButton, l10n.actionApprove);
      expect(tester.widget<FilledButton>(approve).onPressed, isNull);
      await _tap(tester, _second);
      await _tap(tester, l10n.actionApprove);
      expect((await result)?.accounts, ['eip155:1:$_second']);
    });
  }

  testWidgets(
    'registered origin uses the same reminder without an endorsement',
    (tester) async {
      final context = await _screen(tester, const Locale('en'));
      final l10n = context.l10n;
      final result = _connect(context, {
        'originClassification': 'trusted',
        'originTrusted': true,
        'knownName': 'Art Gallery',
        'alreadyConnected': ['selected'],
        'disclosure': {'accountRead': true, 'requestSignatures': true},
      });
      await tester.pumpAndSettle();
      expect(find.text(_origin), findsOneWidget);
      expect(find.text(l10n.connectConsentCheckAddress), findsOneWidget);
      expect(find.text('Art Gallery'), findsNothing);
      expect(find.text('Recognized site'), findsNothing);
      expect(find.text('Unverified site'), findsNothing);
      expect(find.text(l10n.connectConsentSign), findsOneWidget);
      expect(find.text(l10n.connectConsentSignAndSend), findsNothing);
      await _tap(tester, l10n.actionReject);
      expect(await result, isFalse);
    },
  );

  testWidgets('lookalike warning is shown alongside the address reminder', (
    tester,
  ) async {
    final context = await _screen(tester, const Locale('en'));
    final l10n = context.l10n;
    final result = _connect(context, {'originClassification': 'lookalike'});
    await tester.pumpAndSettle();
    expect(find.text(l10n.connectConsentAddressWarning), findsOneWidget);
    expect(find.text(l10n.connectConsentCheckAddress), findsOneWidget);
    await _tap(tester, l10n.actionReject);
    expect(await result, isFalse);
  });

  testWidgets('shows both domain spellings and honors a blocking advisory', (
    tester,
  ) async {
    final context = await _screen(tester, const Locale('en'));
    final l10n = context.l10n;
    final result = _connect(context, {
      'origin': 'https://xn--caf-dma.example',
      'originUnicode': 'https://café.example',
      'originWarnings': [
        {'code': 'punycode', 'severity': 'warn'},
        {
          'code': 'policy',
          'message': 'Request unavailable',
          'severity': 'block',
        },
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text('https://xn--caf-dma.example'), findsOneWidget);
    expect(find.text('https://café.example'), findsOneWidget);
    expect(find.text(l10n.connectConsentAddressWarning), findsOneWidget);
    expect(find.text('Request unavailable'), findsOneWidget);
    final connect = find.widgetWithText(FilledButton, l10n.actionConnect);
    expect(tester.widget<FilledButton>(connect).onPressed, isNull);
    await _tap(tester, l10n.actionReject);
    expect(await result, isFalse);
  });
}
