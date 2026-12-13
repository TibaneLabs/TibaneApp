import 'package:flutter/material.dart';
import 'package:libwallet/libwallet.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../services/wallet/token_allowances.dart';
import '../../services/wallet_service.dart';
import '../../theme/tibane_theme.dart';
import '../../utils/amount.dart';
import '../../widgets/tibane_card.dart';
import 'widgets/authorize_and_sign.dart';

AllowanceScope? _scope(WalletService wallet) {
  if (wallet.kind != WalletKind.inapp || !wallet.isConnected) return null;
  final backend = wallet.libwallet;
  return allowanceScope(
    backend.accountId,
    backend.publicKey,
    backend.currentNetwork,
  );
}

class TokenAllowancesScreen extends StatelessWidget {
  const TokenAllowancesScreen({super.key});

  // Session-only counts for Security Center. Opening either screen never
  // performs an allowance scan until the user chooses to share the address.
  static final _summaries = <(String, String), AllowanceSummary>{};

  static AllowanceSummary? lastScanFor(String accountId, String networkId) =>
      _summaries[(accountId, networkId)];

  @override
  Widget build(BuildContext context) {
    final scope = context.select<WalletService, AllowanceScope?>(_scope);
    final l10n = context.l10n;
    return Scaffold(
      backgroundColor: context.tibaneColors.background,
      appBar: AppBar(title: Text(l10n.allowanceTitle)),
      body: SafeArea(
        child: scope == null
            ? Padding(
                padding: const EdgeInsets.all(20),
                child: Text(l10n.allowanceSelect),
              )
            : _Approvals(key: ValueKey(scope), scope: scope),
      ),
    );
  }
}

class _Approvals extends StatefulWidget {
  const _Approvals({super.key, required this.scope});
  final AllowanceScope scope;
  @override
  State<_Approvals> createState() => _ApprovalsState();
}

class _ApprovalsState extends State<_Approvals> {
  TokenAllowances? _result;
  bool _busy = false;
  String? _message;
  String? _submittedHash;

  bool _current() =>
      mounted && _scope(context.read<WalletService>()) == widget.scope;

  Future<void> _scan({int? fromBlock}) async {
    if (_busy || !_current()) return;
    final scope = widget.scope;
    final key = (scope.accountId, scope.networkId);
    final backend = context.read<WalletService>().libwallet;
    setState(() {
      _busy = true;
      _message = null;
      _submittedHash = null;
      _result = null;
    });
    TokenAllowancesScreen._summaries.remove(key);
    try {
      final client = await backend.ensureClient();
      if (!_current()) return;
      final result = await client.tokens.allowances(
        account: scope.accountId,
        network: scope.networkId,
        fromBlock: fromBlock,
      );
      if (!_current()) return;
      if (!result.matches(scope)) throw StateError('wallet_operation_changed');
      TokenAllowancesScreen._summaries[key] = result.summary();
      setState(() => _result = result);
    } catch (_) {
      if (_current()) setState(() => _message = context.l10n.allowanceFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revoke(TokenAllowance grant) async {
    if (_busy || !_current()) return;
    final scope = widget.scope;
    final wallet = context.read<WalletService>();
    final backend = wallet.libwallet;
    final l10n = context.l10n;
    final key = (scope.accountId, scope.networkId);
    setState(() {
      _busy = true;
      _message = null;
    });
    bool submitting = false;
    try {
      final client = await backend.ensureClient();
      if (!_current()) return;
      final review = await AllowanceRevocation.prepare(
        client: client,
        scope: scope,
        approval: grant,
        isCurrent: _current,
      );
      if (!mounted || !_current()) return;
      final network = backend.currentNetwork!;
      final approved = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: context.tibaneColors.card,
        builder: (_) => _Review(review: review, network: network),
      );
      if (approved != true || !mounted || !_current()) return;
      final keys = await collectSigningKeys(
        context,
        transactionReviewed: true,
        confirmationTitle: l10n.allowanceRevoke,
      );
      if (keys == null || !_current()) return;
      submitting = true;
      TokenAllowancesScreen._summaries.remove(key);
      final tx = await backend.revokeAllowanceWithKeys(
        reviewed: review,
        keys: keys,
        isCurrent: _current,
      );
      if (!_current()) return;
      wallet.notifyTxCommitted();
      setState(() {
        _message = l10n.allowanceSent;
        _submittedHash = tx.hash;
        _result = null;
      });
    } catch (_) {
      if (_current()) {
        setState(() {
          _message = submitting
              ? l10n.allowanceUncertain
              : l10n.allowanceUnavailable;
          if (submitting) _result = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final net = context.read<WalletService>().libwallet.currentNetwork;
    if (net == null || !_current()) return const SizedBox.shrink();
    final result = _result;
    final entries = result?.approvals ?? const [];
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      itemCount: entries.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                net.name.isEmpty ? net.id : net.name,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text(
                widget.scope.address,
                style: context.tibaneMono(fontSize: 13),
              ),
              const SizedBox(height: 16),
              Text(l10n.allowanceIntro),
              const SizedBox(height: 8),
              Text(l10n.allowancePrivacy),
              const SizedBox(height: 12),
              if (_message case final message?) Text(message),
              if (_submittedHash case final hash?) SelectableText(hash),
              if (_busy && ModalRoute.isCurrentOf(context) == true)
                const LinearProgressIndicator(),
              FilledButton(
                onPressed: _busy ? null : () => _scan(),
                child: Text(l10n.allowanceCheck),
              ),
              if (result != null) ...[
                const SizedBox(height: 12),
                _ScanDetails(result),
                if (result.scan.nextFromBlock case final next?)
                  TextButton(
                    onPressed: _busy ? null : () => _scan(fromBlock: next),
                    child: Text(l10n.allowanceContinue),
                  )
                else if (result.scan.fromBlock > 0)
                  TextButton(
                    onPressed: _busy ? null : () => _scan(fromBlock: 0),
                    child: Text(l10n.allowanceEarlier),
                  ),
                if (entries.isEmpty) Text(l10n.allowanceEmpty),
              ],
            ],
          );
        }
        final grant = entries[index - 1];
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: TibaneCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _GrantDetails(grant),
                if (grant.kind != TokenAllowanceKind.unknown)
                  OutlinedButton(
                    onPressed: _busy ? null : () => _revoke(grant),
                    child: Text(l10n.allowanceReview),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ScanDetails extends StatelessWidget {
  const _ScanDetails(this.result);
  final TokenAllowances result;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scan = result.scan;
    final skipped = scan.unreadable + scan.pairsSkipped;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          scan.toBlock == null
              ? l10n.allowanceNoBlocks
              : '${l10n.allowanceScope}  ${scan.fromBlock}–${scan.toBlock}',
        ),
        Text('${l10n.allowanceHead}  ${scan.headBlock}'),
        if (result.interrupted)
          Text(
            l10n.allowancePartial,
            style: TextStyle(color: context.tibaneColors.warning),
          ),
        if (skipped > 0) Text('${l10n.allowanceSkipped}  $skipped'),
      ],
    );
  }
}

class _GrantDetails extends StatelessWidget {
  const _GrantDetails(this.grant);

  final TokenAllowance grant;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final kind = switch (grant.kind) {
      TokenAllowanceKind.erc20 => 'ERC-20',
      TokenAllowanceKind.erc721ApprovalForAll => 'ERC-721',
      TokenAllowanceKind.erc1155ApprovalForAll => 'ERC-1155',
      TokenAllowanceKind.permit2 => 'Permit2',
      TokenAllowanceKind.unknown => l10n.commonUnknown,
    };
    final title = grant.symbol.isEmpty ? kind : '${grant.symbol} · $kind';
    final expiration = grant.expiration;
    final limit = grant.kind.isForAll
        ? l10n.allowanceAll
        : grant.unlimited
        ? l10n.allowanceUnlimited
        : grant.allowanceFormatted.isNotEmpty
        ? grant.allowanceFormatted
        : '${grant.allowance} ${l10n.browserReviewBaseUnits}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        _Field(l10n.browserReviewToken, grant.token),
        if (grant.spenderLabel.isNotEmpty)
          _Field(l10n.labelName, grant.spenderLabel),
        _Field(l10n.browserReviewSpender, grant.spender),
        _Field(
          l10n.browserReviewAllowance,
          limit,
          warn: grant.unlimited || grant.kind.isForAll,
        ),
        if (expiration != null && expiration > 0)
          _Field(
            l10n.browserApprovalExpires,
            expiration <= 8640000000000
                ? DateTime.fromMillisecondsSinceEpoch(
                    expiration * 1000,
                    isUtc: true,
                  ).toIso8601String()
                : '$expiration (Unix)',
          ),
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field(this.label, this.value, {this.warn = false});
  final String label;
  final String value;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: context.tibaneColors.textMuted,
              fontSize: 13,
            ),
          ),
          Text(
            value,
            style: context.tibaneMono(
              fontSize: 13,
              color: warn
                  ? context.tibaneColors.warning
                  : context.tibaneColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

class _Review extends StatelessWidget {
  const _Review({required this.review, required this.network});
  final AllowanceRevocation review;
  final Network network;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final simulation = review.simulation;
    final fee = simulation.fee;
    final tip = simulation.maxPriorityFeePerGas;
    final canSign =
        review.canSign &&
        context.select<WalletService, AllowanceScope?>(_scope) == review.scope;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.allowanceRevoke,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 10),
            Text(l10n.allowanceExplain),
            _Field(
              l10n.labelNetwork,
              network.name.isEmpty ? network.id : network.name,
            ),
            _Field(l10n.browserApprovalAccount, review.scope.address),
            const Divider(height: 24),
            _GrantDetails(review.approval),
            _Field(l10n.allowanceContract, review.transaction.to),
            _Field(
              l10n.sendEstimatedNetworkFee,
              fee == null || fee.isMax
                  ? l10n.sendFeeUnavailable
                  : '${formatExactTokenAmount(fee.value, fee.exp)} ${network.currencySymbol}',
            ),
            if (simulation.gasLimit case final limit?)
              _Field(l10n.browserReviewGasLimit, '$limit'),
            if (simulation.gasPrice case final price?)
              _Field(
                tip == null
                    ? l10n.browserReviewGasRate
                    : l10n.browserReviewGasCap,
                price,
              ),
            if (tip != null) _Field(l10n.browserReviewGasTip, tip),
            for (final message in review.warnings.map((w) => w.message).toSet())
              Text(
                message,
                style: TextStyle(color: context.tibaneColors.warning),
              ),
            if (!canSign)
              Text(
                l10n.allowanceUnavailable,
                style: TextStyle(color: context.tibaneColors.error),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: canSign ? () => Navigator.pop(context, true) : null,
              child: Text(l10n.allowanceRevoke),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.actionCancel),
            ),
          ],
        ),
      ),
    );
  }
}
