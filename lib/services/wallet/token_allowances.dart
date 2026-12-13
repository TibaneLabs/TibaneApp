import 'package:libwallet/libwallet.dart';

typedef AllowanceScope = ({
  String accountId,
  String address,
  String networkId,
  String chainId,
});

typedef AllowanceSummary = ({
  int active,
  int unlimited,
  bool partial,
  DateTime scannedAt,
});

/// An EVM scan is always tied to a single account and chain. No implicit
/// fallback to whatever libwallet has selected by the time the RPC returns.
AllowanceScope? allowanceScope(String? account, String? address, Network? net) {
  if (account == null ||
      account.isEmpty ||
      address == null ||
      !RegExp(r'^0x[0-9a-fA-F]{40}$').hasMatch(address) ||
      net == null ||
      net.type != NetworkType.evm ||
      net.id.isEmpty ||
      net.chainId.isEmpty) {
    return null;
  }
  return (
    accountId: account,
    address: address,
    networkId: net.id,
    chainId: net.chainId,
  );
}

extension AllowanceScanResult on TokenAllowances {
  bool matches(AllowanceScope scope) =>
      network == scope.networkId &&
      chainId == scope.chainId &&
      owner.toLowerCase() == scope.address.toLowerCase();

  bool get interrupted =>
      !scan.complete ||
      scan.error != null ||
      scan.unreadable != 0 ||
      scan.pairsSkipped != 0;

  AllowanceSummary summary() => (
    active: approvals.length,
    unlimited: approvals.where((a) => a.unlimited || a.kind.isForAll).length,
    partial: interrupted || scan.fromBlock > 0,
    scannedAt: DateTime.now(),
  );
}

/// Only libwallet constructs the revocation calldata. Keep the target, data
/// and fee parameters unchanged between review and submission.
class AllowanceRevocation {
  const AllowanceRevocation._(
    this.scope,
    this.approval,
    this.simulation,
    this.transaction,
    this.warnings,
  );

  final AllowanceScope scope;
  final TokenAllowance approval;
  final TransactionSimulation simulation;
  final UnsignedTransaction transaction;
  final List<Warning> warnings;

  bool get canSign {
    final fee = simulation.fee;
    final limit = simulation.gasLimit;
    final price = BigInt.tryParse(simulation.gasPrice ?? '');
    if (!simulation.isEvm ||
        simulation.willRevert ||
        warnings.any((w) => w.isBlocking) ||
        fee == null ||
        fee.isMax ||
        fee.exp != 18 ||
        limit == null ||
        limit <= 0 ||
        price == null ||
        price.isNegative ||
        fee.value != BigInt.from(limit) * price) {
      return false;
    }
    // Revoking should not require a transfer or an increased grant.
    if (approval.kind.isForAll && simulation.decodedArgs['approved'] != false) {
      return false;
    }
    return simulation.effects.every(
      (effect) =>
          effect.from.toLowerCase() == scope.address.toLowerCase() &&
          effect.token.toLowerCase() == approval.token.toLowerCase() &&
          effect.to.toLowerCase() == approval.spender.toLowerCase() &&
          ((effect.isErc20Approve &&
                  approval.kind == TokenAllowanceKind.erc20 &&
                  effect.amount == '0') ||
              (effect.type == 'nft_approval_for_all' &&
                  approval.kind.isForAll)),
    );
  }

  static Future<AllowanceRevocation> prepare({
    required LibwalletClient client,
    required AllowanceScope scope,
    required TokenAllowance approval,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() || approval.kind == TokenAllowanceKind.unknown) {
      throw StateError('wallet_operation_changed');
    }
    final revoke = await client.tokens.buildRevokeFor(
      scope.accountId,
      approval,
      network: scope.networkId,
    );
    if (!isCurrent() ||
        revoke.account != scope.accountId ||
        revoke.from.toLowerCase() != scope.address.toLowerCase() ||
        revoke.network != scope.networkId ||
        revoke.chainId.toString() != scope.chainId ||
        revoke.kind != approval.kind ||
        revoke.spender.toLowerCase() != approval.spender.toLowerCase() ||
        revoke.token.toLowerCase() != approval.token.toLowerCase() ||
        (approval.kind != TokenAllowanceKind.permit2 &&
            revoke.to.toLowerCase() != approval.token.toLowerCase()) ||
        revoke.to.isEmpty ||
        revoke.data.isEmpty) {
      throw StateError('wallet_operation_changed');
    }
    // Transaction:simulate takes the sender address. For signing libwallet
    // resolves the account id to the address above.
    UnsignedTransaction build({TransactionSimulation? quote}) {
      final dynamicFee = quote?.maxPriorityFeePerGas != null;
      return UnsignedTransaction(
        type: 'evm',
        network: scope.networkId,
        from: quote == null ? scope.address : scope.accountId,
        to: revoke.to,
        data: revoke.data,
        value: Amount(BigInt.zero, 18),
        gas: quote?.gasLimit,
        gasPrice: dynamicFee ? null : quote?.gasPrice,
        maxFeePerGas: dynamicFee ? quote?.gasPrice : null,
        maxPriorityFeePerGas: quote?.maxPriorityFeePerGas,
      );
    }

    final sim = await client.transactions.simulate(build());
    if (!isCurrent()) throw StateError('wallet_operation_changed');
    final tx = build(quote: sim);
    final checked = await client.transactions.validateDetailed(tx);
    if (!isCurrent() || !checked.valid) throw StateError('allowance_invalid');
    return AllowanceRevocation._(
      scope,
      approval,
      sim,
      tx,
      List.unmodifiable([...sim.warnings, ...checked.warnings]),
    );
  }
}
