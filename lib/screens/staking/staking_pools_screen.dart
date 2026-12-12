import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../constants/solana_constants.dart';
import '../../models/staking_pool.dart';
import '../../services/chiefstaker_api.dart';
import '../../services/uk_compliance_service.dart';
import '../../theme/tibane_theme.dart';
import '../../widgets/tibane_card.dart';
import '../../widgets/token_icon.dart';
import 'staking_detail_screen.dart';
import 'my_staked_screen.dart';
import '../../l10n/l10n.dart';
import '../../utils/log.dart';
import '../../utils/wallet_error.dart';
import '../../utils/context_extensions.dart';

const _pillHeight = 32 * 1.15;
const _pillBaseFontSize = 11 * 1.15;

class StakingPoolsScreen extends StatefulWidget {
  const StakingPoolsScreen({super.key});

  @override
  State<StakingPoolsScreen> createState() => _StakingPoolsScreenState();
}

class _StakingPoolsScreenState extends State<StakingPoolsScreen> {
  final _api = ChiefStakerApi();
  final _searchController = TextEditingController();
  List<StakingPool> _pools = [];
  bool _loading = true;
  String? _error;
  String _sortBy = 'members';
  bool _showingMyStaked = false;

  @override
  void initState() {
    super.initState();
    _loadPools();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPools() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final pools = await _api.listPools();
      if (!mounted) return;
      setState(() {
        _pools = pools;
        _loading = false;
      });
    } catch (e) {
      logError('[StakingPools._loadPools] load error: $e');
      if (!mounted) return;
      setState(() {
        _error = walletErrorMessageForContext(context, e);
        _loading = false;
      });
    }
  }

  List<StakingPool> get _filteredPools {
    var pools = _pools.toList();

    // Search filter
    final query = _searchController.text.toLowerCase();
    if (query.isNotEmpty) {
      pools = pools.where((p) {
        return (p.tokenName?.toLowerCase().contains(query) ?? false) ||
            (p.tokenSymbol?.toLowerCase().contains(query) ?? false) ||
            p.mint.toLowerCase().contains(query);
      }).toList();
    }

    // Sort
    switch (_sortBy) {
      case 'staked':
        pools.sort((a, b) => b.totalStaked.compareTo(a.totalStaked));
      case 'mcap':
        pools.sort((a, b) => (b.marketCap ?? -1).compareTo(a.marketCap ?? -1));
      default: // members
        pools.sort((a, b) => b.memberCount.compareTo(a.memberCount));
    }

    return pools;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (context.watch<UkComplianceService>().isUk) {
      return const _StakingUnavailableInRegion();
    }
    return Column(
      children: [
        // Header
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.stakingPoolsTitle,
                      style: context.textTheme.titleLarge,
                    ),
                    Text(
                      l10n.stakingPoolsCount(_pools.length.toString()),
                      style: context.tibaneMono(
                        fontSize: 12,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: _loading ? null : _loadPools,
                icon: const Icon(Icons.refresh, size: 20),
                color: context.tibaneColors.textMuted,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // Search
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: TextField(
            controller: _searchController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: l10n.stakingSearchHint,
              prefixIcon: Icon(
                Icons.search,
                size: 20,
                color: context.tibaneColors.textDim,
              ),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      onPressed: () {
                        _searchController.clear();
                        setState(() {});
                      },
                      icon: const Icon(Icons.clear, size: 18),
                    )
                  : null,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final (value, label) in [
                ('members', l10n.stakingMembers),
                ('mcap', l10n.stakingMcap),
                ('staked', l10n.stakingSortTotal),
              ])
                _StakingPill(
                  label: label,
                  selected: _sortBy == value,
                  onTap: () => setState(() => _sortBy = value),
                ),
              _StakingPill(
                label: l10n.stakingMyStaked,
                action: true,
                selected: _showingMyStaked,
                onTap: () async {
                  if (_showingMyStaked) return;
                  FocusScope.of(context).unfocus();
                  setState(() => _showingMyStaked = true);
                  try {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => MyStakedScreen(directory: _pools),
                      ),
                    );
                  } finally {
                    if (mounted) setState(() => _showingMyStaked = false);
                  }
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Pool list
        Expanded(
          child: _loading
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
                        onPressed: _loadPools,
                        child: Text(l10n.actionRetry),
                      ),
                    ],
                  ),
                )
              : _filteredPools.isEmpty
              ? Center(
                  child: Text(
                    _searchController.text.isNotEmpty
                        ? l10n.stakingNoPoolsMatchSearch
                        : l10n.stakingNoPoolsFound,
                    style: TextStyle(color: context.tibaneColors.textMuted),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadPools,
                  color: context.tibaneColors.orange,
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    itemCount: _filteredPools.length,
                    itemBuilder: (context, index) {
                      final pool = _filteredPools[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _PoolCard(
                          pool: pool,
                          onTap: () => _navigateToPool(pool),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  void _navigateToPool(StakingPool pool) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => StakingDetailScreen(pool: pool)),
    );
  }
}

class _StakingPill extends StatelessWidget {
  final String label;
  final bool selected;
  final bool action;
  final VoidCallback onTap;

  const _StakingPill({
    required this.label,
    this.selected = false,
    this.action = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final style = context.tibaneMono(
      fontSize: _pillBaseFontSize,
      color: selected
          ? context.tibaneColors.orange
          : context.tibaneColors.textMuted,
    );
    // Size from the original label so larger type uses the existing padding.
    final measure = TextPainter(
      text: TextSpan(
        text: label,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = measure.width + (action ? 4 * 8 * 1.15 : 2 * 12 * 1.15 + 2);
    measure.dispose();
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(6),
      side: BorderSide(
        color: selected
            ? context.tibaneColors.orange.withValues(alpha: 0.3)
            : context.tibaneColors.border,
      ),
    );
    return Semantics(
      button: true,
      selected: action ? null : selected,
      child: SizedBox(
        width: width,
        height: _pillHeight,
        child: Material(
          color: selected
              ? context.tibaneColors.orange.withValues(alpha: 0.15)
              : context.tibaneColors.inset,
          shape: shape,
          child: InkWell(
            onTap: onTap,
            customBorder: shape,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label, style: style.apply(fontSizeFactor: 1.25)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _formatMcap(double? mcap) {
  if (mcap == null) return 'N/A';
  if (mcap >= 1e9) return '\$${(mcap / 1e9).toStringAsFixed(2)}B';
  if (mcap >= 1e6) return '\$${(mcap / 1e6).toStringAsFixed(2)}M';
  if (mcap >= 1e3) return '\$${(mcap / 1e3).toStringAsFixed(1)}K';
  return '\$${mcap.toStringAsFixed(2)}';
}

class _PoolCard extends StatelessWidget {
  final StakingPool pool;
  final VoidCallback onTap;

  const _PoolCard({required this.pool, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return TibaneCard(
      onTap: onTap,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              TokenIcon(
                imageUrl: pool.tokenImage,
                mint: pool.mint,
                symbol: pool.tokenSymbol ?? pool.tokenName ?? '',
                size: 40,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pool.tokenName ?? pool.tokenSymbol ?? l10n.commonUnknown,
                      style: TextStyle(
                        color: context.tibaneColors.text,
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      pool.tokenSymbol ?? shortenAddress(pool.mint),
                      style: context.tibaneMono(
                        fontSize: 11,
                        color: context.tibaneColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: context.tibaneColors.cyan.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'tau ${pool.tauFormatted}',
                  style: context.tibaneMono(
                    fontSize: 10,
                    color: context.tibaneColors.cyan,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Stats row
          Row(
            children: [
              _PoolStat(
                label: l10n.stakingMcap,
                value: _formatMcap(pool.marketCap),
                valueColor: pool.marketCap != null
                    ? context.tibaneColors.warning
                    : null,
              ),
              _PoolStat(
                label: l10n.stakingTotalStaked,
                value: formatTokenAmount(pool.totalStaked, pool.tokenDecimals),
              ),
              _PoolStat(
                label: l10n.stakingRewards,
                value: '${formatSol(pool.rewardBalance, decimals: 2)} SOL',
                valueColor: context.tibaneColors.warning,
              ),
              _PoolStat(
                label: l10n.stakingMembers,
                value: '${pool.memberCount}',
              ),
              _PoolStat(
                label: l10n.stakingMembers,
                value: '${pool.memberCount}',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PoolStat extends StatelessWidget {
  final String label;
  final String value;
  final Color? valueColor;

  const _PoolStat({required this.label, required this.value, this.valueColor});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label.toUpperCase(),
            style: context.tibaneMono(
              fontSize: 9,
              color: context.tibaneColors.textDim,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              color: valueColor ?? context.tibaneColors.text,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }
}

/// Region-block screen for UK users in place of the staking pools list.
/// Tibane's staking program is a financial promotion under FCA PS23/6,
/// which we are not authorised to make to UK consumers.
class _StakingUnavailableInRegion extends StatelessWidget {
  const _StakingUnavailableInRegion();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.public_off,
              color: context.tibaneColors.textDim,
              size: 48,
            ),
            const SizedBox(height: 16),
            Text(
              l10n.stakingUnavailableTitle,
              style: context.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              l10n.stakingUnavailableBody,
              style: TextStyle(
                color: context.tibaneColors.textMuted,
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
