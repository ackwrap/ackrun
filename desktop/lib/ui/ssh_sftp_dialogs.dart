part of 'ssh_sftp_pane.dart';

class _SftpNameDialog extends StatefulWidget {
  const _SftpNameDialog({
    required this.title,
    required this.initial,
    required this.active,
    required this.apply,
  });

  final String title, initial;
  final bool Function() active;
  final Future<void> Function(String) apply;

  @override
  State<_SftpNameDialog> createState() => _SftpNameDialogState();
}

class _SftpNameDialogState extends State<_SftpNameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    title: widget.title,
    size: AckwrapDialogSize.small,
    active: widget.active,
    content: (saving) => advancedTextField(
      strings.name,
      _name,
      key: const ValueKey('ssh-sftp-item-name'),
      enabled: !saving,
    ),
    submit: () async {
      final name = _name.text.trim();
      if (!validSftpName(name) || name.contains(r'\')) {
        throw ApiException(strings.enterNameOfIndividualFileOr);
      }
      await widget.apply(name);
      return true;
    },
  );
}

class _SftpTextDialog extends StatefulWidget {
  const _SftpTextDialog({
    required this.name,
    required this.original,
    required this.active,
    required this.save,
  });

  final String name, original;
  final bool Function() active;
  final Future<SshSftpText> Function(String) save;

  @override
  State<_SftpTextDialog> createState() => _SftpTextDialogState();
}

class _SftpTextDialogState extends State<_SftpTextDialog> {
  late final _text = TextEditingController(text: widget.original);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<bool>(
    title: strings.edit2(widget.name.toString()),
    size: AckwrapDialogSize.large,
    active: widget.active,
    content: (saving) => AckwrapField(
      label: strings.remoteText,
      child: TextField(
        key: const ValueKey('ssh-sftp-text'),
        controller: _text,
        readOnly: saving,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        minLines: 6,
        maxLines: 16,
        style: const TextStyle(fontFamily: 'Consolas'),
      ),
    ),
    submit: () async {
      if (_text.text == widget.original) return false;
      await widget.save(_text.text);
      return true;
    },
  );
}
