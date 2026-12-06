import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:libwallet/libwallet.dart'
    show
        AddressFormatsResult,
        AddressListing,
        Amount,
        Network,
        NetworkType,
        Transaction;

import '../../constants/solana_constants.dart';
import '../../models/transaction_activity.dart';
import '../rpc_service.dart';
import '../transaction_activity_service.dart';
import '../transaction_receipt_lookup.dart';
import 'libwallet_backend.dart';
import 'unified_account.dart';
import 'wallet_portfolio.dart';

bool usesNativeActivityAsset(
  String chain,
  Transaction transaction,
  TransactionActivity? activity,
) {
  if (chain == 'solana' && activity != null) {
    return activity.changes.any(
      (change) => change.mint == wsolMint && change.amount != BigInt.zero,
    );
  }
  final asset = transaction.asset;
  final amount = transaction.amount;
  return (asset == portfolioNativeMint(chain) ||
          (chain == 'solana' && asset == 'solana.mainnet.$wsolMint')) &&
      amount != null &&
      !amount.isMax &&
      amount.value != BigInt.zero;
}

class WalletActivityEntry {
  const WalletActivityEntry(
    this.transaction,
    this.network,
    this.owner, {
    this.activity,
  });

  final Transaction transaction;
  final Network network;
  final String owner;
  final TransactionActivity? activity;
  String get key => '${network.id}:${transaction.hash ?? transaction.id}';
}

class WalletActivityReader {
  WalletActivityReader(this.backend, {http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final LibwalletBackend backend;
  final http.Client _client;
  final bool _ownsClient;
  final _activity = TransactionActivityService();
  final _solana = RpcService();
  bool _disposed = false;

  Future<List<(UnifiedAccount, Network)>> contexts(
    List<UnifiedAccount> accounts,
  ) async {
    final networks = await backend.listNetworks().timeout(
      const Duration(seconds: 6),
    );
    return [
      for (final account in accounts)
        if (networks
                .where(
                  (net) =>
                      !net.testNet &&
                      switch (account.chain) {
                        'solana' =>
                          net.type == NetworkType.solana &&
                              net.chainId == 'mainnet',
                        'ethereum' =>
                          net.type == NetworkType.evm && net.chainId == '1',
                        _ =>
                          isBitcoinFamilyChain(account.chain) &&
                              net.type == NetworkType.bitcoin &&
                              net.chainId == account.chain,
                      },
                )
                .firstOrNull
            case final net?)
          (account, net),
    ];
  }

  Future<bool> load(
    List<(UnifiedAccount, Network)> contexts,
    void Function(WalletActivityEntry) publish,
  ) async {
    var failed = false;
    var next = 0;
    Future<void> worker() async {
      while (!_disposed && next < contexts.length) {
        final (account, network) = contexts[next++];
        try {
          if (!await _readAccount(account, network, publish)) failed = true;
        } catch (_) {
          failed = true;
        }
      }
    }

    await Future.wait([for (final _ in contexts.take(3)) worker()]);
    return !failed;
  }

  Future<bool> _readAccount(
    UnifiedAccount account,
    Network network,
    void Function(WalletActivityEntry) publish,
  ) async {
    final owner = account.address;
    final bitcoin = network.type == NetworkType.bitcoin;
    final hdAliases = <String>{};
    final addresses = <String>{if (owner.isNotEmpty && owner != 'N/A') owner};
    var complete = true;
    if (bitcoin && account.accountId != null) {
      try {
        final client = await backend.ensureClient();
        final saved = await client.accounts.get(account.accountId!);
        if (saved.address.isNotEmpty && saved.address != 'N/A') {
          // Older sends were persisted with the backing account's address.
          // Only use it for local rows, never to query a different chain.
          hdAliases.add(saved.address);
        }
      } catch (_) {
        complete = false;
      }
    }
    try {
      final page = await backend
          .getActivityPage(
            forAddress: owner.isNotEmpty ? owner : hdAliases.firstOrNull,
            forNetwork: network,
            addressAliases: hdAliases,
            maxPages: 1,
          )
          .timeout(const Duration(seconds: 8));
      for (final tx in page.items) {
        final directionOwner = hdAliases.contains(tx.from)
            ? tx.from
            : hdAliases.contains(tx.to)
            ? tx.to
            : owner;
        if (!_disposed) {
          publish(WalletActivityEntry(tx, network, directionOwner));
        }
      }
    } catch (_) {
      complete = false;
    }
    if (bitcoin && account.accountId != null) {
      try {
        final client = await backend.ensureClient();
        final results = await Future.wait<Object>([
          client.accounts.allAddresses(account.accountId!, network: network.id),
          client.accounts.addressFormats(
            account.accountId!,
            network: network.id,
          ),
        ]).timeout(const Duration(seconds: 12));
        final listing = results[0] as AddressListing;
        final formats = results[1] as AddressFormatsResult;
        for (final a in [...listing.receive, ...listing.change]) {
          if (!a.clean) addresses.add(a.address);
        }
        for (final a in formats.formats) {
          addresses.add(a.address);
        }
      } catch (_) {
        complete = false;
      }
    }
    if (addresses.isEmpty) return false;
    if (network.type == NetworkType.solana) {
      final scanned = await _readSolana(network, owner, publish);
      return complete && scanned;
    }

    final tokenHistory = bitcoin
        ? null
        : _attemptErc20(network, owner, publish);
    final rows = <String, Map>{};
    for (final address in addresses) {
      if (_disposed) return false;
      try {
        final history = await _request(network, 'modchain_historyByAddress', [
          bitcoin ? address : address.toLowerCase(),
          '',
        ]);
        if (history is! Map || history['results'] is! List) {
          complete = false;
          continue;
        }
        for (final row in (history['results'] as List).whereType<Map>()) {
          final hash = row['tx'];
          final data = row['data'];
          if (hash is String &&
              data is Map &&
              (bitcoin ? _bitcoinHash : _evmHash).hasMatch(hash)) {
            rows.putIfAbsent(hash.toLowerCase(), () => data);
          }
        }
      } catch (_) {
        complete = false;
      }
    }
    for (final entry in rows.entries) {
      if (_disposed) continue;
      final data = entry.value;
      final from = data['from'];
      final to = data['to'];
      WalletActivityEntry? row;
      if (bitcoin) {
        row = await _bitcoinEntry(
          network,
          account,
          addresses,
          entry.key,
          data,
          rows,
        );
      } else if (from is String &&
          to is String &&
          [
            from.toLowerCase(),
            to.toLowerCase(),
          ].contains(owner.toLowerCase())) {
        row = WalletActivityEntry(
          Transaction(
            id: entry.key,
            type: 'transfer',
            network: network.id,
            asset: 'evm.${network.chainId}.NATIVE',
            from: from,
            to: to,
            gas: 0,
            nonce: 0,
            hash: entry.key,
            amount: _quantity(data['value'], 18),
            created: _timestamp(data['timestamp']),
          ),
          network,
          owner,
        );
      }
      if (!_disposed && row != null) publish(row);
    }
    final tokensComplete = await tokenHistory;
    return complete && (tokensComplete ?? true);
  }

  Future<bool> _attemptErc20(
    Network net,
    String owner,
    void Function(WalletActivityEntry) publish,
  ) async {
    if (!_evmAddress.hasMatch(owner)) return false;
    try {
      final tip = _integer(await _request(net, 'eth_blockNumber', []));
      if (tip == null) return false;
      final start = tip > BigInt.from(1500)
          ? tip - BigInt.from(1500)
          : BigInt.zero;
      final ownerTopic =
          '0x${owner.substring(2).toLowerCase().padLeft(64, '0')}';
      final events = await Future.wait([
        for (final topics in [
          [_erc20Transfer, ownerTopic],
          [_erc20Transfer, null, ownerTopic],
        ])
          _request(net, 'eth_getLogs', [
            {
              'fromBlock': '0x${start.toRadixString(16)}',
              'toBlock': '0x${tip.toRadixString(16)}',
              'topics': topics,
            },
          ]),
      ]);
      if (events.any((result) => result is! List)) return false;
      final logs =
          [for (final result in events) ...(result as List).whereType<Map>()]
            ..sort(
              (a, b) => (_integer(b['blockNumber']) ?? BigInt.zero).compareTo(
                _integer(a['blockNumber']) ?? BigInt.zero,
              ),
            );
      if (logs.isEmpty || _disposed) return true;
      final client = await backend.ensureClient();
      final verified = await client.tokens
          .listCurated('evm.1')
          .timeout(const Duration(seconds: 5));
      final decimals = {
        for (final token in verified)
          token.address.toLowerCase(): token.decimals,
      };
      final times = <String, Future<Object?>>{};
      for (final log in logs.take(25)) {
        if (_disposed) return false;
        final hash = log['transactionHash'];
        final token = log['address'];
        final block = log['blockNumber'];
        final topics = log['topics'];
        if (log['removed'] == true ||
            hash is! String ||
            !_evmHash.hasMatch(hash) ||
            token is! String ||
            !_evmAddress.hasMatch(token) ||
            block is! String ||
            topics is! List ||
            topics.length != 3 ||
            topics[0] != _erc20Transfer ||
            ![topics[1], topics[2]].contains(ownerTopic)) {
          continue;
        }
        final from = topics[1];
        final to = topics[2];
        if (from is! String ||
            to is! String ||
            !_evmHash.hasMatch(from) ||
            !_evmHash.hasMatch(to)) {
          continue;
        }
        Object? rawBlock;
        try {
          rawBlock = await times.putIfAbsent(
            block,
            () => _request(net, 'eth_getBlockByNumber', [block, false]),
          );
        } catch (_) {
          // An indexed transfer can still be shown if the timestamp is missing.
        }
        final scale = decimals[token.toLowerCase()];
        publish(
          WalletActivityEntry(
            Transaction(
              id: hash,
              type: 'erc20_transfer',
              network: net.id,
              asset: 'evm.${net.chainId}.${token.toLowerCase()}',
              from: '0x${from.substring(26)}',
              to: '0x${to.substring(26)}',
              gas: 0,
              nonce: 0,
              hash: hash,
              amount: scale == null ? null : _quantity(log['data'], scale),
              created: _timestamp(
                rawBlock is Map ? rawBlock['timestamp'] : null,
              ),
            ),
            net,
            owner,
          ),
        );
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _readSolana(
    Network network,
    String owner,
    void Function(WalletActivityEntry) publish,
  ) async {
    final rowsBySignature = <String, Map>{};
    var complete = true;
    Future<void> readAddress(String address, int limit) async {
      try {
        final result = await _request(network, 'getSignaturesForAddress', [
          address,
          {'limit': limit, 'commitment': 'confirmed'},
        ]);
        if (result is! List) {
          throw const FormatException('Invalid Solana history');
        }
        for (final row in result.whereType<Map>()) {
          final signature = row['signature'];
          if (signature is String && _solanaHash.hasMatch(signature)) {
            rowsBySignature.putIfAbsent(signature, () => row);
          }
        }
      } catch (_) {
        complete = false;
      }
    }

    await Future.wait([
      readAddress(owner, 25),
      () async {
        try {
          final buckets = await Future.wait([
            _solana.getTokenAccountsByOwner(owner),
            _solana.getTokenAccountsByOwner(owner, token2022: true),
          ]).timeout(const Duration(seconds: 7));
          final addresses = buckets
              .expand((b) => b)
              .map((a) => a.pubkey)
              .where((address) => address != owner)
              .toSet()
              .take(12)
              .toList();
          for (
            var start = 0;
            start < addresses.length && !_disposed;
            start += 4
          ) {
            await Future.wait(
              addresses.skip(start).take(4).map((a) => readAddress(a, 10)),
            );
          }
        } catch (_) {
          complete = false;
        }
      }(),
    ]);
    final rows = rowsBySignature.values.toList()
      ..sort(
        (a, b) => (_integer(b['blockTime']) ?? BigInt.zero).compareTo(
          _integer(a['blockTime']) ?? BigInt.zero,
        ),
      );
    for (var offset = 0; offset < rows.length && !_disposed; offset += 4) {
      await Future.wait(
        rows.skip(offset).take(4).map((row) async {
          final sig = row['signature'];
          if (sig is! String || !_solanaHash.hasMatch(sig)) return;
          TransactionActivity? activity;
          try {
            activity = await _activity.loadSolana(sig, owner);
          } catch (_) {
            // The signature itself still identifies genuine account activity.
          }
          if (_disposed) return;
          final change = activity?.changes.firstOrNull;
          publish(
            WalletActivityEntry(
              Transaction(
                id: sig,
                type: activity?.kind.name ?? 'transaction',
                network: network.id,
                asset: 'solana.mainnet.${change?.mint ?? 'NATIVE'}',
                from: activity?.sender ?? '',
                to: activity?.recipient ?? '',
                gas: 0,
                nonce: 0,
                hash: sig,
                amount: change == null
                    ? null
                    : Amount(change.amount.abs(), change.decimals),
                created: activity?.created ?? _timestamp(row['blockTime']),
              ),
              network,
              owner,
              activity: activity,
            ),
          );
        }),
      );
    }
    return complete;
  }

  Future<WalletActivityEntry?> _bitcoinEntry(
    Network net,
    UnifiedAccount account,
    Set<String> addresses,
    String hash,
    Map data,
    Map<String, Map> rows,
  ) async {
    if (data['vout'] is! List) return null;
    final ours = addresses.map(_normalizeBitcoin).toSet();
    bool isOurs(String address) => ours.contains(_normalizeBitcoin(address));
    final outputs = (data['vout'] as List).whereType<Map>().toList();
    final mine = outputs.where((o) => isOurs(_outputAddress(o))).toList();
    var sent = false;
    for (final input in (data['vin'] as List? ?? const []).whereType<Map>()) {
      final prevHash = input['txid'];
      if (prevHash is! String || !_bitcoinHash.hasMatch(prevHash)) continue;
      Map? prev = rows[prevHash.toLowerCase()];
      if (prev == null) {
        try {
          final reply = await _request(net, 'getrawtransaction', [
            prevHash,
            true,
          ]);
          if (reply is Map) prev = reply;
        } catch (_) {
          continue;
        }
      }
      final prevOutputs = prev?['vout'];
      if (prevOutputs is List &&
          prevOutputs.whereType<Map>().any(
            (o) => o['n'] == input['vout'] && isOurs(_outputAddress(o)),
          )) {
        sent = true;
        break;
      }
    }
    if (!sent && mine.isEmpty) return null;
    final sides = sent
        ? outputs
              .where(
                (o) =>
                    !isOurs(_outputAddress(o)) && _outputAddress(o).isNotEmpty,
              )
              .toList()
        : mine;
    final amount = sides.fold(BigInt.zero, (sum, o) {
      final value = o['value'];
      return value is num && value.isFinite && value >= 0
          ? sum + BigInt.from((value * 1e8).round())
          : sum;
    });
    return WalletActivityEntry(
      Transaction(
        id: hash,
        type: 'transfer',
        network: net.id,
        asset: 'bitcoin.${net.chainId}.NATIVE',
        from: sent ? account.address : '',
        to: sent
            ? _outputAddress(sides.firstOrNull ?? const {})
            : account.address,
        gas: 0,
        nonce: 0,
        hash: hash,
        amount: Amount(amount, 8),
        created: _timestamp(data['blocktime'] ?? data['time']),
      ),
      net,
      account.address,
    );
  }

  Future<Object?> _request(
    Network net,
    String method,
    List<Object?> params,
  ) async {
    final url = net.type == NetworkType.solana
        ? Uri.https('rpc.modchain.net', '/chain/solana/rpc')
        : TransactionReceiptLookup.endpointFor(net);
    if (url == null) throw StateError('Missing history RPC');
    final response = await _client
        .post(
          url,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': method,
            'params': params,
          }),
        )
        .timeout(const Duration(seconds: 7));
    if (response.statusCode != 200) throw StateError('History RPC unavailable');
    final json = jsonDecode(response.body);
    if (json is! Map || json['error'] != null) {
      throw StateError('History RPC failed');
    }
    return json['result'];
  }

  void dispose() {
    _disposed = true;
    _activity.dispose();
    _solana.dispose();
    if (_ownsClient) _client.close();
  }
}

final _bitcoinHash = RegExp(r'^[a-fA-F0-9]{64}$');
final _evmHash = RegExp(r'^0x[a-fA-F0-9]{64}$');
final _evmAddress = RegExp(r'^0x[a-fA-F0-9]{40}$');
const _erc20Transfer =
    '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';
final _solanaHash = RegExp(r'^[1-9A-HJ-NP-Za-km-z]{64,88}$');

String _normalizeBitcoin(String address) {
  final lower = address.toLowerCase();
  if (lower.startsWith('bitcoincash:')) return lower.substring(12);
  if (lower.startsWith('bc1') ||
      lower.startsWith('ltc1') ||
      (lower.length == 42 &&
          (lower.startsWith('q') || lower.startsWith('p')))) {
    return lower;
  }
  return address;
}

String _outputAddress(Map output) {
  final script = output['scriptPubKey'];
  if (script is! Map) return '';
  final addresses = script['addresses'];
  final address =
      script['address'] ?? (addresses is List ? addresses.firstOrNull : null);
  return address is String ? address : '';
}

BigInt? _integer(Object? value) {
  if (value is int) return BigInt.from(value);
  if (value is! String) return null;
  return BigInt.tryParse(value);
}

Amount? _quantity(Object? value, int decimals) {
  final quantity = _integer(value);
  return quantity == null ? null : Amount(quantity, decimals);
}

DateTime? _timestamp(Object? value) {
  final seconds = _integer(value);
  if (seconds == null ||
      seconds <= BigInt.zero ||
      seconds > BigInt.from(9999999999)) {
    return null;
  }
  return DateTime.fromMillisecondsSinceEpoch(
    seconds.toInt() * 1000,
    isUtc: true,
  );
}
