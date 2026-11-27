import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../ackwrap_api.dart' show SshHostKeyChallenge;
import '../ssh_hosts_api.dart';
import 'advanced_tool_widgets.dart';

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
    title: challenge.rotate ? '主机指纹已变化' : '首次信任主机指纹',
    label: challenge.rotate ? '确认轮换' : '确认信任',
    variant: challenge.rotate
        ? AckwrapButtonVariant.danger
        : AckwrapButtonVariant.primary,
    active: active,
    content: (_) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Text('「$hostName」的连接已中止。请通过可信渠道核对指纹，再决定是否信任。'),
        Text('密钥类型：${challenge.keyType}'),
        if (challenge.trustedFingerprint case final prior?)
          AckwrapField(label: '已信任指纹', child: SelectableText(prior)),
        AckwrapField(
          label: '收到的 SHA-256 指纹',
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
    title: '已信任的主机指纹',
    label: '移除信任',
    variant: AckwrapButtonVariant.danger,
    active: active,
    content: (_) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Text('「$hostName」 · ${hostKey.type}'),
        SelectableText(hostKey.fingerprint),
        const Text('移除后，下次连接需要再次确认主机指纹。'),
      ],
    ),
    submit: () async {
      await remove();
      return true;
    },
  );
}
