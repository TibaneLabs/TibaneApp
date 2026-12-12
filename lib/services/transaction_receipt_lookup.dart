import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:libwallet/libwallet.dart' show Network, NetworkType;

import 'rpc_service.dart';

class TransactionReceiptLookup {
  TransactionReceiptLookup({http.Client? client})
    : _client = client ?? http.Client();

  final http.Client _client;

  static Uri? endpointFor(Network network) {
    if (network.type != NetworkType.evm &&
        network.type != NetworkType.bitcoin) {
      return null;
    }
    final configured = Uri.tryParse(network.rpc);
    if (configured?.scheme == 'https' && configured!.hasAuthority) {
      return configured;
    }
    if (network.testNet) return null;
    final chain = switch (network.type) {
      NetworkType.evm when network.chainId == '1' => 'ethereum',
      NetworkType.bitcoin
          when const {
            'bitcoin',
            'bitcoin-cash',
            'dogecoin',
            'litecoin',
          }.contains(network.chainId) =>
        network.chainId,
      _ => null,
    };
    return chain == null
        ? null
        : Uri.https('rpc.modchain.net', '/chain/$chain/rpc');
  }

  Future<SolanaSignatureStatus> check(Network network, String hash) async {
    const pending = SolanaSignatureStatus.pending;
    final isEvm = network.type == NetworkType.evm;
    if (!isEvm && network.type != NetworkType.bitcoin) return pending;
    if (!(isEvm ? _evmHash : _bitcoinHash).hasMatch(hash)) return pending;
    final endpoint = endpointFor(network);
    if (endpoint == null) return pending;
    final response = await _client.post(
      endpoint,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': isEvm ? 'eth_getTransactionReceipt' : 'getrawtransaction',
        'params': [hash, if (!isEvm) true],
      }),
    );
    if (response.statusCode != 200) return pending;
    final data = jsonDecode(response.body);
    if (data is! Map || data['error'] != null) return pending;
    final result = data['result'];
    if (result is! Map) return pending;
    final returnedHash = result[isEvm ? 'transactionHash' : 'txid'];
    if (returnedHash is! String ||
        returnedHash.toLowerCase() != hash.toLowerCase()) {
      return pending;
    }
    if (isEvm) {
      if (result['blockNumber'] is! String) return pending;
      return switch (result['status']) {
        '0x1' => SolanaSignatureStatus.confirmed,
        '0x0' => SolanaSignatureStatus.failed,
        _ => pending,
      };
    }
    final confirmations = result['confirmations'];
    return confirmations is int && confirmations > 0
        ? SolanaSignatureStatus.confirmed
        : pending;
  }

  void dispose() => _client.close();

  static final _evmHash = RegExp(r'^0x[0-9a-fA-F]{64}$');
  static final _bitcoinHash = RegExp(r'^[0-9a-fA-F]{64}$');
}
