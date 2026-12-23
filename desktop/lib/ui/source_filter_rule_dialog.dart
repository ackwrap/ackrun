import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../source_filter_rules_api.dart';
import 'source_widgets.dart';
import '../l10n/desktop_language.dart';

typedef SourceFilterDraft = ({
  String name,
  SourceFilterTarget target,
  String? pattern,
  bool enabled,
});

class SourceFilterRuleDialog extends StatefulWidget {
  const SourceFilterRuleDialog({super.key, this.rule, required this.onSave});

  final SourceFilterRule? rule;
  final Future<void> Function(SourceFilterDraft) onSave;

  @override
  State<SourceFilterRuleDialog> createState() => _SourceFilterRuleDialogState();
}

class _SourceFilterRuleDialogState extends State<SourceFilterRuleDialog> {
  final _form = GlobalKey<FormState>();
  final _pattern = TextEditingController();
  late final _name = TextEditingController(
    text: sourceLabel(widget.rule?.name ?? '', ''),
  );
  late var _target = widget.rule?.target ?? SourceFilterTarget.name;
  late var _enabled = widget.rule?.enabled ?? true;
  bool _saving = false;
  bool _failed = false;

  bool get _preservePattern => widget.rule?.target == _target;

  @override
  void dispose() {
    _name.dispose();
    _pattern.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    final pattern = _pattern.text.trim();
    try {
      await widget.onSave((
        name: _name.text.trim(),
        target: _target,
        pattern: pattern.isEmpty ? null : pattern,
        enabled: _enabled,
      ));
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AckwrapDialog(
      title: Text(
        widget.rule == null ? strings.addFilterRule : strings.editFilterRule,
      ),
      closable: !_saving,
      focusClose: true,
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            AckwrapField(
              label: strings.ruleName,
              child: TextFormField(
                key: const ValueKey('source-filter-name'),
                controller: _name,
                enabled: !_saving,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(hintText: strings.ruleName),
                validator: (value) => (value?.trim().isEmpty ?? true)
                    ? strings.enterNameOfRule
                    : null,
              ),
            ),
            AckwrapSelect<SourceFilterTarget>(
              label: strings.targetField,
              fieldKey: const ValueKey('source-filter-target'),
              value: _target,
              items: [
                for (final field in SourceFilterTarget.values)
                  DropdownMenuItem(value: field, child: Text(field.label)),
              ],
              onChanged: _saving
                  ? null
                  : (target) => setState(() => _target = target ?? _target),
            ),
            AckwrapField(
              label: strings.regularExpression,
              child: TextFormField(
                key: const ValueKey('source-filter-pattern'),
                controller: _pattern,
                enabled: !_saving,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  hintText: _preservePattern
                      ? strings.hidedLeaveEmptyToKeepOriginal
                      : strings.goRegularExpression,
                ),
                validator: (value) =>
                    !_preservePattern && (value?.trim().isEmpty ?? true)
                    ? strings.enterRegularExpression
                    : null,
              ),
            ),
            AckwrapCheckbox(
              label: strings.enable,
              value: _enabled,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _enabled = value),
            ),
            if (_failed)
              AckwrapNotice(
                message: strings.couldNotSaveFilterRuleCheck,
                isError: true,
              ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        OutlinedButton(
          onPressed: _saving ? null : _save,
          child: Text(
            _saving
                ? strings.saving3
                : widget.rule == null
                ? strings.importRule
                : strings.save,
          ),
        ),
      ],
    ),
  );
}
