import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../constants/solana_constants.dart';
import '../../models/staking_pool.dart';
import '../../services/rpc_service.dart';
import '../../services/solana_common.dart';
import '../../services/staker_instructions.dart';
import '../../services/uk_compliance_service.dart';
import '../../services/tx_confirmation.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/gradient_button.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/wallet_error_display.dart';
import '../fee_sharing_screen.dart';
import '../swap_screen.dart';
import '../wallet/widgets/authorize_and_sign.dart';
import 'staking_members_screen.dart';
import '../../l10n/l10n.dart';
import '../../utils/amount.dart';
import '../../utils/log.dart';
import '../../utils/wallet_error.dart';
import '../../utils/context_extensions.dart';

class StakingDetailScreen extends StatefulWidget {
  final StakingPool pool;

  const StakingDetailScreen({super.key, required this.pool});

  @override
  State<StakingDetailScreen> createState() => _StakingDetailScreenState();
}

class _StakingDetailScreenState extends State<StakingDetailScreen>
    with TxConfirmationRefresh {
  final _rpc = RpcService();
  final _stakeController = TextEditingController();
  final _unstakeController = TextEditingController();
  final _beneficiaryController = TextEditingController();
  UserStake? _userStake;
  BigInt _walletBalance = BigInt.zero;
  bool _loadingStake = false;
  bool _staking = false;
  String? _error;
  late StakingPool _pool;

  StakingPool get pool => _pool;

  @override
  void initState() {
    super.initState();
    _pool = widget.pool;
    _loadUserStake();
  }

  @override
  void dispose() {
    _stakeController.dispose();
    _unstakeController.dispose();
    _beneficiaryController.dispose();
    _rpc.dispose();
    super.dispose();
  }

  Future<void> _loadUserStake() async {
    final wallet = context.read<WalletService>();
    if (!wallet.isConnected) return;

    setState(() => _loadingStake = true);

    try {
      final results = await Future.wait([
        _rpc.getUserStake(pool.address, wallet.publicKey!),
        _fetchWalletBalance(wallet.publicKey!),
        _rpc.getStakingPool(pool.address),
      ]);
      if (!mounted) return;
      setState(() {
        _userStake = results[0] as UserStake?;
        _walletBalance = results[1] as BigInt;
        final refreshedPool = results[2] as StakingPool?;
        if (refreshedPool != null) {
          // getStakingPool returns a freshly deserialized on-chain pool —
          // it carries the live Pool_Data fields but loses the API
          // enrichment (name, symbol, logo, decimals, members, price,
          // supply) since those don't live on chain. Carry those over
          // from the previous _pool so the screen title doesn't flicker
          // from the real token name back to the bare 'Pool' fallback.
          refreshedPool.tokenName = _pool.tokenName;
          refreshedPool.tokenSymbol = _pool.tokenSymbol;
          refreshedPool.tokenImage = _pool.tokenImage;
          refreshedPool.tokenDecimals = _pool.tokenDecimals;
          refreshedPool.memberCount = _pool.memberCount;
          refreshedPool.tokenPrice = _pool.tokenPrice;
          refreshedPool.tokenSupply = _pool.tokenSupply;
          _pool = refreshedPool;
        }
        _loadingStake = false;
      });
    } catch (e) {
      logError('[StakingDetail._loadUserStake] load error: $e');
      if (!mounted) return;
      setState(() {
        _error = walletErrorMessageForContext(context, e);
        _loadingStake = false;
      });
    }
  }

  BigInt get _pendingRewards {
    if (_userStake == null) return BigInt.zero;
    return estimatePendingRewards(pool, _userStake!);
  }

  double get _weightPercent {
    if (_userStake == null) return 0;
    return calculateWeightPercent(pool, _userStake!);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wallet = context.watch<WalletService>();
    final stake = _userStake?.owner == wallet.publicKey ? _userStake : null;

    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(
        backgroundColor: context.tibaneColors.background,
        leading: IconButton(
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Row(
          children: [
            if (pool.tokenImage != null)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(
                    pool.tokenImage!,
                    width: 24,
                    height: 24,
                    errorBuilder: (_, e, s) => const SizedBox.shrink(),
                  ),
                ),
              ),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  pool.tokenName ?? pool.tokenSymbol ?? l10n.stakingPoolLabel,
                  maxLines: 1,
                ),
              ),
            ),
          ],
        ),
        actions: [
          if (!context.watch<UkComplianceService>().isUk)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: AccentButton(
                label: l10n.stakingSwapButton,
                icon: Icons.swap_horiz,
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      backgroundColor: context.tibaneColors.background,
                      appBar: AppBar(title: Text(l10n.swapButton)),
                      body: SwapScreen(
                        initialInputMint: wsolMint,
                        initialOutputMint: pool.mint,
                        initialOutputSymbol: pool.tokenSymbol,
                        initialOutputName: pool.tokenName,
                        initialOutputImageUrl: pool.tokenImage,
                        initialOutputDecimals: pool.tokenDecimals,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          IconButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: pool.address));
              context.showSnackBar(
                SnackBar(content: Text(l10n.stakingPoolAddressCopied)),
              );
            },
            icon: const Icon(Icons.copy, size: 18),
            tooltip: l10n.stakingCopyPoolAddress,
          ),
        ],
      ),
      body: RefreshIndicator(
        color: context.tibaneColors.orange,
        onRefresh: _loadUserStake,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          physics: const AlwaysScrollableScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Error
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: context.tibaneColors.error.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: context.tibaneColors.error.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: context.tibaneColors.error,
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              // Pool stats
              _PoolStatsSection(pool: pool),
              const SizedBox(height: 20),

              if (pool.mint.endsWith('pump')) ...[
                SecondaryButton(
                  label: l10n.feeShareTitle,
                  icon: Icons.payments,
                  expanded: true,
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => FeeSharingScreen(
                        mint: pool.mint,
                        tokenName: pool.tokenName,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
              ],

              // User stake section
              if (wallet.isConnected) ...[
                _UserStakeSection(
                  pool: pool,
                  userStake: stake,
                  loading: _loadingStake,
                  pendingRewards: _pendingRewards,
                  weightPercent: _weightPercent,
                ),
                const SizedBox(height: 20),

                // Weight milestones
                if (!_loadingStake &&
                    stake != null &&
                    stake.amount > BigInt.zero) ...[
                  _WeightMilestonesSection(
                    pool: pool,
                    weightPercent: _weightPercent,
                  ),
                  const SizedBox(height: 20),
                ],

                if (!_loadingStake &&
                    stake != null &&
                    (stake.amount > BigInt.zero ||
                        stake.hasUnstakeRequest)) ...[
                  _ActionsSection(
                    pool: pool,
                    userStake: stake,
                    busy: _staking,
                    pendingRewards: _pendingRewards,
                    unstakeController: _unstakeController,
                    onAction: (action, {BigInt? amount}) =>
                        _handleAction(action, unstakeAmount: amount),
                  ),
                  const SizedBox(height: 20),
                ],

                // Close stake account (empty stake, no pending unstake)
                if (!_loadingStake &&
                    stake != null &&
                    stake.amount == BigInt.zero &&
                    !stake.hasUnstakeRequest) ...[
                  SecondaryButton(
                    label: l10n.stakingCloseStakeAccount,
                    icon: Icons.delete_outline,
                    expanded: true,
                    onPressed: _staking
                        ? null
                        : () => _handleAction('closeAccount'),
                  ),
                  const SizedBox(height: 20),
                ],

                // Stake input
                _StakeInputSection(
                  controller: _stakeController,
                  beneficiaryController: _beneficiaryController,
                  pool: pool,
                  walletBalance: _walletBalance,
                  staking: _staking,
                  onStake: () => _handleAction('stake'),
                ),
              ] else
                TibaneCard(
                  child: Column(
                    children: [
                      Icon(
                        Icons.account_balance_wallet_outlined,
                        size: 40,
                        color: context.tibaneColors.textDim,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        l10n.stakingConnectToStake,
                        style: context.textTheme.bodyMedium?.copyWith(
                          color: context.tibaneColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 20),

              // View Members button
              SecondaryButton(
                label: l10n.stakingViewMembers,
                icon: Icons.people,
                expanded: true,
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => StakingMembersScreen(pool: pool),
                    ),
                  );
                },
              ),
              const SizedBox(height: 20),

              // Pool info
              _PoolInfoSection(pool: pool),

              // Admin panel (pool authority only)
              if (wallet.isConnected && wallet.publicKey == pool.authority) ...[
                const SizedBox(height: 20),
                _AdminSection(
                  pool: pool,
                  staking: _staking,
                  onDepositRewards: (amount) =>
                      _handleAdminAction('depositRewards', amount),
                  onUpdateSettings:
                      ({
                        BigInt? minStake,
                        BigInt? lockDuration,
                        BigInt? cooldown,
                      }) => _handleUpdateSettings(
                        minStake: minStake,
                        lockDuration: lockDuration,
                        cooldown: cooldown,
                      ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Fetch wallet's token balance for the pool's mint
  Future<BigInt> _fetchWalletBalance(String owner) async {
    try {
      // Check both SPL Token and Token2022
      final splAccounts = await _rpc.getTokenAccountsByOwner(owner);
      final t22Accounts = await _rpc.getTokenAccountsByOwner(
        owner,
        token2022: true,
      );
      final allAccounts = [...splAccounts, ...t22Accounts];
      var total = BigInt.zero;
      for (final account in allAccounts) {
        if (account.mint == pool.mint) {
          total += account.amount;
        }
      }
      return total;
    } catch (e) {
      return BigInt.zero;
    }
  }

  /// Determine the token program for this pool's mint
  Future<String> _getTokenProgram() async {
    final info = await _rpc.getAccountInfoFull(pool.mint);
    if (info?.owner == token2022ProgramId) return token2022ProgramId;
    return splTokenProgramId;
  }

  Future<void> _handleAdminAction(String action, BigInt amount) async {
    final wallet = context.read<WalletService>();
    if (!wallet.isConnected) return;
    if (!mounted) return;

    setState(() => _staking = true);
    try {
      final blockhash = await _rpc.getLatestBlockhash();
      final instructions = <SolanaInstruction>[];

      switch (action) {
        case 'depositRewards':
          instructions.add(
            createDepositRewardsIx(
              pool: pool.address,
              depositor: wallet.publicKey!,
              amount: amount,
            ),
          );
        default:
          return;
      }

      final tx = buildTransaction(
        recentBlockhash: blockhash,
        feePayer: wallet.publicKey!,
        instructions: instructions,
      );
      if (!mounted) return;
      final sigs = await authorizeAndSignAndSend(context, [
        Uint8List.fromList(tx),
      ]);
      if (!mounted) return;
      if (sigs == null) return; // cancelled / not authorized
      final sig = sigs.first;
      if (sig != null) {
        context.showSnackBar(
          SnackBar(
            content: Text(
              '${context.l10n.transactionSubmittedTitle}: ${sig.substring(0, 8)}...',
            ),
          ),
        );
      }
    } catch (e) {
      logError('[StakingDetail._handleAdminAction] $action error: $e');
      if (!mounted) return;
      showWalletError(context, e);
    } finally {
      if (mounted) {
        setState(() => _staking = false);
        _refreshAfterStakeTx(wallet);
      }
    }
  }

  /// Refresh after a staking tx. `notifyTxCommitted()` covers balances + the
  /// dashboard token list (with its own service-level delayed re-polls);
  /// `refreshAfterTx` re-runs the pool-specific `_loadUserStake()` now + on the
  /// confirmation-delay schedule (the screen stays mounted). See
  /// BALANCE_REFRESH_SPEC.md (Gap 1 / Gap 3).
  void _refreshAfterStakeTx(WalletService wallet) {
    refreshAfterTx(_loadUserStake);
    wallet.notifyTxCommitted();
  }

  Future<void> _handleUpdateSettings({
    BigInt? minStake,
    BigInt? lockDuration,
    BigInt? cooldown,
  }) async {
    final wallet = context.read<WalletService>();
    if (!wallet.isConnected) return;
    if (!mounted) return;

    setState(() => _staking = true);
    try {
      final blockhash = await _rpc.getLatestBlockhash();
      final ix = createUpdatePoolSettingsIx(
        pool: pool.address,
        authority: wallet.publicKey!,
        minStakeAmount: minStake,
        lockDurationSeconds: lockDuration,
        unstakeCooldownSeconds: cooldown,
      );
      final tx = buildTransaction(
        recentBlockhash: blockhash,
        feePayer: wallet.publicKey!,
        instructions: [ix],
      );
      if (!mounted) return;
      final sigs = await authorizeAndSignAndSend(context, [
        Uint8List.fromList(tx),
      ]);
      if (!mounted) return;
      if (sigs == null) return; // cancelled / not authorized
      final sig = sigs.first;
      if (sig != null) {
        context.showSnackBar(
          SnackBar(
            content: Text('Settings updated: ${sig.substring(0, 8)}...'),
          ),
        );
      }
    } catch (e) {
      logError('[StakingDetail._handleUpdateSettings] update error: $e');
      if (!mounted) return;
      showWalletError(context, e);
    } finally {
      if (mounted) {
        setState(() => _staking = false);
        _refreshAfterStakeTx(wallet);
      }
    }
  }

  Future<void> _handleAction(String action, {BigInt? unstakeAmount}) async {
    final wallet = context.read<WalletService>();
    final user = wallet.publicKey;
    if (!mounted || _staking || !wallet.isConnected || user == null) return;
    if (action == 'completeUnstake' &&
        (_userStake?.owner != user ||
            _userStake?.isReadyToWithdraw(pool, DateTime.now()) != true)) {
      return;
    }

    setState(() => _staking = true);

    try {
      final blockhash = await _rpc.getLatestBlockhash();
      final tokenProgramId = await _getTokenProgram();
      if (!mounted || wallet.publicKey != user) return;

      final instructions = <SolanaInstruction>[];

      switch (action) {
        case 'stake':
          final amountText = _stakeController.text.trim();
          if (amountText.isEmpty) return;
          final amount = parseTokenAmount(amountText, pool.tokenDecimals);
          if (amount == null || amount <= BigInt.zero) return;
          final beneficiary = _beneficiaryController.text.trim();
          final livePool = await _rpc.getStakingPool(pool.address);
          if (!mounted || wallet.publicKey != user) return;
          if (livePool == null || livePool.mint != pool.mint) {
            throw StateError('Could not read the current staking pool');
          }
          if (amount < livePool.minStakeAmount) {
            if (mounted) {
              final l10n = context.l10n;
              context.showSnackBar(
                SnackBar(
                  content: Text(
                    l10n.stakingBelowMinimum(
                      formatTokenAmount(
                        livePool.minStakeAmount,
                        pool.tokenDecimals,
                      ),
                      pool.tokenSymbol ?? '',
                    ),
                  ),
                ),
              );
            }
            return;
          }
          if (livePool.needsSyncBeforeStake(DateTime.now())) {
            instructions.add(createSyncPoolIx(pool: pool.address));
          }
          if (beneficiary.length >= 32) {
            instructions.add(
              createStakeOnBehalfIx(
                pool: pool.address,
                mint: pool.mint,
                staker: user,
                beneficiary: beneficiary,
                amount: amount,
                tokenProgramId: tokenProgramId,
              ),
            );
          } else {
            instructions.add(
              createStakeIx(
                pool: pool.address,
                mint: pool.mint,
                user: user,
                amount: amount,
                tokenProgramId: tokenProgramId,
              ),
            );
          }
        case 'claim':
          instructions.add(
            createClaimRewardsIx(pool: pool.address, user: user),
          );
        case 'requestUnstake':
          if (_userStake == null || unstakeAmount == null) return;
          instructions.add(
            createRequestUnstakeIx(
              pool: pool.address,
              user: user,
              amount: unstakeAmount,
            ),
          );
        case 'unstake':
          if (_userStake == null || unstakeAmount == null) return;
          instructions.add(
            createUnstakeIx(
              pool: pool.address,
              mint: pool.mint,
              user: user,
              amount: unstakeAmount,
              tokenProgramId: tokenProgramId,
            ),
          );
        case 'completeUnstake':
          instructions.add(
            createCompleteUnstakeIx(
              pool: pool.address,
              mint: pool.mint,
              user: user,
              tokenProgramId: tokenProgramId,
            ),
          );
        case 'cancelUnstake':
          instructions.add(
            createCancelUnstakeRequestIx(pool: pool.address, user: user),
          );
        case 'closeAccount':
          instructions.add(
            createCloseStakeAccountIx(pool: pool.address, user: user),
          );
        default:
          return;
      }

      final tx = buildTransaction(
        recentBlockhash: blockhash,
        feePayer: user,
        instructions: instructions,
      );

      if (!mounted) return;
      final sigs = await authorizeAndSignAndSend(context, [
        Uint8List.fromList(tx),
      ]);
      if (!mounted) return;
      if (sigs == null) return; // cancelled / not authorized
      final sig = sigs.first;
      if (sig != null) {
        context.showSnackBar(
          SnackBar(
            content: Text(
              '${context.l10n.transactionSubmittedTitle}: ${sig.substring(0, 8)}...',
            ),
          ),
        );
        _stakeController.clear();
        _beneficiaryController.clear();
        _unstakeController.clear();
      } else if (wallet.error != null) {
        logError(
          '[StakingDetail._handleAction] $action wallet error: ${wallet.error}',
        );
        showWalletError(context, wallet.error ?? 'Something went wrong');
        wallet.clearError();
      }
    } catch (e) {
      logError('[StakingDetail._handleAction] $action error: $e');
      if (!mounted) return;
      showWalletError(context, e);
    } finally {
      if (mounted) {
        setState(() => _staking = false);
        _refreshAfterStakeTx(wallet);
      }
    }
  }
}

class _PoolStatsSection extends StatelessWidget {
  final StakingPool pool;

  const _PoolStatsSection({required this.pool});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.stakingPoolStatsSection,
          style: context.tibaneMono(
            fontSize: 10,
            color: context.tibaneColors.textDim,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: StatCard(
                label: l10n.stakingTotalStaked,
                value: formatTokenAmount(pool.totalStaked, pool.tokenDecimals),
                icon: Icons.lock,
                tooltip: l10n.stakingTotalStakedTooltip,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: StatCard(
                label: l10n.stakingRewards,
                value: '${formatSol(pool.rewardBalance, decimals: 3)} SOL',
                valueColor: context.tibaneColors.warning,
                icon: Icons.diamond,
                tooltip: l10n.stakingRewardsTooltip,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: StatCard(
                label: l10n.stakingTau,
                value: pool.tauFormatted,
                subtitle: l10n.stakingDecayPeriod,
                icon: Icons.timer,
                tooltip: l10n.stakingTauTooltip,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: StatCard(
                label: l10n.stakingMembers,
                value: '${pool.memberCount}',
                icon: Icons.people,
                tooltip: l10n.stakingMembersTooltip,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

String _formatDuration(int seconds) {
  if (seconds <= 0) return 'Ready';
  final days = seconds ~/ 86400;
  final hours = (seconds % 86400) ~/ 3600;
  final mins = (seconds % 3600) ~/ 60;
  if (days > 0) return hours > 0 ? '${days}d ${hours}h' : '${days}d';
  if (hours > 0) return mins > 0 ? '${hours}h ${mins}m' : '${hours}h';
  if (mins > 0) return '${mins}m';
  return '${seconds}s';
}

class _UserStakeSection extends StatelessWidget {
  final StakingPool pool;
  final UserStake? userStake;
  final bool loading;
  final BigInt pendingRewards;
  final double weightPercent;

  const _UserStakeSection({
    required this.pool,
    required this.userStake,
    required this.loading,
    required this.pendingRewards,
    required this.weightPercent,
  });

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return TibaneCard(
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(20),
            child: CircularProgressIndicator(
              color: context.tibaneColors.orange,
            ),
          ),
        ),
      );
    }

    if (userStake == null ||
        (userStake!.amount == BigInt.zero && !userStake!.hasUnstakeRequest)) {
      return TibaneCard(
        child: Column(
          children: [
            Icon(
              Icons.account_balance,
              size: 32,
              color: context.tibaneColors.textDim,
            ),
            const SizedBox(height: 8),
            Text(
              context.l10n.stakingNoStakeInPool,
              style: context.textTheme.bodyMedium?.copyWith(
                color: context.tibaneColors.textMuted,
              ),
            ),
          ],
        ),
      );
    }

    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.stakingYourStakeSection,
          style: context.tibaneMono(
            fontSize: 10,
            color: context.tibaneColors.textDim,
          ),
        ),
        const SizedBox(height: 12),
        TibaneCard(
          child: Column(
            children: [
              // Staked amount
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.stakingStaked,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                  Text(
                    '${formatTokenAmount(userStake!.amount, pool.tokenDecimals)} ${pool.tokenSymbol ?? ''}',
                    style: TextStyle(
                      color: context.tibaneColors.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Weight
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.stakingWeight,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                  Text(
                    '${weightPercent.toStringAsFixed(1)}%',
                    style: TextStyle(
                      color: weightPercent > 90
                          ? context.tibaneColors.cyan
                          : weightPercent > 50
                          ? context.tibaneColors.warning
                          : context.tibaneColors.orange,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Weight progress bar
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: weightPercent / 100,
                  backgroundColor: context.tibaneColors.inset,
                  color: weightPercent > 90
                      ? context.tibaneColors.cyan
                      : weightPercent > 50
                      ? context.tibaneColors.warning
                      : context.tibaneColors.orange,
                  minHeight: 6,
                ),
              ),
              const SizedBox(height: 12),
              // Pending rewards
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.stakingPendingRewards,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                  Text(
                    '${formatSol(pendingRewards)} SOL',
                    style: TextStyle(
                      color: context.tibaneColors.warning,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              // Unstake request with cooldown status
              if (userStake!.hasUnstakeRequest) ...[
                const SizedBox(height: 12),
                Builder(
                  builder: (context) {
                    final l10n = context.l10n;
                    final now = DateTime.now();
                    final elapsed =
                        now.millisecondsSinceEpoch ~/ 1000 -
                        userStake!.unstakeRequestTime.toInt();
                    final required = pool.unstakeCooldownSeconds.toInt();
                    final cooldownDone = userStake!.isReadyToWithdraw(
                      pool,
                      now,
                    );
                    final progress = required > 0
                        ? (elapsed / required).clamp(0.0, 1.0)
                        : 1.0;

                    final badgeColor = cooldownDone
                        ? const Color(0xFF4CAF50)
                        : context.tibaneColors.orange;
                    final bgColor = cooldownDone
                        ? const Color(0xFF4CAF50).withValues(alpha: 0.08)
                        : context.tibaneColors.orange.withValues(alpha: 0.08);
                    final borderColor = cooldownDone
                        ? const Color(0xFF4CAF50).withValues(alpha: 0.2)
                        : context.tibaneColors.orange.withValues(alpha: 0.2);

                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: borderColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                cooldownDone
                                    ? Icons.check_circle
                                    : Icons.schedule,
                                size: 16,
                                color: badgeColor,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  l10n.stakingUnstakeRequest(
                                    formatTokenAmount(
                                      userStake!.unstakeRequestAmount,
                                      pool.tokenDecimals,
                                    ),
                                  ),
                                  style: TextStyle(
                                    color: badgeColor,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: badgeColor.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  cooldownDone
                                      ? l10n.stakingCooldownReady
                                      : _formatDuration(required - elapsed),
                                  style: TextStyle(
                                    color: badgeColor,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (!cooldownDone && required > 0) ...[
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                value: progress,
                                backgroundColor: context.tibaneColors.inset,
                                color: context.tibaneColors.warning,
                                minHeight: 4,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _ActionsSection extends StatelessWidget {
  final StakingPool pool;
  final UserStake userStake;
  final bool busy;
  final BigInt pendingRewards;
  final TextEditingController unstakeController;
  final void Function(String, {BigInt? amount}) onAction;

  const _ActionsSection({
    required this.pool,
    required this.userStake,
    required this.busy,
    required this.pendingRewards,
    required this.unstakeController,
    required this.onAction,
  });

  void _setUnstakePercent(int pct) {
    final raw = userStake.amount * BigInt.from(pct) ~/ BigInt.from(100);
    final divisor = BigInt.from(10).pow(pool.tokenDecimals);
    final whole = raw ~/ divisor;
    final frac = raw % divisor;
    final fracStr = frac.toString().padLeft(pool.tokenDecimals, '0');
    // Trim trailing zeros
    var trimmed = fracStr.replaceAll(RegExp(r'0+$'), '');
    unstakeController.text = trimmed.isEmpty ? '$whole' : '$whole.$trimmed';
  }

  BigInt? _parseUnstakeAmount() {
    final text = unstakeController.text.trim();
    if (text.isEmpty) return null;
    final amount = parseTokenAmount(text, pool.tokenDecimals);
    return amount != null && amount > BigInt.zero ? amount : null;
  }

  /// Modal confirmation for the two destructive, single-tap unstake
  /// paths: `Unstake` on no-cooldown pools (tokens leave the stake
  /// account immediately) and `Complete Unstake` on cooldown pools
  /// (the tx that actually releases the requested tokens). The
  /// reversible actions — `Request Unstake` and `Cancel` — are not
  /// guarded; cancelling a request keeps the stake intact, and a
  /// request can itself be cancelled before the cooldown elapses.
  Future<bool> _confirmDestructive(
    BuildContext context, {
    required String title,
    required String body,
    required String confirmLabel,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final l10n = ctx.l10n;
        return AlertDialog(
          backgroundColor: context.tibaneColors.card,
          title: Text(title),
          content: Text(
            body,
            style: TextStyle(color: context.tibaneColors.textMuted),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.actionCancel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                confirmLabel,
                style: TextStyle(color: context.tibaneColors.error),
              ),
            ),
          ],
        );
      },
    );
    return result == true;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hasCooldown = pool.unstakeCooldownSeconds > BigInt.zero;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.stakingActionsSection,
          style: context.tibaneMono(
            fontSize: 10,
            color: context.tibaneColors.textDim,
          ),
        ),
        const SizedBox(height: 12),
        // Claim rewards
        if (pendingRewards > BigInt.zero) ...[
          GradientButton(
            label: l10n.stakingClaimRewards(formatSol(pendingRewards)),
            icon: Icons.diamond,
            onPressed: busy ? null : () => onAction('claim'),
            expanded: true,
          ),
          const SizedBox(height: 12),
        ],
        // Unstake section
        if (userStake.hasUnstakeRequest) ...[
          // Pending unstake request
          Builder(
            builder: (context) {
              final l10n = context.l10n;
              final cooldownDone = userStake.isReadyToWithdraw(
                pool,
                DateTime.now(),
              );

              return TibaneCard(
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SecondaryButton(
                            label: cooldownDone
                                ? l10n.stakingCompleteUnstake
                                : l10n.stakingCoolingDown,
                            icon: cooldownDone
                                ? Icons.lock_open
                                : Icons.hourglass_top,
                            onPressed: cooldownDone && !busy
                                ? () async {
                                    final amountStr = formatTokenAmount(
                                      userStake.unstakeRequestAmount,
                                      pool.tokenDecimals,
                                    );
                                    final symbol = pool.tokenSymbol ?? 'tokens';
                                    final ok = await _confirmDestructive(
                                      context,
                                      title: l10n.stakingCompleteUnstakeTitle,
                                      body: l10n.stakingCompleteUnstakeBody(
                                        amountStr,
                                        symbol,
                                      ),
                                      confirmLabel: l10n.stakingCompleteUnstake,
                                    );
                                    if (ok) onAction('completeUnstake');
                                  }
                                : null,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SecondaryButton(
                            label: l10n.actionCancel,
                            icon: Icons.cancel_outlined,
                            onPressed: busy
                                ? null
                                : () => onAction('cancelUnstake'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        ] else ...[
          // Unstake input with % quick buttons
          Builder(
            builder: (context) {
              final l10n = context.l10n;
              // Check lock state
              final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
              final lockDuration = pool.lockDurationSeconds.toInt();
              final unlockTime = userStake.lastStakeTime.toInt() + lockDuration;
              final isLocked = lockDuration > 0 && now < unlockTime;
              final lockRemaining = isLocked ? unlockTime - now : 0;

              return TibaneCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.stakingUnstakeTitle,
                      style: TextStyle(
                        color: context.tibaneColors.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.stakingStakedAmount(
                        formatTokenAmount(userStake.amount, pool.tokenDecimals),
                        pool.tokenSymbol ?? '',
                      ),
                      style: context.tibaneMono(
                        fontSize: 11,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                    // Lock notice
                    if (isLocked) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Colors.red.withValues(alpha: 0.2),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.lock, size: 14, color: Colors.red),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n.stakingLockedFor(
                                  _formatDuration(lockRemaining),
                                ),
                                style: const TextStyle(
                                  color: Colors.red,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    // % quick buttons
                    Row(
                      children: [
                        for (final pct in [25, 50, 75]) ...[
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: GestureDetector(
                                onTap: isLocked
                                    ? null
                                    : () => _setUnstakePercent(pct),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: context.tibaneColors.inset,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: context.tibaneColors.border,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    '$pct%',
                                    style: context.tibaneMono(
                                      fontSize: 11,
                                      color: isLocked
                                          ? context.tibaneColors.textDim
                                          : context.tibaneColors.orange,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                        Expanded(
                          child: GestureDetector(
                            onTap: isLocked
                                ? null
                                : () => _setUnstakePercent(100),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              decoration: BoxDecoration(
                                color: isLocked
                                    ? context.tibaneColors.inset
                                    : context.tibaneColors.orange.withValues(
                                        alpha: 0.1,
                                      ),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: isLocked
                                      ? context.tibaneColors.border
                                      : context.tibaneColors.orange.withValues(
                                          alpha: 0.3,
                                        ),
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                l10n.sendMax,
                                style: context.tibaneMono(
                                  fontSize: 11,
                                  color: isLocked
                                      ? context.tibaneColors.textDim
                                      : context.tibaneColors.orange,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: unstakeController,
                      enabled: !isLocked,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        hintText: isLocked
                            ? l10n.stakingTokensLocked
                            : l10n.stakingAmountToUnstake,
                        suffixText: pool.tokenSymbol,
                      ),
                    ),
                    const SizedBox(height: 12),
                    ListenableBuilder(
                      listenable: unstakeController,
                      builder: (context, _) {
                        final l10n = context.l10n;
                        final amount = _parseUnstakeAmount();
                        return SecondaryButton(
                          label: isLocked
                              ? l10n.stakingLockedButton(
                                  _formatDuration(lockRemaining),
                                )
                              : hasCooldown
                              ? l10n.stakingRequestUnstake
                              : l10n.stakingUnstakeButton,
                          icon: isLocked ? Icons.lock : Icons.lock_open,
                          expanded: true,
                          onPressed: !isLocked && amount != null
                              ? () async {
                                  if (hasCooldown) {
                                    // Reversible — can be cancelled before
                                    // cooldown elapses. No confirmation.
                                    onAction('requestUnstake', amount: amount);
                                    return;
                                  }
                                  final amountStr = formatTokenAmount(
                                    amount,
                                    pool.tokenDecimals,
                                  );
                                  final symbol = pool.tokenSymbol ?? 'tokens';
                                  final ok = await _confirmDestructive(
                                    context,
                                    title: l10n.stakingUnstakeConfirmTitle,
                                    body: l10n.stakingUnstakeConfirmBody(
                                      amountStr,
                                      symbol,
                                    ),
                                    confirmLabel: l10n.stakingUnstakeButton,
                                  );
                                  if (ok) onAction('unstake', amount: amount);
                                }
                              : null,
                        );
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _WeightMilestonesSection extends StatelessWidget {
  final StakingPool pool;
  final double weightPercent;

  const _WeightMilestonesSection({
    required this.pool,
    required this.weightPercent,
  });

  @override
  Widget build(BuildContext context) {
    final tauDays = pool.tauSeconds.toInt() / 86400;
    if (tauDays <= 0) return const SizedBox.shrink();

    // Standard exponential milestones: 1τ=63.2%, 2τ=86.5%, 3τ=95%, 5τ=99.3%
    final milestones = [
      (days: tauDays, pct: 63.2, label: _formatDays(tauDays)),
      (days: tauDays * 2, pct: 86.5, label: _formatDays(tauDays * 2)),
      (days: tauDays * 3, pct: 95.0, label: _formatDays(tauDays * 3)),
      (days: tauDays * 5, pct: 99.3, label: _formatDays(tauDays * 5)),
    ];

    // Calculate days remaining to 90%, 95%, 99%
    final tau = pool.tauSeconds.toInt().toDouble();
    final upcoming = <({int pct, int daysLeft})>[];
    for (final target in [90, 95, 99]) {
      if (weightPercent < target) {
        // Solve: 1 - e^(-t/τ) = target/100 → t = -τ * ln(1 - target/100)
        final totalSeconds = -tau * _ln(1 - target / 100);
        // Current age from weight: t_current = -τ * ln(1 - weight/100)
        final currentAge = weightPercent > 0
            ? -tau * _ln(1 - weightPercent / 100)
            : 0.0;
        final remaining = totalSeconds - currentAge;
        if (remaining > 0) {
          upcoming.add((pct: target, daysLeft: (remaining / 86400).ceil()));
        }
      }
    }

    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.stakingWeightMilestonesSection,
          style: context.tibaneMono(
            fontSize: 10,
            color: context.tibaneColors.textDim,
          ),
        ),
        const SizedBox(height: 12),
        TibaneCard(
          child: Column(
            children: [
              // Milestone markers
              Row(
                children: [
                  for (var i = 0; i < milestones.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        children: [
                          Text(
                            '${milestones[i].pct}%',
                            style: context.tibaneMono(
                              fontSize: 11,
                              color: weightPercent >= milestones[i].pct
                                  ? context.tibaneColors.cyan
                                  : context.tibaneColors.textDim,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            milestones[i].label,
                            style: context.tibaneMono(
                              fontSize: 9,
                              color: context.tibaneColors.textDim,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            height: 4,
                            decoration: BoxDecoration(
                              color: weightPercent >= milestones[i].pct
                                  ? context.tibaneColors.cyan
                                  : context.tibaneColors.inset,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              // Days remaining
              if (upcoming.isNotEmpty) ...[
                const SizedBox(height: 12),
                for (final u in upcoming)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          l10n.stakingWeightPercent(u.pct.toString()),
                          style: context.tibaneMono(
                            fontSize: 11,
                            color: context.tibaneColors.textMuted,
                          ),
                        ),
                        Text(
                          l10n.stakingDaysRemaining(u.daysLeft.toString()),
                          style: context.tibaneMono(
                            fontSize: 11,
                            color: context.tibaneColors.warning,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  String _formatDays(double days) {
    if (days >= 365) return '${(days / 365).toStringAsFixed(1)}y';
    if (days >= 1) return '${days.round()}d';
    return '${(days * 24).round()}h';
  }

  double _ln(double x) => x > 0 ? log(x) : -999;
}

class _StakeInputSection extends StatelessWidget {
  final TextEditingController controller;
  final TextEditingController beneficiaryController;
  final StakingPool pool;
  final BigInt walletBalance;
  final bool staking;
  final VoidCallback onStake;

  const _StakeInputSection({
    required this.controller,
    required this.beneficiaryController,
    required this.pool,
    required this.walletBalance,
    required this.staking,
    required this.onStake,
  });

  @override
  Widget build(BuildContext context) {
    final displayBalance =
        walletBalance.toDouble() /
        BigInt.from(10).pow(pool.tokenDecimals).toDouble();

    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.stakingStakeTokensSection,
          style: context.tibaneMono(
            fontSize: 10,
            color: context.tibaneColors.textDim,
          ),
        ),
        const SizedBox(height: 12),
        TibaneCard(
          child: Column(
            children: [
              // Wallet balance display
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.stakingAvailable,
                    style: TextStyle(
                      color: context.tibaneColors.textMuted,
                      fontSize: 13,
                    ),
                  ),
                  Row(
                    children: [
                      Text(
                        '${formatTokenAmount(walletBalance, pool.tokenDecimals)} ${pool.tokenSymbol ?? ''}',
                        style: context.tibaneMono(
                          fontSize: 13,
                          color: context.tibaneColors.text,
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: walletBalance > BigInt.zero
                            ? () => controller.text = displayBalance
                                  .toStringAsFixed(pool.tokenDecimals)
                            : null,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: context.tibaneColors.orange.withValues(
                              alpha: 0.1,
                            ),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: context.tibaneColors.orange.withValues(
                                alpha: 0.3,
                              ),
                            ),
                          ),
                          child: Text(
                            l10n.sendMax,
                            style: context.tibaneMono(
                              fontSize: 10,
                              color: context.tibaneColors.orange,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  hintText: l10n.stakingAmountToStake,
                  suffixText: pool.tokenSymbol,
                ),
              ),
              if (pool.minStakeAmount > BigInt.zero) ...[
                const SizedBox(height: 8),
                Text(
                  l10n.stakingMinStake(
                    formatTokenAmount(pool.minStakeAmount, pool.tokenDecimals),
                  ),
                  style: context.tibaneMono(
                    fontSize: 11,
                    color: context.tibaneColors.textDim,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              // Stake on behalf
              TextField(
                controller: beneficiaryController,
                decoration: InputDecoration(
                  hintText: l10n.stakingStakeForAnotherWallet,
                  isDense: true,
                ),
                style: context.tibaneMono(fontSize: 11),
              ),
              const SizedBox(height: 16),
              ListenableBuilder(
                listenable: controller,
                builder: (context, _) => GradientButton(
                  label: context.l10n.stakingStakeButton,
                  icon: Icons.lock,
                  loading: staking,
                  expanded: true,
                  onPressed: controller.text.trim().isNotEmpty ? onStake : null,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AdminSection extends StatefulWidget {
  final StakingPool pool;
  final bool staking;
  final void Function(BigInt amount) onDepositRewards;
  final void Function({
    BigInt? minStake,
    BigInt? lockDuration,
    BigInt? cooldown,
  })
  onUpdateSettings;

  const _AdminSection({
    required this.pool,
    required this.staking,
    required this.onDepositRewards,
    required this.onUpdateSettings,
  });

  @override
  State<_AdminSection> createState() => _AdminSectionState();
}

class _AdminSectionState extends State<_AdminSection> {
  final _depositController = TextEditingController();
  final _minStakeController = TextEditingController();
  final _lockDurationController = TextEditingController();
  final _cooldownController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final pool = widget.pool;
    if (pool.minStakeAmount > BigInt.zero) {
      _minStakeController.text = formatTokenAmount(
        pool.minStakeAmount,
        pool.tokenDecimals,
      );
    }
    if (pool.lockDurationSeconds > BigInt.zero) {
      _lockDurationController.text = (pool.lockDurationSeconds.toInt() ~/ 3600)
          .toString();
    }
    if (pool.unstakeCooldownSeconds > BigInt.zero) {
      _cooldownController.text = (pool.unstakeCooldownSeconds.toInt() ~/ 3600)
          .toString();
    }
  }

  @override
  void dispose() {
    _depositController.dispose();
    _minStakeController.dispose();
    _lockDurationController.dispose();
    _cooldownController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.sectionAdmin,
          style: context.tibaneMono(
            fontSize: 10,
            color: context.tibaneColors.textDim,
          ),
        ),
        const SizedBox(height: 12),
        // Deposit rewards
        TibaneCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.stakingDepositRewards,
                style: TextStyle(
                  color: context.tibaneColors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.stakingCurrentRewards(
                  formatSol(widget.pool.rewardBalance),
                ),
                style: context.tibaneMono(
                  fontSize: 11,
                  color: context.tibaneColors.textMuted,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _depositController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  hintText: l10n.stakingSolAmount,
                  suffixText: 'SOL',
                ),
              ),
              const SizedBox(height: 12),
              ListenableBuilder(
                listenable: _depositController,
                builder: (context, _) {
                  final l10n = context.l10n;
                  final lamports = parseTokenAmount(_depositController.text, 9);
                  final valid = lamports != null && lamports > BigInt.zero;
                  return SecondaryButton(
                    label: l10n.stakingDeposit,
                    icon: Icons.add_circle,
                    expanded: true,
                    onPressed: valid && !widget.staking
                        ? () {
                            widget.onDepositRewards(lamports);
                            _depositController.clear();
                          }
                        : null,
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Update pool settings
        TibaneCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.stakingPoolSettings,
                style: TextStyle(
                  color: context.tibaneColors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _minStakeController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  hintText: l10n.stakingMinStakeAmount,
                  suffixText: widget.pool.tokenSymbol,
                  labelText: l10n.stakingMinStakeLabel,
                  labelStyle: TextStyle(
                    color: context.tibaneColors.textDim,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _lockDurationController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  hintText: l10n.stakingLockDurationHours,
                  suffixText: 'hours',
                  labelText: l10n.stakingLockDurationLabel,
                  labelStyle: TextStyle(
                    color: context.tibaneColors.textDim,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _cooldownController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  hintText: l10n.stakingUnstakeCooldownHours,
                  suffixText: 'hours',
                  labelText: l10n.stakingUnstakeCooldownLabel,
                  labelStyle: TextStyle(
                    color: context.tibaneColors.textDim,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SecondaryButton(
                label: l10n.stakingUpdateSettings,
                icon: Icons.settings,
                expanded: true,
                onPressed: widget.staking
                    ? null
                    : () {
                        BigInt? minStake;
                        BigInt? lockDuration;
                        BigInt? cooldown;

                        final minText = _minStakeController.text.trim();
                        if (minText.isNotEmpty) {
                          minStake = parseTokenAmount(
                            minText,
                            widget.pool.tokenDecimals,
                          );
                          if (minStake == null) return;
                        }
                        final lockText = _lockDurationController.text.trim();
                        if (lockText.isNotEmpty) {
                          final h = int.tryParse(lockText);
                          if (h != null) lockDuration = BigInt.from(h * 3600);
                        }
                        final cdText = _cooldownController.text.trim();
                        if (cdText.isNotEmpty) {
                          final h = int.tryParse(cdText);
                          if (h != null) cooldown = BigInt.from(h * 3600);
                        }

                        widget.onUpdateSettings(
                          minStake: minStake,
                          lockDuration: lockDuration,
                          cooldown: cooldown,
                        );
                      },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PoolInfoSection extends StatelessWidget {
  final StakingPool pool;

  const _PoolInfoSection({required this.pool});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.stakingPoolInfoSection,
          style: context.tibaneMono(
            fontSize: 10,
            color: context.tibaneColors.textDim,
          ),
        ),
        const SizedBox(height: 12),
        TibaneCard(
          child: Column(
            children: [
              _InfoRow(
                label: l10n.stakingPoolLabel,
                value: shortenAddress(pool.address),
                copyValue: pool.address,
                tooltip: l10n.stakingPoolTooltip,
              ),
              _InfoRow(
                label: l10n.labelMint,
                value: shortenAddress(pool.mint),
                copyValue: pool.mint,
                tooltip: l10n.stakingMintTooltip,
              ),
              _InfoRow(
                label: l10n.stakingAuthorityLabel,
                value: shortenAddress(pool.authority),
                copyValue: pool.authority,
                tooltip: l10n.stakingAuthorityTooltip,
              ),
              _InfoRow(
                label: l10n.stakingTau,
                value: _formatDuration(pool.tauSeconds.toInt()),
                tooltip: l10n.stakingTauInfoTooltip,
              ),
              if (pool.lockDurationSeconds > BigInt.zero)
                _InfoRow(
                  label: l10n.stakingLockLabel,
                  value: _formatDuration(pool.lockDurationSeconds.toInt()),
                  tooltip: l10n.stakingLockTooltip,
                ),
              if (pool.unstakeCooldownSeconds > BigInt.zero)
                _InfoRow(
                  label: l10n.stakingCooldownLabel,
                  value: _formatDuration(pool.unstakeCooldownSeconds.toInt()),
                  tooltip: l10n.stakingCooldownTooltip,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;
  final String? copyValue;
  final String? tooltip;

  const _InfoRow({
    required this.label,
    required this.value,
    this.copyValue,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final valueWidget = Text(value, style: context.tibaneMono(fontSize: 12));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: context.tibaneColors.textMuted,
                  fontSize: 13,
                ),
              ),
              if (tooltip != null) ...[
                const SizedBox(width: 6),
                InfoIcon(message: tooltip!),
              ],
            ],
          ),
          if (copyValue != null)
            InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () {
                Clipboard.setData(ClipboardData(text: copyValue!));
                context.showSnackBar(
                  SnackBar(
                    content: Text(context.l10n.addressCopied),
                    duration: const Duration(seconds: 1),
                  ),
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    valueWidget,
                    const SizedBox(width: 6),
                    Icon(
                      Icons.copy,
                      size: 12,
                      color: context.tibaneColors.textDim,
                    ),
                  ],
                ),
              ),
            )
          else
            valueWidget,
        ],
      ),
    );
  }
}
