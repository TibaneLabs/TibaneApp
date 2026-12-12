import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phone_form_field/phone_form_field.dart';
import 'package:tibaneapp/l10n/gen/app_localizations.dart';
import 'package:tibaneapp/screens/wallet/new_recovery_contact_screen.dart';

Future<void> _open(WidgetTester tester, ValueChanged<String?> onSubmit) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: [
        ...AppLocalizations.localizationsDelegates,
        ...PhoneFieldLocalization.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => onSubmit(
              await Navigator.of(context).push<String>(
                MaterialPageRoute(
                  builder: (_) => const NewRecoveryContactScreen(),
                ),
              ),
            ),
            child: const Text('Open contact form'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open contact form'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('email is the default and validates before continuing', (
    tester,
  ) async {
    String? contact;
    await _open(tester, (value) => contact = value);
    final field = find.byType(TextFormField);
    expect(find.byType(PhoneFormField), findsNothing);
    await tester.enterText(field, '+12025550123');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(contact, isNull);
    expect(find.text('Enter a valid email address'), findsOneWidget);
    await tester.enterText(field, '  recovery@example.test  ');
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(contact, 'recovery@example.test');
  });

  testWidgets('phone picker uses the selected country code', (tester) async {
    String? contact;
    await _open(tester, (value) => contact = value);
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    final phone = find.byType(PhoneFormField);
    expect(phone, findsOneWidget);
    await tester.tap(find.text('+ 1'));
    await tester.pumpAndSettle();
    final search = find.byType(TextField).last;
    await tester.enterText(search, 'Uni');
    await tester.enterText(search, 'United Kingdom');
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(ListTile),
        matching: find.text('United Kingdom'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('+ 44'), findsOneWidget);
    final number = find.descendant(of: phone, matching: find.byType(TextField));
    await tester.enterText(number, '7111111111');
    expect(
      tester.widget<PhoneFormField>(phone).controller!.value.isValid(),
      isTrue,
    );
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(contact, '+447111111111');
  });
}
