import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:libwallet/libwallet.dart' show Network, NetworkType;
import 'package:shared_preferences/shared_preferences.dart';

import 'rpc_service.dart';
import 'transaction_receipt_lookup.dart';

typedef SwapProviderStatus = ({String txHash, bool isSuccess, bool isFailed});

class SwapReceipt {
  const SwapReceipt({
    required this.id,
    required this.isSolana,
    this.hash = '',
    this.orderId = '',
    this.status = SolanaSignatureStatus.pending,
    this.created,
    this.usesNativeAsset,
  });

  final String id;
  final bool isSolana;
  final String hash;
  final String orderId;
  final SolanaSignatureStatus status;
  final DateTime? created;
  final bool? usesNativeAsset;

  SwapReceipt update(String txHash, SolanaSignatureStatus status) =>
      SwapReceipt(
        id: id,
        isSolana: isSolana,
        orderId: orderId,
        hash: txHash.isEmpty ? hash : txHash,
        status: status,
        created: created,
        usesNativeAsset: usesNativeAsset,
      );

  Map<String, Object> toJson() => {
    'id': id,
    'solana': isSolana,
    'hash': hash,
    'order': orderId,
    'status': status.name,
    if (created != null) 'created': created!.toIso8601String(),
    'native': ?usesNativeAsset,
  };

  static SwapReceipt fromJson(Map<dynamic, dynamic> data) => SwapReceipt(
    id: data['id'] as String,
    isSolana: data['solana'] as bool,
    hash: data['hash'] as String,
    orderId: data['order'] as String,
    status: SolanaSignatureStatus.values.byName(data['status'] as String),
    created: data['created'] is String
        ? DateTime.tryParse(data['created'] as String)
        : null,
    usesNativeAsset: data['native'] is bool ? data['native'] as bool : null,
  );
}

class SwapReceiptJournal {
  static final instance = SwapReceiptJournal();
  static const _prefix = 'swap_receipts_v1:';
  final changes = ValueNotifier<int>(0);
  int _generation = 0;

  static List<SwapReceipt> _read(SharedPreferences prefs, String scope) {
    final raw = prefs.getString('$_prefix$scope');
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List)
          .map((item) => SwapReceipt.fromJson(item as Map))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<SwapReceipt>> read(String scope) async =>
      _read(await SharedPreferences.getInstance(), scope);

  Future<void> record(String scope, SwapReceipt receipt) async {
    if (receipt.id.isEmpty) return;
    final generation = _generation;
    final prefs = await SharedPreferences.getInstance();
    if (generation != _generation) return;
    final old = _read(prefs, scope);
    if (old.any(
      (item) =>
          item.id == receipt.id &&
          item.status != SolanaSignatureStatus.pending &&
          receipt.status == SolanaSignatureStatus.pending,
    )) {
      return;
    }
    final previous = old.where((item) => item.id == receipt.id).firstOrNull;
    final next = [
      SwapReceipt(
        id: receipt.id,
        isSolana: receipt.isSolana,
        hash: receipt.hash,
        orderId: receipt.orderId,
        status: receipt.status,
        created: previous?.created ?? receipt.created ?? DateTime.now().toUtc(),
        usesNativeAsset: receipt.usesNativeAsset ?? previous?.usesNativeAsset,
      ),
      ...old.where((item) => item.id != receipt.id),
    ];
    await prefs.setString(
      '$_prefix$scope',
      jsonEncode(next.take(12).map((e) => e.toJson()).toList()),
    );
    changes.value++;
  }

  Future<void> clear() async {
    _generation++;
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where((key) => key.startsWith(_prefix))) {
      await prefs.remove(key);
    }
    changes.value++;
  }
}

Future<SwapReceipt> checkSwapReceipt(
  SwapReceipt receipt, {
  required Network? network,
  required Future<SwapProviderStatus> Function(String orderId) orderStatus,
}) async {
  if (receipt.status != SolanaSignatureStatus.pending) return receipt;
  const timeout = Duration(seconds: 4);
  SwapProviderStatus? provider;
  if (receipt.orderId.isNotEmpty &&
      (!receipt.isSolana || receipt.hash.isEmpty)) {
    try {
      provider = await orderStatus(receipt.orderId).timeout(timeout);
    } catch (_) {
      // A provider timeout never erases a known hash.
    }
  }
  final reportedHash = provider?.txHash ?? '';
  final hash = reportedHash.isEmpty ? receipt.hash : reportedHash;
  var status = SolanaSignatureStatus.pending;
  if (hash.isNotEmpty) {
    if (receipt.isSolana &&
        (network == null ||
            (network.type == NetworkType.solana &&
                !network.testNet &&
                network.chainId == 'mainnet'))) {
      final rpc = RpcService();
      try {
        status =
            (await rpc.getSignatureStatuses([hash]).timeout(timeout)).single;
      } catch (_) {
        // An unavailable RPC is not a failed transaction.
      } finally {
        rpc.dispose();
      }
    } else if (!receipt.isSolana && network?.type == NetworkType.evm) {
      final rpc = TransactionReceiptLookup();
      try {
        status = await rpc.check(network!, hash).timeout(timeout);
      } catch (_) {
        // Preserve the pending receipt when its chain cannot be reached.
      } finally {
        rpc.dispose();
      }
    }
  }
  if (status == SolanaSignatureStatus.pending && !receipt.isSolana) {
    if (provider?.isSuccess == true && hash.isNotEmpty) {
      status = SolanaSignatureStatus.confirmed;
    } else if (provider?.isFailed == true) {
      status = SolanaSignatureStatus.failed;
    }
  }
  return receipt.update(hash, status);
}
