import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../constants/solana_constants.dart';
import '../models/staking_pool.dart';
import '../models/token_account.dart';
import 'solana_common.dart';

enum SolanaSignatureStatus { pending, confirmed, failed }

/// Solana RPC calls, routed by method to ModChain or Helius.
class RpcService {
  /// Test/screenshot hook: when set, every `RpcService()` returns this
  /// instance instead of constructing a new one. Subclasses constructed
  /// for screenshot mode should call the public [RpcService.real] constructor.
  static RpcService? testInstance;

  factory RpcService() => testInstance ?? RpcService.real();

  RpcService.real({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  int _requestId = 0;

  // Keep index-heavy and DAS requests on Helius until ModChain returns
  // complete, timely results for the same parameters used by the app.
  static const _modchainMethods = {
    'getAccountInfo',
    'getBalance',
    'getLatestBlockhash',
    'getSignatureStatuses',
    'getSignaturesForAddress',
    'getTransaction',
    'getTokenSupply',
  };

  /// Make a JSON-RPC request to the verified provider for this method.
  Future<dynamic> _rpc(String method, [List<dynamic>? params]) async {
    _requestId++;
    final body = jsonEncode({
      'jsonrpc': '2.0',
      'id': _requestId,
      'method': method,
      'params': params ?? [],
    });

    final response = await _client.post(
      Uri.parse(
        _modchainMethods.contains(method) ? modchainSolanaRpcUrl : heliusRpcUrl,
      ),
      headers: {'Content-Type': 'application/json'},
      body: body,
    );

    if (response.statusCode != 200) {
      throw Exception('RPC error: ${response.statusCode}');
    }

    final json = jsonDecode(response.body);
    if (json['error'] != null) {
      throw Exception('RPC error: ${json['error']['message']}');
    }

    return json['result'];
  }

  /// Parsed, confirmed transaction including inner instructions and balances.
  Future<Map<String, dynamic>?> getParsedTransaction(String signature) async {
    final result = await _rpc('getTransaction', [
      signature,
      {
        'encoding': 'jsonParsed',
        'commitment': 'confirmed',
        // Solana v1 (SIMD-0385) transactions are live on mainnet; asking for
        // version 0 makes the node refuse them, as libwallet's sync does too.
        'maxSupportedTransactionVersion': 1,
      },
    ]);
    return result == null ? null : Map<String, dynamic>.from(result as Map);
  }

  /// Broadcast a fully signed transaction; returns its base58 signature.
  /// Used by backends that sign but cannot send themselves (CatCard).
  Future<String> sendTransaction(
    Uint8List signedTx, {
    bool skipPreflight = false,
  }) async {
    final result = await _rpc('sendTransaction', [
      base64Encode(signedTx),
      {
        'encoding': 'base64',
        'skipPreflight': skipPreflight,
        'preflightCommitment': 'confirmed',
      },
    ]);
    return result as String;
  }

  /// Get latest blockhash for transaction building
  Future<String> getLatestBlockhash() async {
    final result = await _rpc('getLatestBlockhash', [
      {'commitment': 'finalized'},
    ]);
    return result['value']['blockhash'] as String;
  }

  /// Poll `getSignatureStatuses` until the tx hits `confirmed` (or better),
  /// or the deadline passes. Returns true if confirmed, false on timeout.
  /// Subsequent reads at `confirmed` commitment will see the tx's effects.
  Future<bool> confirmTransaction(
    String signature, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final result = await _rpc('getSignatureStatuses', [
        [signature],
        {'searchTransactionHistory': true},
      ]);
      final status = (result['value'] as List).first;
      if (status is Map) {
        final cs = status['confirmationStatus'] as String?;
        if (cs == 'confirmed' || cs == 'finalized') return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  /// A confirmed signature may still carry an on-chain execution error.
  Future<List<SolanaSignatureStatus>> getSignatureStatuses(
    List<String> signatures,
  ) async {
    final result = await _rpc('getSignatureStatuses', [
      signatures,
      {'searchTransactionHistory': true},
    ]);
    final values = result['value'] as List;
    if (values.length != signatures.length) {
      throw const FormatException('Unexpected signature status count');
    }
    return values.map((status) {
      if (status is! Map ||
          (status['confirmationStatus'] != 'confirmed' &&
              status['confirmationStatus'] != 'finalized') ||
          !status.containsKey('err')) {
        return SolanaSignatureStatus.pending;
      }
      return status['err'] != null
          ? SolanaSignatureStatus.failed
          : SolanaSignatureStatus.confirmed;
    }).toList();
  }

  /// Simulate a transaction (skips signature verification)
  Future<Map<String, dynamic>> simulateTransaction(Uint8List txBytes) async {
    final b64 = base64Encode(txBytes);
    final result = await _rpc('simulateTransaction', [
      b64,
      {
        'encoding': 'base64',
        'sigVerify': false,
        'replaceRecentBlockhash': true,
      },
    ]);
    return result['value'] as Map<String, dynamic>;
  }

  /// Get SOL balance for an address. Uses `confirmed` commitment so a
  /// just-confirmed tx is reflected within ~2s instead of waiting ~13s for
  /// finalization (the RPC default) — matches [confirmTransaction]'s level.
  Future<BigInt> getBalance(String address) async {
    final result = await _rpc('getBalance', [
      address,
      {'commitment': 'confirmed'},
    ]);
    return BigInt.from(result['value'] as int);
  }

  /// Get account info (raw bytes)
  Future<Uint8List?> getAccountInfo(String address) async {
    final result = await _rpc('getAccountInfo', [
      address,
      {'encoding': 'base64'},
    ]);

    if (result == null || result['value'] == null) return null;
    final data = result['value']['data'];
    if (data is List && data.isNotEmpty) {
      return base64Decode(data[0] as String);
    }
    return null;
  }

  /// Get account info with lamports
  Future<({Uint8List? data, BigInt lamports, String? owner})?>
  getAccountInfoFull(String address) async {
    final result = await _rpc('getAccountInfo', [
      address,
      {'encoding': 'base64'},
    ]);

    if (result == null || result['value'] == null) return null;
    final value = result['value'] as Map<String, dynamic>;
    final data = value['data'];
    Uint8List? bytes;
    if (data is List && data.isNotEmpty) {
      bytes = base64Decode(data[0] as String);
    }
    return (
      data: bytes,
      lamports: BigInt.from(value['lamports'] as int),
      owner: value['owner'] as String?,
    );
  }

  /// Get token accounts by owner (SPL Token program)
  Future<List<TokenAccount>> getTokenAccountsByOwner(
    String owner, {
    bool token2022 = false,
  }) async {
    final programId = token2022 ? token2022ProgramId : splTokenProgramId;
    final result = await _rpc('getTokenAccountsByOwner', [
      owner,
      {'programId': programId},
      // `confirmed` so a just-confirmed token transfer shows within ~2s rather
      // than waiting ~13s for finalization (the RPC default).
      {'encoding': 'jsonParsed', 'commitment': 'confirmed'},
    ]);

    final accounts = <TokenAccount>[];
    final value = result['value'] as List;

    for (final item in value) {
      final pubkey = item['pubkey'] as String;
      final accountData = item['account'] as Map<String, dynamic>;
      final lamports = accountData['lamports'] as int;
      final parsed =
          accountData['data']['parsed']['info'] as Map<String, dynamic>;
      final tokenAmount = parsed['tokenAmount'] as Map<String, dynamic>;

      accounts.add(
        TokenAccount(
          pubkey: pubkey,
          mint: parsed['mint'] as String,
          owner: parsed['owner'] as String,
          amount: BigInt.parse(tokenAmount['amount'] as String),
          decimals: tokenAmount['decimals'] as int,
          rentLamports: BigInt.from(lamports),
          isToken2022: token2022,
          isNative: parsed['isNative'] == true,
          closeAuthority: parsed['closeAuthority'] as String?,
        ),
      );
    }

    return accounts;
  }

  /// Get all staking pools from the ChiefStaker program
  Future<List<StakingPool>> getAllStakingPools() async {
    final result = await _rpc('getProgramAccounts', [
      chiefStakerProgramId,
      {
        'encoding': 'base64',
        'filters': [
          {
            'memcmp': {'offset': 0, 'bytes': base58Encode(poolDiscriminator)},
          },
        ],
      },
    ]);

    final pools = <StakingPool>[];
    for (final item in result as List) {
      final pubkey = item['pubkey'] as String;
      final data = base64Decode((item['account']['data'] as List)[0] as String);
      final pool = StakingPool.deserialize(pubkey, data);
      if (pool != null) {
        // Get reward balance from account lamports
        final lamports = item['account']['lamports'] as int;
        // Pool lamports minus rent = reward balance (approximately)
        final rent = 3800000; // ~0.0038 SOL rent for pool account
        pool.rewardBalance = BigInt.from((lamports - rent).clamp(0, lamports));
        pools.add(pool);
      }
    }

    return pools;
  }

  /// Re-fetch a single staking pool's on-chain data
  Future<StakingPool?> getStakingPool(String address) async {
    final result = await _rpc('getAccountInfo', [
      address,
      {'encoding': 'base64', 'commitment': 'confirmed'},
    ]);
    final value = result['value'];
    if (value == null || value['owner'] != chiefStakerProgramId) return null;
    final data = base64Decode((value['data'] as List)[0] as String);
    final pool = StakingPool.deserialize(address, data);
    if (pool != null) {
      final lamports = value['lamports'] as int;
      final rent = 3800000;
      pool.rewardBalance = BigInt.from((lamports - rent).clamp(0, lamports));
    }
    return pool;
  }

  /// Fetch the on-chain precision when a pool is not in the directory.
  Future<int> getTokenDecimals(String mint) async {
    final result = await _rpc('getTokenSupply', [mint]);
    final decimals = result['value']['decimals'] as int;
    if (decimals < 0 || decimals > 255) {
      throw const FormatException('Invalid token decimals');
    }
    return decimals;
  }

  /// One owner-scoped scan across all pools, including older stake layouts.
  Future<List<UserStake>> getUserStakes(String owner) async {
    final result = await _rpc('getProgramAccounts', [
      chiefStakerProgramId,
      {
        'encoding': 'base64',
        'commitment': 'confirmed',
        'filters': [
          {
            'memcmp': {
              'offset': 0,
              'bytes': base58Encode(userStakeDiscriminator),
            },
          },
          {
            'memcmp': {'offset': 8, 'bytes': owner},
          },
        ],
      },
    ]);
    final stakes = <UserStake>[];
    for (final row in result as List) {
      final account = row['account'];
      if (account['owner'] != chiefStakerProgramId) continue;
      final stake = UserStake.deserialize(
        base64Decode((account['data'] as List).first as String),
      );
      if (stake != null && stake.owner == owner) stakes.add(stake);
    }
    return stakes;
  }

  /// Get member count for a pool by counting user stake accounts
  Future<int> getPoolMemberCount(String poolAddress) async {
    final result = await _rpc('getProgramAccounts', [
      chiefStakerProgramId,
      {
        'encoding': 'base64',
        'dataSlice': {'offset': 0, 'length': 0},
        'filters': [
          {
            'memcmp': {
              'offset': 0,
              'bytes': base58Encode(userStakeDiscriminator),
            },
          },
          {
            'memcmp': {'offset': 40, 'bytes': poolAddress},
          },
        ],
      },
    ]);
    return (result as List).length;
  }

  /// Get member counts for all pools in a single RPC call.
  /// Returns a map of pool address -> member count.
  Future<Map<String, int>> getAllMemberCounts() async {
    final result = await _rpc('getProgramAccounts', [
      chiefStakerProgramId,
      {
        'encoding': 'base64',
        'dataSlice': {'offset': 40, 'length': 32},
        'filters': [
          {
            'memcmp': {
              'offset': 0,
              'bytes': base58Encode(userStakeDiscriminator),
            },
          },
        ],
      },
    ]);

    final counts = <String, int>{};
    for (final item in result as List) {
      final data = base64Decode((item['account']['data'] as List)[0] as String);
      if (data.length >= 32) {
        final poolAddress = base58Encode(data.sublist(0, 32));
        counts[poolAddress] = (counts[poolAddress] ?? 0) + 1;
      }
    }
    return counts;
  }

  /// Get a user's stake account for a specific pool
  Future<UserStake?> getUserStake(
    String poolAddress,
    String userAddress,
  ) async {
    // Derive the user stake PDA
    // For now, we search by filters
    final result = await _rpc('getProgramAccounts', [
      chiefStakerProgramId,
      {
        'encoding': 'base64',
        'filters': [
          {
            'memcmp': {
              'offset': 0,
              'bytes': base58Encode(userStakeDiscriminator),
            },
          },
          {
            'memcmp': {'offset': 8, 'bytes': userAddress},
          },
          {
            'memcmp': {'offset': 40, 'bytes': poolAddress},
          },
        ],
      },
    ]);

    final accounts = result as List;
    if (accounts.isEmpty) return null;

    final data = base64Decode(
      (accounts[0]['account']['data'] as List)[0] as String,
    );
    return UserStake.deserialize(data);
  }

  /// Get all user stake accounts for a specific pool (for members leaderboard)
  Future<List<({String address, UserStake stake})>> getUserStakesForPool(
    String poolAddress,
  ) async {
    final results = <({String address, UserStake stake})>[];

    // Filter by discriminator + pool only — never by dataSize. UserStake has
    // grown over time (153 → 161 → 177 → 178 bytes as fields were added), and
    // accounts of every historical size coexist on-chain until they realloc.
    // A dataSize filter silently drops whichever sizes aren't listed (it was
    // missing the current 178-byte accounts). UserStake.deserialize tolerates
    // any size >= 153, so match all of them and let it parse.
    final result = await _rpc('getProgramAccounts', [
      chiefStakerProgramId,
      {
        'encoding': 'base64',
        'filters': [
          {
            'memcmp': {
              'offset': 0,
              'bytes': base58Encode(userStakeDiscriminator),
            },
          },
          {
            'memcmp': {'offset': 40, 'bytes': poolAddress},
          },
        ],
      },
    ]);

    for (final item in result as List) {
      final pubkey = item['pubkey'] as String;
      final data = base64Decode((item['account']['data'] as List)[0] as String);
      final stake = UserStake.deserialize(data);
      if (stake != null && stake.amount > BigInt.zero) {
        results.add((address: pubkey, stake: stake));
      }
    }

    return results;
  }

  /// Get assets by owner via Helius DAS API (for NFTs and domains)
  Future<List<Map<String, dynamic>>> getAssetsByOwner(
    String owner, {
    int page = 1,
    int limit = 1000,
  }) async {
    try {
      final body = jsonEncode({
        'jsonrpc': '2.0',
        'id': ++_requestId,
        'method': 'getAssetsByOwner',
        'params': {
          'ownerAddress': owner,
          'page': page,
          'limit': limit,
          'displayOptions': {'showFungible': false, 'showNativeBalance': false},
        },
      });

      final response = await _client.post(
        Uri.parse(heliusRpcUrl),
        headers: {'Content-Type': 'application/json'},
        body: body,
      );

      if (response.statusCode != 200) return [];
      final json = jsonDecode(response.body);
      if (json['error'] != null || json['result'] == null) return [];

      return (json['result']['items'] as List).cast<Map<String, dynamic>>();
    } catch (e) {
      debugPrint('getAssetsByOwner error: $e');
      return [];
    }
  }

  /// Get asset proof for compressed NFT burning
  Future<Map<String, dynamic>?> getAssetProof(String assetId) async {
    try {
      final body = jsonEncode({
        'jsonrpc': '2.0',
        'id': ++_requestId,
        'method': 'getAssetProof',
        'params': {'id': assetId},
      });

      final response = await _client.post(
        Uri.parse(heliusRpcUrl),
        headers: {'Content-Type': 'application/json'},
        body: body,
      );

      if (response.statusCode != 200) return null;
      final json = jsonDecode(response.body);
      if (json['error'] != null || json['result'] == null) return null;
      return json['result'] as Map<String, dynamic>;
    } catch (e) {
      debugPrint('getAssetProof error: $e');
      return null;
    }
  }

  /// Get sharing config account for a pump.fun token
  Future<Uint8List?> getSharingConfig(String mint) async {
    final (configAddr, _) = findProgramAddressFromStrings([
      utf8.encode('sharing-config'),
      base58Decode(mint),
    ], pumpFeesProgramId);
    return getAccountInfo(configAddr);
  }

  /// Get token metadata from Helius getAsset
  Future<TokenMetadata?> getAsset(String mint) async {
    try {
      return await _requestAsset(mint, heliusRpcUrl);
    } catch (e) {
      debugPrint('getAsset error: $e');
      return null;
    }
  }

  /// Read DAS metadata from ModChain only. Errors are reported to the caller.
  Future<TokenMetadata?> getAssetFromModChain(String mint) => _requestAsset(
    mint,
    modchainSolanaRpcUrl,
  ).timeout(const Duration(seconds: 10));

  Future<TokenMetadata?> _requestAsset(String mint, String rpcUrl) async {
    final response = await _client.post(
      Uri.parse(rpcUrl),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': ++_requestId,
        'method': 'getAsset',
        'params': {'id': mint},
      }),
    );
    if (response.statusCode != 200) {
      throw StateError('getAsset HTTP ${response.statusCode}');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    if (json['error'] case final Map error) {
      if (error['code'] == -32004) return null;
      throw StateError('getAsset RPC ${error['code']}: ${error['message']}');
    }
    if (json['error'] != null || !json.containsKey('result')) {
      throw const FormatException('Invalid getAsset response');
    }
    final result = json['result'];
    if (result == null) return null;
    final token = TokenMetadata.fromHeliusAsset(result as Map<String, dynamic>);
    if (token.mint != mint) {
      throw const FormatException('getAsset returned a different mint');
    }
    return token;
  }

  /// Batch get token metadata
  Future<Map<String, TokenMetadata>> getAssetBatch(List<String> mints) async {
    if (mints.isEmpty) return {};

    try {
      final body = jsonEncode({
        'jsonrpc': '2.0',
        'id': ++_requestId,
        'method': 'getAssetBatch',
        'params': {'ids': mints},
      });

      final response = await _client.post(
        Uri.parse(heliusRpcUrl),
        headers: {'Content-Type': 'application/json'},
        body: body,
      );

      if (response.statusCode != 200) return {};
      final json = jsonDecode(response.body);
      if (json['error'] != null || json['result'] == null) return {};

      final result = <String, TokenMetadata>{};
      for (final item in json['result'] as List) {
        if (item != null) {
          final meta = TokenMetadata.fromHeliusAsset(
            item as Map<String, dynamic>,
          );
          if (meta.mint.isNotEmpty) {
            result[meta.mint] = meta;
          }
        }
      }
      return result;
    } catch (e) {
      debugPrint('getAssetBatch error: $e');
      return {};
    }
  }

  /// Get top token holders
  Future<List<TokenHolder>> getTopHolders(String mint, {int limit = 10}) async {
    try {
      final result = await _rpc('getTokenLargestAccounts', [mint]);
      final value = result['value'] as List;

      // Get total supply for percentage calculation
      final supplyResult = await _rpc('getTokenSupply', [mint]);
      final totalSupply = BigInt.parse(
        supplyResult['value']['amount'] as String,
      );

      final holders = <TokenHolder>[];
      for (final item in value.take(limit)) {
        final amount = BigInt.parse(item['amount'] as String);
        final percentage = totalSupply > BigInt.zero
            ? (amount * BigInt.from(10000) ~/ totalSupply).toDouble() / 100
            : 0.0;
        holders.add(
          TokenHolder(
            address: item['address'] as String,
            amount: amount,
            percentage: percentage,
          ),
        );
      }
      return holders;
    } catch (e) {
      debugPrint('getTopHolders error: $e');
      return [];
    }
  }

  /// Get recent transactions for an address
  Future<List<Map<String, dynamic>>> getSignaturesForAddress(
    String address, {
    int limit = 20,
  }) async {
    try {
      final result = await _rpc('getSignaturesForAddress', [
        address,
        {'limit': limit},
      ]);
      return (result as List).map((e) => e as Map<String, dynamic>).toList();
    } catch (e) {
      debugPrint('getSignatures error: $e');
      return [];
    }
  }

  void dispose() {
    _client.close();
  }
}
