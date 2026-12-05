import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../constants/solana_constants.dart';
import '../../models/staking_pool.dart';
import '../../services/rpc_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import '../../l10n/l10n.dart';
import '../../utils/log.dart';
import '../../utils/wallet_error.dart';
import '../../utils/context_extensions.dart';

class StakingMembersScreen extends StatefulWidget {
  final StakingPool pool;

  const StakingMembersScreen({super.key, required this.pool});

  @override
  State<StakingMembersScreen> createState() => _StakingMembersScreenState();
}

enum _SortField { rank, amount, weight, pending, immature, stakedSince }

class _StakingMembersScreenState extends State<StakingMembersScreen> {
  final _rpc = RpcService();
  List<_MemberRow>? _members;
  bool _loading = false;
  String? _error;
  _SortField _sortField = _SortField.amount;
  bool _sortAsc = false;

  StakingPool get pool => widget.pool;

  @override
  void initState() {
    super.initState();
    _loadMembers();
  }

  @override
  void dispose() {
    _rpc.dispose();
    super.dispose();
  }

  Future<void> _loadMembers() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final stakes = await _rpc.getUserStakesForPool(pool.address);

      final members = stakes.map((s) {
        final weight = calculateWeightPercent(pool, s.stake);
        final pending = estimatePendingRewards(pool, s.stake);
        final immature = estimateImmatureRewards(pool, s.stake);
        return _MemberRow(
          owner: s.stake.owner,
          amount: s.stake.amount,
          weightPercent: weight,
          pending: pending,
          immature: immature,
          stakeTime: s.stake.stakeTime,
        );
      }).toList();

      // Sort by amount descending initially
      members.sort((a, b) => b.amount.compareTo(a.amount));

      setState(() {
        _members = members;
        _loading = false;
      });
    } catch (e) {
      logError('[StakingMembers._loadMembers] load error: $e');
      setState(() {
        _error = walletErrorMessageForContext(context, e);
        _loading = false;
      });
    }
  }

  void _sort(_SortField field) {
    if (_sortField == field) {
      _sortAsc = !_sortAsc;
    } else {
      _sortField = field;
      _sortAsc = false;
    }
    _members?.sort((a, b) {
      int cmp;
      switch (_sortField) {
        case _SortField.rank:
        case _SortField.amount:
          cmp = a.amount.compareTo(b.amount);
        case _SortField.weight:
          cmp = a.weightPercent.compareTo(b.weightPercent);
        case _SortField.pending:
          cmp = a.pending.compareTo(b.pending);
        case _SortField.immature:
          cmp = a.immature.compareTo(b.immature);
        case _SortField.stakedSince:
          cmp = a.stakeTime.compareTo(b.stakeTime);
      }
      return _sortAsc ? cmp : -cmp;
    });
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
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
            Expanded(
              child: Text(
                l10n.stakingMembersTitle(
                  pool.tokenSymbol ?? l10n.stakingPoolLabel,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            onPressed: _loading ? null : _loadMembers,
            icon: const Icon(Icons.refresh, size: 20),
            color: context.tibaneColors.textMuted,
          ),
        ],
      ),
      body: _loading
          ? Center(
              child: CircularProgressIndicator(
                color: context.tibaneColors.orange,
              ),
            )
          : _error != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 48,
                    color: context.tibaneColors.error,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _error!,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: _loadMembers,
                    child: Text(l10n.actionRetry),
                  ),
                ],
              ),
            )
          : _buildContent(),
    );
  }

  Widget _buildContent() {
    final l10n = context.l10n;
    final members = _members;
    if (members == null || members.isEmpty) {
      return Center(
        child: Text(
          l10n.stakingNoMembersFound,
          style: TextStyle(color: context.tibaneColors.textMuted),
        ),
      );
    }

    return Column(
      children: [
        // Pool summary
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: StatCard(
                  label: l10n.stakingTotalStaked,
                  value: formatTokenAmount(
                    pool.totalStaked,
                    pool.tokenDecimals,
                  ),
                  icon: Icons.lock,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: StatCard(
                  label: l10n.stakingMembers,
                  value: '${members.length}',
                  icon: Icons.people,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: StatCard(
                  label: l10n.stakingTau,
                  value: pool.tauFormatted,
                  icon: Icons.timer,
                ),
              ),
            ],
          ),
        ),
        // Sort header
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              _sortChip('#', _SortField.rank, width: 32),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  l10n.labelAddress,
                  style: context.tibaneMono(
                    fontSize: 10,
                    color: context.tibaneColors.textDim,
                  ),
                ),
              ),
              _sortChip(l10n.stakingAmount, _SortField.amount),
              _sortChip(l10n.stakingWeightPct, _SortField.weight),
              _sortChip(l10n.stakingPending, _SortField.pending),
            ],
          ),
        ),
        const SizedBox(height: 4),
        // Members list
        Expanded(
          child: RefreshIndicator(
            color: context.tibaneColors.orange,
            onRefresh: _loadMembers,
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: members.length,
              itemBuilder: (context, index) {
                final m = members[index];
                return _MemberTile(
                  rank: index + 1,
                  member: m,
                  pool: pool,
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: m.owner));
                    context.showSnackBar(
                      SnackBar(content: Text(context.l10n.addressCopied)),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _sortChip(String label, _SortField field, {double? width}) {
    final isActive = _sortField == field;
    return GestureDetector(
      onTap: () => _sort(field),
      child: SizedBox(
        width: width ?? 64,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: context.tibaneMono(
                fontSize: 10,
                color: isActive
                    ? context.tibaneColors.orange
                    : context.tibaneColors.textDim,
              ),
            ),
            if (isActive)
              Icon(
                _sortAsc ? Icons.arrow_upward : Icons.arrow_downward,
                size: 10,
                color: context.tibaneColors.orange,
              ),
          ],
        ),
      ),
    );
  }
}

class _MemberRow {
  final String owner;
  final BigInt amount;
  final double weightPercent;
  final BigInt pending;
  final BigInt immature;
  final BigInt stakeTime;

  _MemberRow({
    required this.owner,
    required this.amount,
    required this.weightPercent,
    required this.pending,
    required this.immature,
    required this.stakeTime,
  });
}

class _MemberTile extends StatelessWidget {
  final int rank;
  final _MemberRow member;
  final StakingPool pool;
  final VoidCallback onTap;

  const _MemberTile({
    required this.rank,
    required this.member,
    required this.pool,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: TibaneCard(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        onTap: onTap,
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Text(
                '$rank',
                style: context.tibaneMono(
                  fontSize: 11,
                  color: rank <= 3
                      ? context.tibaneColors.warning
                      : context.tibaneColors.textDim,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    shortenAddress(member.owner, chars: 4),
                    style: context.tibaneMono(
                      fontSize: 12,
                      color: context.tibaneColors.textMuted,
                    ),
                  ),
                  Row(
                    children: [
                      Text(
                        formatTokenAmount(member.amount, pool.tokenDecimals),
                        style: context.tibaneMono(
                          fontSize: 10,
                          color: context.tibaneColors.text,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatStakeAge(member.stakeTime),
                        style: context.tibaneMono(
                          fontSize: 9,
                          color: context.tibaneColors.textDim,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${member.weightPercent.toStringAsFixed(1)}%',
                  style: context.tibaneMono(
                    fontSize: 11,
                    color: member.weightPercent > 90
                        ? context.tibaneColors.cyan
                        : member.weightPercent > 50
                        ? context.tibaneColors.warning
                        : context.tibaneColors.orange,
                  ),
                ),
                if (member.pending > BigInt.zero)
                  Text(
                    '${formatSol(member.pending, decimals: 4)} SOL',
                    style: context.tibaneMono(
                      fontSize: 9,
                      color: context.tibaneColors.warning,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _formatStakeAge(BigInt stakeTimestamp) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final age = now - stakeTimestamp.toInt();
    if (age < 3600) return '${age ~/ 60}m';
    if (age < 86400) return '${age ~/ 3600}h';
    return '${age ~/ 86400}d';
  }
}
