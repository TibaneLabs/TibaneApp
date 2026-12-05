import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';

// Offline fixture only: no real recovery contacts and no transactions.
const [root, operation] = process.argv.slice(2);
const {LibwalletEngine} = await import(pathToFileURL(join(root, 'wallet/engine.js')));
const wasm = await readFile(join(root, 'vendor/libwallet/libwallet_bg.wasm'));
const engine = await new LibwalletEngine().init(wasm);
const password = 'interop-fixture-password';
try {
  if (operation === 'export') {
    const pair = await engine.request('StoreKey:create');
    const wallet = await engine.request('Wallet', {
      Name: 'Synthetic WASM MPC',
      Curve: 'ed25519',
      Keys: [
        {Type: 'StoreKey', Key: pair.public},
        {Type: 'Password', Key: password},
        {Type: 'Password', Key: 'independent fixture password'},
      ],
    });
    const store = wallet.Keys.find(key => key.Type === 'StoreKey');
    const passwordKey = wallet.Keys.find(key => key.Type === 'Password');
    const keys = [
      {Id: store.Id, Type: 'StoreKey', Key: pair.private},
      {Id: passwordKey.Id, Type: 'Password', Key: password},
    ];
    const account = await engine.createAccount(wallet, keys);
    await engine.prove(account.Address, account.Id, keys);
    const files = await engine.request('Wallet:backup', {Id: wallet.Id});
    process.stdout.write(JSON.stringify({
      files, walletId: wallet.Id, accountId: account.Id, address: account.Address, keys,
    }));
  } else {
    assert.equal(operation, 'restore');
    let input = '';
    for await (const chunk of process.stdin.setEncoding('utf8')) input += chunk;
    const fixture = JSON.parse(input);
    await engine.request('Wallet:restore', {files: fixture.files});
    const accounts = await engine.request('Account', {}, 'GET');
    const account = accounts.find(item => item.Id === fixture.accountId);
    assert.equal(account?.Wallet, fixture.walletId);
    assert.equal(account?.Address, fixture.address);
    await assert.rejects(engine.prove(account.Address, account.Id, fixture.keys.slice(1)));
    await engine.prove(account.Address, account.Id, fixture.keys);
  }
} finally {
  engine.destroy();
}
