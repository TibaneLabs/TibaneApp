import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/l10n/l10n.dart';
import 'package:tibaneapp/screens/wallet/token_allowances_screen.dart';
import 'package:tibaneapp/services/wallet/libwallet_backend.dart';
import 'package:tibaneapp/services/wallet/token_allowances.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

const _owner = '0x1111111111111111111111111111111111111111';
const _spender = '0x2222222222222222222222222222222222222222';
const _token = '0x3333333333333333333333333333333333333333';
const _networkId = 'net-fixture-ethereum';
final _revokeData =
    '0x095ea7b3${_spender.substring(2).padLeft(64, '0')}${'0' * 64}';
const _scope = (
  accountId: 'account',
  address: _owner,
  networkId: _networkId,
  chainId: '1',
);
final _network = Network.fromJson({
  'Id': _networkId,
  'Type': 'evm',
  'Name': 'Ethereum',
  'ChainId': '1',
  'CurrencySymbol': 'ETH',
  'CurrencyDecimals': 18,
});
const _grant = {
  'kind': 'erc20',
  'token': _token,
  'spender': _spender,
  'spenderLabel': 'Fixture exchange',
  'symbol': 'ABC',
  'unlimited': true,
  'allowanceFormatted': 'unlimited',
};

// All tests use the real Dart APIs over an in-memory fixture transport.
// Nothing is signed, broadcast or read from an external service.
class _Fixture implements Transport {
  final calls = <(String, Map<String, dynamic>)>[];
  String network = _networkId;
  bool blocked = false;
  bool dynamicFee = true;
  bool failed = false;

  @override
  Future<dynamic> request(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) async {
    calls.add((path, params!));
    switch (path) {
      case 'Token:allowances':
        final more = params['FromBlock'] == null;
        return {
          'owner': _owner,
          'network': network,
          'chainId': '1',
          'approvals': [_grant],
          'scan': {
            'fromBlock': more ? 10 : 41,
            'toBlock': more ? 40 : 50,
            'headBlock': 50,
            'complete': !more,
            if (more) 'nextFromBlock': 41,
            'unreadable': more ? 1 : 0,
          },
        };
      case 'Token:buildRevoke':
        return {
          ..._grant,
          'from': _owner,
          'account': 'account',
          'network': network,
          'chainId': 1,
          'to': _token,
          'data': _revokeData,
        };
      case 'Transaction:simulate':
        return {
          'chain': 'evm',
          'willRevert': failed,
          'gasLimit': 40000,
          'gasPrice': '2000000000',
          if (dynamicFee) 'maxPriorityFeePerGas': '100000000',
          'fee': {'v': '80000000000000', 'e': 18},
          'decodedMethod': 'erc20_approve',
          'decodedArgs': {'token': _token, 'spender': _spender, 'amount': '0'},
          'effects': [
            {
              'type': 'erc20_approve',
              'token': _token,
              'from': _owner,
              'to': _spender,
              'amount': '0',
            },
          ],
        };
      case 'Transaction:validate':
        return {
          'valid': true,
          'type': 'evm',
          if (blocked)
            'warnings': [
              {'severity': 'block', 'message': 'Blocked'},
            ],
        };
      case 'Transaction:signAndSend':
        return {'type': 'evm', 'hash': 'sample receipt'};
      default:
        fail('Unexpected call $path');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements LibwalletClient {
  _Client(this.transport);
  final _Fixture transport;
  @override
  late final tokens = TokenApi(transport);
  @override
  late final transactions = TransactionApi(transport);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Backend extends LibwalletBackend {
  final client = _Client(_Fixture());
  @override
  Future<LibwalletClient> ensureClient() async => client;
  @override
  String get publicKey => _owner;
  @override
  String get accountId => 'account';
  @override
  Network get currentNetwork => _network;

  Future<AllowanceRevocation> prepare() => AllowanceRevocation.prepare(
    client: client,
    scope: _scope,
    approval: TokenAllowance.fromJson(_grant),
    isCurrent: () => true,
  );
}

class _Wallet extends ChangeNotifier implements WalletService {
  @override
  final _Backend libwallet = _Backend();
  @override
  bool get isConnected => true;
  @override
  WalletKind kind = WalletKind.inapp;
  void switchWallet() {
    kind = WalletKind.mwa;
    notifyListeners();
  }

  @override
  void dispose() {
    libwallet.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AppLocalizations> _screen(
  WidgetTester tester,
  _Wallet wallet,
  Locale locale,
) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(720, 1280);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ChangeNotifierProvider<WalletService>.value(
      value: wallet,
      child: MaterialApp(
        theme: TibaneTheme.darkTheme,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const TokenAllowancesScreen(),
      ),
    ),
  );
  return tester.element(find.byType(TokenAllowancesScreen)).l10n;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets(
      'explicit scan, partial results, continuation and cancellation in $locale',
      (tester) async {
        final wallet = _Wallet();
        addTearDown(wallet.dispose);
        final api = wallet.libwallet.client.transport;
        final l10n = await _screen(tester, wallet, locale);
        expect(api.calls, isEmpty);
        expect(find.text(_owner), findsOneWidget);
        expect(find.text(l10n.allowancePrivacy), findsOneWidget);
        await _tap(tester, l10n.allowanceCheck);
        expect(api.calls.single.$2, {
          'Account': 'account',
          'Network': _networkId,
        });
        expect(find.textContaining('10–40'), findsOneWidget);
        expect(find.text(l10n.allowancePartial), findsOneWidget);
        final summary = TokenAllowancesScreen.lastScanFor(
          'account',
          _networkId,
        )!;
        expect(summary.active, 1);
        expect(summary.unlimited, 1);
        expect(summary.partial, isTrue);
        expect(TokenAllowancesScreen.lastScanFor('account', 'other'), isNull);
        await _tap(tester, l10n.allowanceContinue);
        expect(api.calls.last.$2['FromBlock'], 41);
        expect(find.text(l10n.allowancePartial), findsNothing);
        expect(find.text(_spender), findsOneWidget);
        expect(find.text(l10n.allowanceUnlimited), findsOneWidget);
        await _tap(tester, l10n.allowanceReview);
        expect(find.text('0.00008 ETH'), findsOneWidget);
        expect(find.text('40000'), findsOneWidget);
        expect(find.text(l10n.browserReviewGasCap), findsOneWidget);
        expect(find.text(l10n.allowanceExplain), findsOneWidget);
        await _tap(tester, l10n.actionCancel);
        expect(api.calls.map((call) => call.$1), [
          'Token:allowances',
          'Token:allowances',
          'Token:buildRevoke',
          'Transaction:simulate',
          'Transaction:validate',
        ]);
        wallet.switchWallet();
        await tester.pumpAndSettle();
        expect(find.text(l10n.allowanceSelect), findsOneWidget);
        expect(find.text(_spender), findsNothing);
      },
    );
  }

  test(
    'summary counts collection-wide grants and distinguishes bounded history',
    () {
      AllowanceSummary summary(int from) => TokenAllowances.fromJson({
        'approvals': [
          {'kind': 'permit2', 'allowance': '100', 'unlimited': false},
          {'kind': 'erc721-approvalForAll'},
          {'kind': 'erc1155-approvalForAll'},
          _grant,
        ],
        'scan': {
          'fromBlock': from,
          'toBlock': 42,
          'headBlock': 42,
          'complete': true,
        },
      }).summary();
      expect(summary(0).active, 4);
      expect(summary(0).unlimited, 3);
      expect(summary(0).partial, isFalse);
      expect(summary(5).partial, isTrue);
    },
  );

  testWidgets('different network response is discarded before display', (
    tester,
  ) async {
    final wallet = _Wallet();
    addTearDown(wallet.dispose);
    wallet.libwallet.client.transport.network = 'other';
    final l10n = await _screen(tester, wallet, const Locale('en'));
    await _tap(tester, l10n.allowanceCheck);
    expect(find.text(l10n.allowanceFailed), findsOneWidget);
    expect(find.text(_spender), findsNothing);
    expect(TokenAllowancesScreen.lastScanFor('account', _networkId), isNull);
  });

  for (final dynamicFee in [false, true]) {
    test(
      'preserves reviewed account, call and gas quote, dynamic fees $dynamicFee',
      () async {
        final backend = _Backend();
        addTearDown(backend.dispose);
        final api = backend.client.transport..dynamicFee = dynamicFee;
        final review = await backend.prepare();
        expect(review.canSign, isTrue);
        final simulation = api.calls[1].$2;
        expect(simulation['from'], _owner);
        expect(simulation['network'], _networkId);
        expect(simulation['data'], _revokeData);
        final approved = api.calls[2].$2;
        expect(approved['from'], 'account');
        expect(approved['network'], _networkId);
        expect(approved['to'], simulation['to']);
        expect(approved['data'], simulation['data']);
        expect(approved['gas'], 40000);
        expect(
          approved[dynamicFee ? 'maxFeePerGas' : 'gasPrice'],
          '2000000000',
        );
        expect(
          approved['maxPriorityFeePerGas'],
          dynamicFee ? '100000000' : null,
        );
        final keys = <SigningKey>[];
        backend.registerSigningAuthorization(keys, backend.signingContext);
        final receipt = await backend.revokeAllowanceWithKeys(
          reviewed: review,
          keys: keys,
          isCurrent: () => true,
        );
        expect(receipt.hash, 'sample receipt');
        expect(api.calls.last.$2, {...approved, 'Keys': []});
      },
    );
  }

  test('a blocked or failed quote and stale context stop submission', () async {
    final backend = _Backend();
    addTearDown(backend.dispose);
    final api = backend.client.transport;
    final keys = <SigningKey>[];
    backend.registerSigningAuthorization(keys, backend.signingContext);
    for (final (failed, blocked) in [
      (true, false),
      (false, true),
      (false, false),
    ]) {
      api.failed = failed;
      api.blocked = blocked;
      final review = await backend.prepare();
      expect(review.canSign, !(failed || blocked));
      await expectLater(
        backend.revokeAllowanceWithKeys(
          reviewed: review,
          keys: keys,
          isCurrent: () => failed || blocked,
        ),
        throwsStateError,
      );
    }
    expect(
      api.calls.map((c) => c.$1),
      isNot(contains('Transaction:signAndSend')),
    );
  });
}
