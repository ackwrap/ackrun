part of 'ai_workbench_page.dart';

class _ResourceEditor extends StatefulWidget {
  const _ResourceEditor({
    required this.resource,
    required this.previous,
    required this.imported,
    required this.save,
  });
  final _Row resource;
  final Map? previous;
  final bool imported;
  final Future<void> Function(_Row draft) save;
  @override
  State<_ResourceEditor> createState() => _ResourceEditorState();
}

class _ResourceEditorState extends State<_ResourceEditor> {
  late String kind = widget.resource['kind'];
  late String transport = widget.resource['transport'] ?? 'http';
  bool get editing => (widget.resource['id'] ?? '') != '';
  bool get assigned => _rows(widget.resource['bindings']).isNotEmpty;
  bool busy = false;
  String? error;
  final fields = {
    for (final k in [
      'name',
      'description',
      'body',
      'model',
      'tools',
      'paths',
      'command',
      'args',
      'url',
    ])
      k: TextEditingController(),
  };

  @override
  void initState() {
    super.initState();
    fields['name']!.text = widget.resource['name'] ?? '';
    load(widget.resource);
  }

  void load(Map data) {
    for (final e in fields.entries) {
      if (e.key == 'name') continue;
      final v = data[e.key];
      e.value.text = v is List ? v.join('\n') : v as String? ?? '';
    }
    transport = data['transport'] ?? 'http';
    error = null;
  }

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (busy) return;
    String value(String key) => fields[key]!.text.trim();
    List<String> lines(String key) =>
        value(key)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
    final name = value('name');
    if (!RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$').hasMatch(name) ||
        name.length > 64 ||
        (kind == 'mcp'
            ? value(transport == 'stdio' ? 'command' : 'url').isEmpty
            : value('body').isEmpty) ||
        (kind == 'skill' || kind == 'agent') && value('description').isEmpty) {
      setState(() => error = strings.aiResourceInvalid);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.save({
        if (editing) ..._resourceRef(widget.resource),
        'kind': kind,
        'name': name,
        if (kind == 'mcp') ...{
          'transport': transport,
          if (transport == 'stdio') ...{
            'command': value('command'),
            'args': lines('args'),
          } else
            'url': value('url'),
        } else
          'body': fields['body']!.text,
        if (kind == 'skill' || kind == 'agent')
          'description': value('description'),
        if (kind == 'agent') ...{
          'tools': lines('tools'),
          'model': value('model'),
        },
        if (kind == 'rule') 'paths': lines('paths'),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = _resourceMessage(e);
        });
      }
    }
  }

  Widget field(String key, String label, {int rows = 1, bool locked = false}) =>
      TextField(
        key: ValueKey('ai-resource-field-$key'),
        controller: fields[key],
        readOnly: busy || locked,
        minLines: rows,
        maxLines: rows == 1 ? 1 : rows + 5,
        decoration: InputDecoration(
          label: Text(label, maxLines: 2),
          alignLabelWithHint: true,
        ),
      );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      title: Text(editing ? strings.aiEdit : strings.aiResourceAdd),
      scrollable: true,
      content: SizedBox(
        width: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            if (widget.imported)
              AckwrapNotice(message: strings.aiResourceImportHint),
            if (editing || widget.imported)
              Text(_resourceKinds[kind]!)
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in _resourceKinds.entries)
                    ChoiceChip(
                      key: ValueKey('ai-resource-kind-${e.key}'),
                      label: Text(e.value),
                      selected: e.key == kind,
                      onSelected: busy
                          ? null
                          : (_) => setState(() {
                              kind = e.key;
                              error = null;
                            }),
                    ),
                ],
              ),
            field('name', strings.aiName, locked: assigned),
            Text(
              strings.aiResourceName,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (widget.previous != null)
              TextButton(
                key: const ValueKey('ai-resource-previous'),
                onPressed: busy
                    ? null
                    : () => setState(() => load(widget.previous!)),
                child: Text(strings.aiResourcePrevious),
              ),
            if (kind == 'mcp') ...[
              Text(strings.aiResourceMcpHint),
              DropdownButtonFormField<String>(
                key: ValueKey('ai-resource-transport-$transport'),
                initialValue: transport,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: strings.aiResourceTransport,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'http',
                    child: Text('Streamable HTTP'),
                  ),
                  DropdownMenuItem(value: 'sse', child: Text('SSE')),
                  DropdownMenuItem(value: 'stdio', child: Text('stdio')),
                ],
                onChanged: busy
                    ? null
                    : (v) => setState(() => transport = v ?? 'http'),
              ),
              if (transport == 'stdio') ...[
                field('command', strings.aiResourceCommand),
                field('args', strings.aiResourceArguments, rows: 3),
              ] else
                field('url', strings.aiResourceUrl),
            ] else ...[
              if (kind == 'skill' || kind == 'agent')
                field('description', strings.aiResourceDescription),
              if (kind == 'rule')
                field('paths', strings.aiResourcePaths, rows: 2),
              if (kind == 'agent') ...[
                Text(strings.aiResourceToolHint),
                field('model', strings.aiResourceModel),
                field('tools', strings.aiResourceTools, rows: 2),
              ],
              field('body', strings.aiResourceBody, rows: 6),
            ],
            if (error != null) AckwrapNotice(message: error!, isError: true),
            if (busy) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context, false),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('ai-resource-save'),
          onPressed: busy ? null : save,
          child: Text(strings.aiSave),
        ),
      ],
    ),
  );
}
