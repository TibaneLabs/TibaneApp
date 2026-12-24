import 'package:flutter_test/flutter_test.dart';
import 'package:libwallet/libwallet.dart';
import 'package:tibaneapp/services/wallet/web3_origin.dart';

class _RegistryTransport implements Transport {
  @override
  Future<dynamic> request(
    String path,
    String verb, [
    Map<String, dynamic>? params,
  ]) async {
    expect(path, 'Web3:setTrustedOrigins');
    expect(verb, 'POST');
    expect(params, {
      'Origins': [
        {'Origin': 'https://www.tibane.net', 'Name': 'Tibane Labs'},
      ],
      'Replace': false,
    });
    return [
      {'origin': 'https://www.tibane.net', 'name': 'Tibane Labs'},
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'registers only the exact HTTPS origin and keeps built-in sites',
    () async {
      await registerTibaneBrowserOrigin(Web3Api(_RegistryTransport()));
    },
  );

  test('keeps only the canonical HTTP security origin', () {
    expect(
      web3SecurityOrigin('https://Example.COM:8443/swap?token=secret#route'),
      'https://example.com:8443',
    );
    expect(
      web3SecurityOrigin('https://example.com/wallet'),
      'https://example.com',
    );
  });

  test('rejects opaque and non-web origins', () {
    expect(web3SecurityOrigin('about:blank'), isNull);
    expect(web3SecurityOrigin('walletconnect:'), isNull);
    expect(web3SecurityOrigin('not a url'), isNull);
  });
}
