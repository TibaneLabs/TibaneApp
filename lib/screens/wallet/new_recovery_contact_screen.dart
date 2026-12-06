import 'package:flutter/material.dart';
import 'package:phone_form_field/phone_form_field.dart';

import '../../l10n/l10n.dart';
import '../../widgets/gradient_button.dart';
import 'widgets/mpc_recovery_contact_fields.dart';

class NewRecoveryContactScreen extends StatefulWidget {
  const NewRecoveryContactScreen({super.key});

  @override
  State<NewRecoveryContactScreen> createState() =>
      _NewRecoveryContactScreenState();
}

class _NewRecoveryContactScreenState extends State<NewRecoveryContactScreen> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _phone = PhoneController(
    initialValue: const PhoneNumber(isoCode: IsoCode.US, nsn: ''),
  );
  MpcContactMode _mode = MpcContactMode.email;

  @override
  void dispose() {
    _email.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      _mode == MpcContactMode.email
          ? _email.text.trim()
          : _phone.value.international,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.securityChangeContactTitle)),
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                l10n.securityChangeContactSubtitle,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 20),
              MpcRecoveryContactFields(
                mode: _mode,
                email: _email,
                phone: _phone,
                onModeChanged: (mode) {
                  FocusScope.of(context).unfocus();
                  setState(() => _mode = mode);
                },
                emailValidator: (value) {
                  final email = value?.trim() ?? '';
                  return email.length <= 254 &&
                          RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)
                      ? null
                      : l10n.inappCreateErrInvalidEmail;
                },
                onSubmitted: _submit,
              ),
              const SizedBox(height: 20),
              GradientButton(
                label: l10n.actionNext,
                expanded: true,
                onPressed: _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
