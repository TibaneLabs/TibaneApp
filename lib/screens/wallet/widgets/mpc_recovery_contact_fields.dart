import 'package:flutter/material.dart';
import 'package:phone_form_field/phone_form_field.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/tibane_theme.dart';

enum MpcContactMode { email, phone }

class MpcRecoveryContactFields extends StatelessWidget {
  const MpcRecoveryContactFields({
    super.key,
    required this.mode,
    required this.email,
    required this.phone,
    required this.onModeChanged,
    this.enabled = true,
    this.emailValidator,
    this.onSubmitted,
  });

  final MpcContactMode mode;
  final TextEditingController email;
  final PhoneController phone;
  final ValueChanged<MpcContactMode> onModeChanged;
  final bool enabled;
  final FormFieldValidator<String>? emailValidator;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<MpcContactMode>(
          style: SegmentedButton.styleFrom(
            selectedBackgroundColor: context.tibaneColors.orange,
            selectedForegroundColor: TibaneColors.black,
          ),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
              value: MpcContactMode.email,
              label: Text(l10n.labelEmail),
              icon: const Icon(Icons.alternate_email, size: 18),
            ),
            ButtonSegment(
              value: MpcContactMode.phone,
              label: Text(l10n.labelPhone),
              icon: const Icon(Icons.phone_outlined, size: 18),
            ),
          ],
          selected: {mode},
          onSelectionChanged: enabled
              ? (selection) => onModeChanged(selection.single)
              : null,
        ),
        const SizedBox(height: 20),
        if (mode == MpcContactMode.email)
          TextFormField(
            controller: email,
            enabled: enabled,
            keyboardType: TextInputType.emailAddress,
            textInputAction: onSubmitted == null ? null : TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: const [AutofillHints.email],
            decoration: InputDecoration(labelText: l10n.inappCreateEmailLabel),
            validator: emailValidator,
            onFieldSubmitted: onSubmitted == null
                ? null
                : (_) => onSubmitted!(),
          )
        else
          PhoneFormField(
            controller: phone,
            enabled: enabled,
            countryButtonStyle: const CountryButtonStyle(
              showDialCode: true,
              showIsoCode: false,
              showFlag: true,
            ),
            decoration: InputDecoration(labelText: l10n.labelPhoneNumber),
            validator: PhoneValidator.compose([
              PhoneValidator.required(context),
              PhoneValidator.valid(context),
            ]),
            onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
          ),
      ],
    );
  }
}
