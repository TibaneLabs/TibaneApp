import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:libwallet/libwallet.dart' show Network;
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../../../services/balances_store.dart';
import '../../../services/rpc_service.dart';
import '../../../services/swap_receipt_journal.dart';
import '../../../services/wallet_service.dart';
import '../../../widgets/tibane_card.dart';
import '../../../widgets/tx_success.dart';

class SwapReceiptCard extends StatelessWidget {
  const SwapReceiptCard({
    super.key,
    required this.scope,
    required this.network,
    required this.receipt,
    this.active = true,
  });

  final String? scope;
  final Network? network;
  final SwapReceipt receipt;
  final bool active;

  @override
  Widget build(BuildContext context) => SwapReceiptTracker(
    scope: scope,
    network: network,
    receipt: receipt,
    active: active,
    builder: (context, receipt, checkStatus) => _SwapReceiptCardContents(
      receipt: receipt,
      network: network,
      checkStatus: checkStatus,
    ),
  );
}

/// Polling and persistence shared by the full receipt and the Activity row.
class SwapReceiptTracker extends StatefulWidget {
  const SwapReceiptTracker({
    super.key,
    required this.scope,
    required this.network,
    required this.receipt,
    required this.builder,
    this.active = true,
    this.onConfirmed,
  });

  final String? scope;
  final Network? network;
  final SwapReceipt receipt;
  final bool active;
  final VoidCallback? onConfirmed;
  final Widget Function(BuildContext, SwapReceipt, VoidCallback?) builder;

  @override
  State<SwapReceiptTracker> createState() => _SwapReceiptTrackerState();
}

class _SwapReceiptTrackerState extends State<SwapReceiptTracker> {
  late SwapReceipt _receipt = widget.receipt;
  Timer? _timer;
  bool _checking = false;
  int _automaticChecks = 0;

  bool get _pending => _receipt.status == SolanaSignatureStatus.pending;

  @override
  void initState() {
    super.initState();
    _schedule(Duration.zero);
  }

  @override
  void didUpdateWidget(SwapReceiptTracker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.receipt.status != SolanaSignatureStatus.pending ||
        (_receipt.hash.isEmpty && widget.receipt.hash.isNotEmpty)) {
      _receipt = widget.receipt;
    }
    if (widget.active != oldWidget.active) {
      _timer?.cancel();
      _automaticChecks = 0;
      _schedule(Duration.zero);
    }
  }

  void _schedule(Duration delay) {
    if (!widget.active || _automaticChecks >= 6 || !_pending) return;
    _timer = Timer(delay, () {
      _automaticChecks++;
      unawaited(_check());
    });
  }

  Future<void> _check() async {
    if (_checking ||
        !_pending ||
        (_receipt.hash.isEmpty && _receipt.orderId.isEmpty)) {
      return;
    }
    _timer?.cancel();
    setState(() => _checking = true);
    final wallet = context.read<WalletService>();
    final scope = widget.scope;
    final result = await checkSwapReceipt(
      _receipt,
      network: widget.network,
      orderStatus: wallet.swapOrderStatus,
    );
    if (!mounted) return;
    if (!_pending) {
      setState(() => _checking = false);
      return;
    }
    final changed =
        _receipt.hash != result.hash || _receipt.status != result.status;
    setState(() {
      _receipt = result;
      _checking = false;
    });
    if (changed && scope != null) {
      unawaited(
        SwapReceiptJournal.instance
            .record(scope, result)
            .catchError((Object _) {}),
      );
    }
    if (wallet.swapReceiptScope == scope &&
        result.status == SolanaSignatureStatus.confirmed) {
      context.read<BalancesStore?>()?.onTxCommitted(result.hash);
      widget.onConfirmed?.call();
    }
    _schedule(const Duration(seconds: 4));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    _receipt,
    _pending &&
            !_checking &&
            (_receipt.hash.isNotEmpty || _receipt.orderId.isNotEmpty)
        ? _check
        : null,
  );
}

class _SwapReceiptCardContents extends StatelessWidget {
  const _SwapReceiptCardContents({
    required this.receipt,
    required this.network,
    required this.checkStatus,
  });

  final SwapReceipt receipt;
  final Network? network;
  final VoidCallback? checkStatus;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final pending = receipt.status == SolanaSignatureStatus.pending;
    final title = switch (receipt.status) {
      SolanaSignatureStatus.pending => l10n.swapReceiptPending,
      SolanaSignatureStatus.confirmed => l10n.swapSuccessTitle,
      SolanaSignatureStatus.failed => l10n.swapReceiptFailed,
    };
    final hash = receipt.hash;
    final url = hash.isEmpty
        ? null
        : receipt.isSolana && network == null
        ? solscanTxUrl(hash)
        : explorerTxUrl(network, hash);
    return TibaneCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          if (pending) Text(l10n.transactionSubmittedBody),
          if (hash.isNotEmpty)
            _identifier(context, l10n.labelTransactionId, hash),
          if (receipt.orderId.isNotEmpty)
            _identifier(context, l10n.swapReceiptOrderId, receipt.orderId),
          Wrap(
            spacing: 8,
            children: [
              if (pending && (hash.isNotEmpty || receipt.orderId.isNotEmpty))
                TextButton.icon(
                  onPressed: checkStatus,
                  icon: const Icon(Icons.refresh),
                  label: Text(l10n.transactionCheckStatus),
                ),
              if (url != null)
                TextButton.icon(
                  onPressed: () => openExplorerUrl(context, url),
                  icon: const Icon(Icons.open_in_new),
                  label: Text(l10n.viewOnExplorer),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _identifier(BuildContext context, String label, String value) => Row(
    children: [
      Expanded(
        child: Text(
          '$label: $value',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      IconButton(
        tooltip: context.l10n.actionCopy,
        onPressed: () => Clipboard.setData(ClipboardData(text: value)),
        icon: const Icon(Icons.copy_outlined, size: 18),
      ),
    ],
  );
}
