import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:tibaneapp/constants/solana_constants.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/models/staking_pool.dart';
import 'package:tibaneapp/models/token_account.dart';
import 'package:tibaneapp/screens/staking/my_staked_screen.dart';
import 'package:tibaneapp/screens/staking/staking_detail_screen.dart';
import 'package:tibaneapp/screens/staking/staking_pools_screen.dart';
import 'package:tibaneapp/services/chiefstaker_api.dart';
import 'package:tibaneapp/services/rpc_service.dart';
import 'package:tibaneapp/services/solana_common.dart';
import 'package:tibaneapp/services/staker_instructions.dart';
import 'package:tibaneapp/services/staking_positions.dart';
import 'package:tibaneapp/services/uk_compliance_service.dart';
import 'package:tibaneapp/services/wallet_service.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';
import 'package:tibaneapp/widgets/gradient_button.dart';

String _key(int value) =>
    base58Encode(Uint8List.fromList(List.filled(32, value)));

final _owner = _key(1);
final _poolAddress = _key(2);

StakingPool _pool({int cooldown = 0, int baseTime = 0}) => StakingPool(
  address: _poolAddress,
  mint: wsolMint,
  tokenVault: _key(3),
  authority: _key(4),
  totalStaked: BigInt.from(1000000),
  sumStakeExp: BigInt.zero,
  tauSeconds: BigInt.from(100),
  baseTime: BigInt.from(baseTime),
  accRewardPerWeightedShare: BigInt.from(1000000000) * BigInt.from(1000000000),
  lastUpdateTime: BigInt.zero,
  bump: 0,
  lastSyncedLamports: BigInt.zero,
  minStakeAmount: BigInt.zero,
  lockDurationSeconds: BigInt.zero,
  unstakeCooldownSeconds: BigInt.from(cooldown),
  initialBaseTime: BigInt.zero,
);

UserStake _stake(String owner, {int? requestedAt}) => UserStake(
  owner: owner,
  pool: _poolAddress,
  amount: requestedAt == null ? BigInt.from(1000000) : BigInt.zero,
  stakeTime: BigInt.zero,
  expStartFactor: BigInt.zero,
  rewardDebt: BigInt.zero,
  bump: 0,
  unstakeRequestAmount: requestedAt == null
      ? BigInt.zero
      : BigInt.from(2500000),
  unstakeRequestTime: BigInt.from(requestedAt ?? 0),
  lastStakeTime: BigInt.zero,
  baseTimeSnapshot: BigInt.zero,
  totalRewardsClaimed: BigInt.zero,
  claimedRewardsWad: BigInt.zero,
);

class _Directory extends ChiefStakerApi {
  _Directory() : super.real();

  @override
  Future<List<StakingPool>> listPools({int perPage = 100}) async => [
    _pool()
      ..tokenName = 'Fixture staking token'
      ..tokenSymbol = 'FIX',
  ];
}

class _Rpc extends RpcService {
  _Rpc({this.requestedAt, this.cooldown = 0}) : super.real();
  final int? requestedAt;
  final int cooldown;
  int poolBaseTime = 0;
  final owners = <String>[];
  SolanaSignatureStatus status = SolanaSignatureStatus.confirmed;

  @override
  Future<List<UserStake>> getUserStakes(String owner) async {
    owners.add(owner);
    return owner == _owner ? [_stake(owner, requestedAt: requestedAt)] : [];
  }

  @override
  Future<StakingPool?> getStakingPool(String address) async =>
      _pool(cooldown: cooldown, baseTime: poolBaseTime);
  @override
  Future<({Uint8List? data, BigInt lamports, String? owner})?>
  getAccountInfoFull(String address) async =>
      (data: null, lamports: BigInt.zero, owner: token2022ProgramId);
  @override
  Future<UserStake?> getUserStake(String pool, String owner) async =>
      owner == _owner ? _stake(owner, requestedAt: requestedAt) : null;
  @override
  Future<List<TokenAccount>> getTokenAccountsByOwner(
    String owner, {
    bool token2022 = false,
  }) async => [];
  @override
  Future<String> getLatestBlockhash() async => _key(5);
  @override
  Future<Map<String, dynamic>> simulateTransaction(Uint8List txBytes) async => {
    'err': null,
  };
  @override
  Future<List<SolanaSignatureStatus>> getSignatureStatuses(
    List<String> signatures,
  ) async => [status];
}

class _Wallet extends WalletService {
  String owner = _owner;
  final sent = <Uint8List>[];
  @override
  String? get publicKey => owner;
  @override
  bool get isConnected => true;
  @override
  WalletKind get kind => WalletKind.mwa;
  @override
  void notifyTxCommitted() {}
  @override
  Future<List<String?>> signAndSendTransactions(List<Uint8List> txs) async {
    sent.addAll(txs);
    return ['fixture-signature'];
  }

  void select(String value) {
    owner = value;
    notifyListeners();
  }
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final (aged, onBehalf) in [
    (true, false),
    (true, true),
    (false, false),
  ]) {
    testWidgets(
      'stake rebases when needed (aged: $aged, on behalf: $onBehalf)',
      (tester) async {
        final wallet = _Wallet();
        final compliance = UkComplianceService();
        final rpc = _Rpc();
        RpcService.testInstance = rpc;
        addTearDown(() {
          RpcService.testInstance = null;
          wallet.dispose();
          compliance.dispose();
        });
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<WalletService>.value(value: wallet),
              ChangeNotifierProvider<UkComplianceService>.value(
                value: compliance,
              ),
            ],
            child: MaterialApp(
              theme: TibaneTheme.darkTheme,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: StakingDetailScreen(pool: _pool()..tokenSymbol = 'FIX'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (!aged) {
          rpc.poolBaseTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        }

        final l10n = AppLocalizations.of(
          tester.element(find.byType(StakingDetailScreen)),
        );
        Finder field(String hint) => find.byWidgetPredicate(
          (widget) =>
              widget is TextField && widget.decoration?.hintText == hint,
        );
        final amountField = field(l10n.stakingAmountToStake);
        await tester.ensureVisible(amountField);
        await tester.enterText(amountField, '1');
        final beneficiary = _key(8);
        if (onBehalf) {
          final beneficiaryField = field(l10n.stakingStakeForAnotherWallet);
          await tester.ensureVisible(beneficiaryField);
          await tester.enterText(beneficiaryField, beneficiary);
        }
      await tester.pumpAndSettle();
        final submit = find.widgetWithText(
          GradientButton,
          l10n.stakingStakeButton,
        );
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();

        final amount = BigInt.from(1000000);
        expect(
          wallet.sent.single,
          buildTransaction(
            recentBlockhash: _key(5),
            feePayer: _owner,
            instructions: [
              if (aged) createSyncPoolIx(pool: _poolAddress),
              if (onBehalf)
                createStakeOnBehalfIx(
                  pool: _poolAddress,
                  mint: wsolMint,
                  staker: _owner,
                  beneficiary: beneficiary,
                  amount: amount,
                  tokenProgramId: token2022ProgramId,
                )
              else
                createStakeIx(
                  pool: _poolAddress,
                  mint: wsolMint,
                  user: _owner,
                  amount: amount,
                  tokenProgramId: token2022ProgramId,
                ),
            ],
          ),
        );
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      },
    );
  }

  for (final ready in [true, false]) {
    testWidgets('full unstake shows correct withdrawal state (ready: $ready)', (
      tester,
    ) async {
      final wallet = _Wallet();
      final compliance = UkComplianceService();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final rpc = _Rpc(requestedAt: ready ? now - 120 : now, cooldown: 60);
      RpcService.testInstance = rpc;
      addTearDown(() {
        RpcService.testInstance = null;
        wallet.dispose();
        compliance.dispose();
      });
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<WalletService>.value(value: wallet),
            ChangeNotifierProvider<UkComplianceService>.value(
              value: compliance,
            ),
          ],
          child: MaterialApp(
            theme: TibaneTheme.darkTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MyStakedScreen(directory: [_pool()..tokenSymbol = 'FIX']),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final label = ready ? 'Complete Unstake' : 'Unstake';
      expect(find.text('Unstake request: 2.5 FIX'), findsOneWidget);
      expect(
        find.text('Ready to Withdraw'),
        ready ? findsOneWidget : findsNothing,
      );
      final open = find.widgetWithText(OutlinedButton, label);
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.text('You have no stake in this pool'), findsNothing);
      final action = find.widgetWithText(
        SecondaryButton,
        ready ? 'Complete Unstake' : 'Cooling down...',
      );
      await tester.ensureVisible(action);
      expect(
        tester.widget<SecondaryButton>(action).onPressed,
        ready ? isNotNull : isNull,
      );
      if (ready) {
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.text('Complete unstake?'), findsOneWidget);
      }
      expect(wallet.sent, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  test(
    'queries stakes by owner without a data size filter and validates ownership',
    () async {
      Map<String, Object> row(
        String owner, {
        String program = chiefStakerProgramId,
      }) {
        final bytes = Uint8List(153)
          ..setAll(0, userStakeDiscriminator)
          ..setAll(8, base58Decode(owner))
          ..setAll(40, base58Decode(_poolAddress));
        return {
          'account': {
            'owner': program,
            'data': [base64Encode(bytes), 'base64'],
          },
        };
      }

      final rpc = RpcService.real(
        client: MockClient((request) async {
          final payload = jsonDecode(request.body);
          expect(payload['method'], 'getProgramAccounts');
          final params = payload['params'] as List;
          expect(params.first, chiefStakerProgramId);
          expect(params.last['filters'], [
            {
              'memcmp': {
                'offset': 0,
                'bytes': base58Encode(userStakeDiscriminator),
              },
            },
            {
              'memcmp': {'offset': 8, 'bytes': _owner},
            },
          ]);
          return http.Response(
            jsonEncode({
              'result': [
                row(_owner),
                row(_key(9)),
                row(_owner, program: systemProgramId),
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(rpc.dispose);
      final stakes = await rpc.getUserStakes(_owner);
      expect(stakes.single.owner, _owner);
      expect(stakes.single.pool, _poolAddress);
    },
  );

  test('maximum bulk claim fits a single legacy transaction', () {
    Uint8List build(int count) => buildStakingClaim(
      owner: _owner,
      blockhash: _key(93),
      pools: List.generate(count, (i) => _key(i + 11)),
    );
    expect(build(maxClaimsPerTransaction).length, lessThanOrEqualTo(1232));
    expect(() => build(maxClaimsPerTransaction + 1), throwsArgumentError);
  });

  testWidgets(
    'opens My staked, reviews claim and refreshes on account changes',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final wallet = _Wallet();
      final compliance = UkComplianceService();
      final rpc = _Rpc();
      RpcService.testInstance = rpc;
      ChiefStakerApi.testInstance = _Directory();
      addTearDown(() {
        RpcService.testInstance = null;
        ChiefStakerApi.testInstance = null;
        wallet.dispose();
        compliance.dispose();
      });
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<WalletService>.value(value: wallet),
            ChangeNotifierProvider<UkComplianceService>.value(
              value: compliance,
            ),
          ],
          child: MaterialApp(
            theme: TibaneTheme.darkTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: StakingPoolsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Age'), findsNothing);
      expect(find.text('Name'), findsNothing);
      expect(find.text('Total'), findsOneWidget);
      expect(find.text('Total Staked'), findsNothing);
      for (final label in ['Members', 'MCap', 'Total', 'My staked']) {
        final text = find.text(label);
        final background = find
            .ancestor(of: text, matching: find.byType(Material))
            .first;
        expect(tester.getSize(background).height, closeTo(36.8, 0.01));
        expect(
          tester.widget<Text>(text).style?.fontSize,
          closeTo(11 * 1.15 * 1.25, 0.01),
        );
      }
      Color? myStakedColor() {
        final pill = find.descendant(
          of: find.byType(StakingPoolsScreen, skipOffstage: false),
          matching: find.text('My staked', skipOffstage: false),
          skipOffstage: false,
        );
        return tester.widget<Text>(pill).style?.color;
      }

      expect(myStakedColor(), TibaneColors.textMuted);
      await tester.tap(find.text('My staked'));
      await tester.pumpAndSettle();
      expect(myStakedColor(), TibaneColors.orange);
      expect(find.text('Staked: 1 FIX'), findsOneWidget);
      expect(find.text('0.001 SOL'), findsOneWidget);
      await tester.tap(find.text('Claim All'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Review claim'), findsOneWidget);
      expect(wallet.sent, isEmpty);
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(wallet.sent, hasLength(1));
      expect(find.text('Rewards claimed.'), findsOneWidget);

      wallet.select(_key(9));
      await tester.pumpAndSettle();
      expect(find.text('Fixture staking token'), findsNothing);
      expect(
        find.text('You don’t have any staking positions on this account.'),
        findsOneWidget,
      );
      expect(rpc.owners.last, _key(9));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(myStakedColor(), TibaneColors.textMuted);
      expect(tester.takeException(), isNull);
    },
  );
}
