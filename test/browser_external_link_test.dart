import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/browser/external_link.dart';
import 'package:tibaneapp/theme/tibane_theme.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  ExternalLinkPolicy policy(String url, {bool mainFrame = true}) =>
      externalLinkPolicy(Uri.parse(url), mainFrame: mainFrame);

  test('web pages load in place, from any frame', () {
    expect(policy('https://app.example/x'), ExternalLinkPolicy.navigate);
    expect(policy('http://app.example'), ExternalLinkPolicy.navigate);
    expect(
      policy('https://ads.example', mainFrame: false),
      ExternalLinkPolicy.navigate,
    );
    expect(policy('about:blank'), ExternalLinkPolicy.navigate);
  });

  test('other apps need the top page and a prompt', () {
    for (final url in [
      'mailto:a@example.com',
      'tel:+15551234',
      'solana:abc',
      'phantom://browse',
    ]) {
      expect(policy(url), ExternalLinkPolicy.ask, reason: url);
      expect(
        policy(url, mainFrame: false),
        ExternalLinkPolicy.refuse,
        reason: '$url from a frame',
      );
    }
  });

  test('local content and code schemes are refused', () {
    for (final url in [
      'file:///data/data/net.tibane.tibaneapp/shared_prefs/x.xml',
      'content://com.android.externalstorage/x',
      'javascript:alert(1)',
      'data:text/html,hi',
      'intent://scan/#Intent;scheme=zxing;package=com.evil;end',
      'INTENT://x#Intent;end',
    ]) {
      expect(policy(url), ExternalLinkPolicy.refuse, reason: url);
    }
  });

  test('the prompt names the destination, not the whole link', () {
    expect(
      externalLinkLabel(Uri.parse('phantom://browse/x?ref=very-long')),
      'phantom:browse',
    );
    expect(externalLinkLabel(Uri.parse('tel:+15551234')), 'tel:+15551234');
    final long = externalLinkLabel(Uri.parse('mailto:${'a' * 100}@x.com'));
    expect(long.length, lessThan(60));
  });

  testWidgets('declining the prompt keeps the user in the browser', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: TibaneTheme.darkTheme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const Scaffold();
          },
        ),
      ),
    );
    final declined = confirmExternalLink(context, Uri.parse('tel:+15551234'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('external-link-target')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await declined, isFalse);

    final accepted = confirmExternalLink(context, Uri.parse('tel:+15551234'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('external-link-open')));
    await tester.pumpAndSettle();
    expect(await accepted, isTrue);
  });
}
