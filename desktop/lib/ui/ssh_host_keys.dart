import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../ackwrap_api.dart' show SshHostKeyChallenge;
import '../ssh_hosts_api.dart';
import 'advanced_tool_widgets.dart';
import '../l10n/desktop_language.dart';

class SshTrustDialog extends StatelessWidget {
  const SshTrustDialog({
    super.key,
    required this.hostName,
    required this.challenge,
    required this.active,
    required this.submit,
  });

  final String hostName;
  final SshHostKeyChallenge challenge;
  final bool Function() active;
  final Future<void> Function() submit;

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    title: challenge.rotate
        ? strings.hostPrintsHaveChanged
        : strings.firstTimeTrustingHostSFingerprints,
    label: challenge.rotate
        ? strings.confirmationOfRotation
        : strings.confirmTrust,
    variant: challenge.rotate
        ? AckwrapButtonVariant.danger
        : AckwrapButtonVariant.primary,
    active: active,
    content: (_) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Text(strings.connectionToHasBeenSuspendedCheck(hostName.toString())),
        Text(strings.keyType(challenge.keyType.toString())),
        if (challenge.trustedFingerprint case final prior?)
          AckwrapField(
            label: strings.trustedFingerprint,
            child: SelectableText(prior),
          ),
        AckwrapField(
          label: strings.gotSha256Fingerprints,
          child: SelectableText(challenge.fingerprint),
        ),
      ],
    ),
    submit: () async {
      await submit();
      return true;
    },
  );
}

class SshSavedKeyDialog extends StatelessWidget {
  const SshSavedKeyDialog({
    super.key,
    required this.hostName,
    required this.hostKey,
    required this.active,
    required this.remove,
  });

  final String hostName;
  final SshHostKey hostKey;
  final bool Function() active;
  final Future<void> Function() remove;

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    title: strings.trustedHostFingerprint,
    label: strings.removeTrust,
    variant: AckwrapButtonVariant.danger,
    active: active,
    content: (_) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Text('「$hostName」 · ${hostKey.type}'),
        SelectableText(hostKey.fingerprint),
        Text(strings.whenRemovedHostFingerprintWillNeed),
      ],
    ),
    submit: () async {
      await remove();
      return true;
    },
  );
}
