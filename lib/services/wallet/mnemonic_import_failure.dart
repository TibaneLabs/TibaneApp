import 'dart:async';

import 'package:libwallet/libwallet.dart' show LibwalletException;

import '../../l10n/gen/app_localizations.dart';

enum MnemonicImportStage {
  prepare,
  saveWallet,
  createAccount,
  restoreSelection,
  groupWallets,
  cleanup,
  openWallet,
  unknown,
}

enum MnemonicImportNetwork { solana, ethereum, bitcoin, ethereumBitcoin }

enum MnemonicImportIssue {
  invalidWord,
  invalidChecksum,
  invalidWordCount,
  shortPassword,
  duplicate,
  busy,
  selectionChanged,
  cleanupIncomplete,
  timeout,
  unexpected,
}

/// Deliberately holds no raw SDK message or caller input. SDK errors can
/// contain recovery words or credentials; details only show vetted fields.
class MnemonicImportFailure extends StateError {
  MnemonicImportFailure({
    required this.stage,
    this.issue = MnemonicImportIssue.unexpected,
    this.network,
    this.wordPosition,
    this.nativeStatus,
  }) : super(switch (issue) {
         MnemonicImportIssue.cleanupIncomplete =>
           'mnemonic_rollback_incomplete',
         MnemonicImportIssue.busy => 'wallet_busy',
         MnemonicImportIssue.selectionChanged => 'wallet_operation_changed',
         _ => 'mnemonic_import_${issue.name}',
       });

  final MnemonicImportStage stage;
  final MnemonicImportIssue issue;
  final MnemonicImportNetwork? network;
  final int? wordPosition;
  final int? nativeStatus;

  factory MnemonicImportFailure.from(
    Object error, {
    MnemonicImportStage stage = MnemonicImportStage.unknown,
    MnemonicImportNetwork? network,
  }) {
    if (error is MnemonicImportFailure) return error;
    final message = switch (error) {
      LibwalletException(:final message) => message.toLowerCase(),
      StateError(:final message) => message,
      _ => '',
    };
    final word = RegExp(
      r'word #(\d{1,2}) is not in the bip-39 wordlist',
    ).firstMatch(message);
    final position = word == null ? null : int.tryParse(word.group(1)!);
    final issue = switch (message) {
      'wallet_busy' => MnemonicImportIssue.busy,
      'wallet_operation_changed' => MnemonicImportIssue.selectionChanged,
      'mnemonic_rollback_incomplete' => MnemonicImportIssue.cleanupIncomplete,
      'Mnemonic import returned an existing wallet' =>
        MnemonicImportIssue.duplicate,
      _ when stage == MnemonicImportStage.saveWallet && word != null =>
        MnemonicImportIssue.invalidWord,
      _
          when stage == MnemonicImportStage.saveWallet &&
              message.contains('mnemonic checksum failed') =>
        MnemonicImportIssue.invalidChecksum,
      _
          when stage == MnemonicImportStage.saveWallet &&
              message.contains('mnemonic must be 12/15/.../24 words') =>
        MnemonicImportIssue.invalidWordCount,
      _
          when stage == MnemonicImportStage.saveWallet &&
              message.contains('password is too short') =>
        MnemonicImportIssue.shortPassword,
      _ when error is TimeoutException => MnemonicImportIssue.timeout,
      _ => MnemonicImportIssue.unexpected,
    };
    final status =
        error is LibwalletException &&
            RegExp(r'^[1-5]\d{2}$').hasMatch(error.code)
        ? int.tryParse(error.code)
        : null;
    return MnemonicImportFailure(
      stage: issue == MnemonicImportIssue.cleanupIncomplete
          ? MnemonicImportStage.cleanup
          : stage,
      issue: issue,
      network: network,
      wordPosition: position != null && position >= 1 && position <= 24
          ? position
          : null,
      nativeStatus: status,
    );
  }

  String get diagnostic => [
    'MNEMONIC_IMPORT',
    stage.name,
    issue.name,
    if (network case final chain?) chain.name,
    if (nativeStatus case final status?) 'LibWallet $status',
    if (issue == MnemonicImportIssue.invalidWord && wordPosition != null)
      'word #$wordPosition',
  ].join(' / ');

  String localizedMessage(AppLocalizations l10n) {
    if (stage == MnemonicImportStage.openWallet) return l10n.mnemonicOpenFailed;
    return switch (issue) {
      MnemonicImportIssue.invalidWord =>
        wordPosition == null
            ? l10n.mnemonicInvalidChecksum
            : l10n.mnemonicUnknownWord(wordPosition!),
      MnemonicImportIssue.invalidChecksum => l10n.mnemonicInvalidChecksum,
      MnemonicImportIssue.invalidWordCount => l10n.mnemonicInvalidWordCount,
      MnemonicImportIssue.shortPassword => l10n.mnemonicPasswordTooShort,
      MnemonicImportIssue.duplicate => l10n.privateKeyAlreadyImportedBody,
      MnemonicImportIssue.busy => l10n.walletErrorWalletBusy,
      MnemonicImportIssue.selectionChanged =>
        l10n.mnemonicImportSelectionChanged,
      MnemonicImportIssue.cleanupIncomplete => l10n.seedCreateIncomplete,
      MnemonicImportIssue.timeout => l10n.walletErrorRequestTimedOut,
      MnemonicImportIssue.unexpected => switch ((stage, network)) {
        (MnemonicImportStage.createAccount, final chain?) =>
          l10n.mnemonicAccountSetupFailed(switch (chain) {
            MnemonicImportNetwork.solana => 'Solana',
            MnemonicImportNetwork.ethereum => 'Ethereum',
            MnemonicImportNetwork.bitcoin => 'Bitcoin',
            MnemonicImportNetwork.ethereumBitcoin => 'Ethereum / Bitcoin',
          }),
        _ => l10n.walletErrorGenericRetry,
      },
    };
  }
}
