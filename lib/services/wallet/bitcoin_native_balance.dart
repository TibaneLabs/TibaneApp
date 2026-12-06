import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:libwallet/libwallet.dart'
    show Amount, Asset, Network, NetworkType;

/// Read the whole HD account instead of LibWallet's stored display address.
class BitcoinNativeBalance {
  BitcoinNativeBalance({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;

  static const _symbols = {
    'bitcoin': 'BTC',
    'bitcoin-cash': 'BCH',
    'dogecoin': 'DOGE',
    'litecoin': 'LTC',
  };

  static bool supports(Network network) =>
      network.type == NetworkType.bitcoin &&
      !network.testNet &&
      _symbols.containsKey(network.chainId);

  Future<Asset> load(Network network, String publicLookup) async {
    if (!supports(network) || publicLookup.isEmpty || publicLookup == 'N/A') {
      throw ArgumentError('No public lookup for this Bitcoin-family account');
    }
    final response = await _client
        .post(
          Uri.https('rpc.modchain.net', '/chain/${network.chainId}/rpc'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'modchain_assets',
            'params': [publicLookup],
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError(
        'Bitcoin-family balance RPC returned HTTP ${response.statusCode}',
      );
    }
    final body = jsonDecode(response.body);
    final result = body is Map && body['error'] == null ? body['result'] : null;
    final assets = result is Map ? result['assets'] : null;
    if (assets is! List) {
      throw const FormatException('Invalid balance response');
    }

    var balance = BigInt.zero;
    for (final asset in assets) {
      if (asset is! Map) throw const FormatException('Invalid asset row');
      if (asset['asset'] != 'NATIVE') continue;
      // Modchain's exact base-unit string, not the rounded JSON decimal.
      final amount = asset['balance_obj'];
      final units = amount is Map ? amount['v'] : null;
      if (amount is! Map ||
          amount['e'] != 8 ||
          units is! String ||
          !_units.hasMatch(units)) {
        throw const FormatException('Invalid native balance');
      }
      balance += BigInt.parse(units);
    }
    final now = DateTime.now();
    return Asset(
      id: '',
      key: 'bitcoin.${network.chainId}.NATIVE',
      name: network.name,
      symbol: _symbols[network.chainId]!,
      amount: Amount(balance, 8),
      type: 'fungible',
      network: network.id,
      testNet: false,
      created: now,
      updated: now,
    );
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }

  static final _units = RegExp(r'^[0-9]+$');
}
