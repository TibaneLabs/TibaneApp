import 'package:libwallet/libwallet.dart' show Account, Wallet;

import 'signing.dart' show isSingleDeviceKeyWallet;
import 'unified_account.dart';
import 'wallet_export_format.dart' show isNormalMnemonicWallet;

enum AccountKeyExportKind { seed, imported }

bool sameAccountKeyAddress(String chain, String a, String b) =>
    chain == 'solana' ? a == b : a.toLowerCase() == b.toLowerCase();

AccountKeyExportKind? accountKeyExportKind(
  UnifiedAccount selected,
  Account? account,
  Wallet? wallet,
) {
  if (!selected.isInApp ||
      selected.isVirtual ||
      account == null ||
      wallet == null ||
      account.id != selected.accountId ||
      account.wallet != selected.walletId ||
      account.wallet != wallet.id ||
      account.address.isEmpty ||
      account.address == 'N/A' ||
      account.pubkey.isEmpty ||
      !sameAccountKeyAddress(
        selected.chain,
        selected.address,
        account.address,
      )) {
    return null;
  }
  final matchesChain = switch (selected.chain) {
    'solana' => account.type == 'solana' && wallet.curve == 'ed25519',
    'ethereum' || 'evm' =>
      (account.type == 'ethereum' || account.type == 'evm') &&
          wallet.curve == 'secp256k1',
    _ => false,
  };
  if (!matchesChain) return null;
  if (isNormalMnemonicWallet(wallet) &&
      account.type != 'evm' &&
      account.path.isNotEmpty) {
    return AccountKeyExportKind.seed;
  }
  if (!selected.isMainWalletContext &&
      isSingleDeviceKeyWallet(wallet) &&
      account.index == 0 &&
      account.pubkey == wallet.pubkey) {
    return AccountKeyExportKind.imported;
  }
  return null;
}
