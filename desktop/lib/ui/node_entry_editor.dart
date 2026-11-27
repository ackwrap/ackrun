part of 'node_entries_page.dart';

class _NodeEntryEditor extends StatefulWidget {
  const _NodeEntryEditor({
    required this.api,
    required this.library,
    required this.dialogs,
    required this.active,
    required this.entry,
  });

  final NodeEntriesApi api;
  final LibraryOptionsApi library;
  final SourceDialogScope dialogs;
  final bool Function() active;
  final NodeEntry? entry;

  @override
  State<_NodeEntryEditor> createState() => _NodeEntryEditorState();
}

class _NodeEntryEditorState extends State<_NodeEntryEditor> {
  late final _name = TextEditingController(text: widget.entry?.name);
  late final _listen = TextEditingController(
    text: widget.entry?.listen ?? '127.0.0.1',
  );
  late final _port = TextEditingController(
    text: '${widget.entry?.port ?? 18081}',
  );
  late final _username = TextEditingController(text: widget.entry?.username);
  final _password = TextEditingController();
  late NodeEntryTarget? _target = widget.entry?.target;
  late bool _targetAvailable = widget.entry?.targetAvailable ?? false;
  late bool _enabled = widget.entry?.enabled ?? true;
  bool _clearPassword = false;

  @override
  void dispose() {
    for (final controller in [_name, _listen, _port, _username, _password]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _pick() async {
    final target = await widget.dialogs.show<NodeEntryTarget>(
      context,
      (_) => _NodeEntryPicker(library: widget.library),
      nested: true,
    );
    if (mounted && target != null) {
      setState(() {
        _target = target;
        _targetAvailable = true;
      });
    }
  }

  Future<NodeEntry> _save() async {
    final target = _target;
    final name = _name.text.trim();
    if (name.isEmpty || name.runes.length > 100 || target == null) {
      throw const ApiException('请填写不超过 100 字的名称并选择目标节点。');
    }
    if (_enabled && !_targetAvailable) {
      throw const ApiException('目标节点不可用，请更换目标或停用此入口。');
    }
    final listen = _listen.text.trim();
    final address = InternetAddress.tryParse(listen);
    final port = int.tryParse(_port.text.trim());
    if (address == null || port == null || port < 1 || port > 65535) {
      throw const ApiException('请输入有效的 IPv4 或 IPv6 地址和 1–65535 之间的端口。');
    }
    final username = _clearPassword ? '' : _username.text.trim();
    final password = _clearPassword ? '' : _password.text;
    final hasPassword =
        !_clearPassword &&
        (password.isNotEmpty || widget.entry?.hasPassword == true);
    if (username.isNotEmpty != hasPassword ||
        (!address.isLoopback && !hasPassword)) {
      throw const ApiException('用户名和密码需同时设置；非环回监听必须启用认证。');
    }
    if (username.runes.length > 64 ||
        password.runes.length > 128 ||
        (password.isNotEmpty && password.trim().isEmpty) ||
        RegExp(r'[\r\n\x00]').hasMatch('$username$password')) {
      throw const ApiException('用户名和密码必须为有效的单行文本。');
    }
    return widget.api.save(
      id: widget.entry?.id,
      name: name,
      target: target,
      listen: listen,
      port: port,
      username: username,
      password: password,
      clearPassword: _clearPassword,
      enabled: _enabled,
    );
  }

  @override
  Widget build(BuildContext context) => AdvancedEditDialog<NodeEntry>(
    title: widget.entry == null ? '添加节点入口' : '编辑节点入口',
    submit: _save,
    active: widget.active,
    content: (saving) => Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        advancedTextField('入口名称', _name, enabled: !saving),
        AckwrapField(
          label: '目标节点',
          child: AckwrapActionButton(
            label: switch (_target) {
              final target? =>
                '${target.name} · ${target.source}${_targetAvailable ? '' : '（不可用）'}',
              null => '选择目标节点',
            },
            icon: Icons.search_rounded,
            onPressed: saving ? null : _pick,
          ),
        ),
        advancedTextField('监听地址', _listen, enabled: !saving),
        advancedTextField(
          'Mixed 端口',
          _port,
          enabled: !saving,
          keyboardType: TextInputType.number,
        ),
        advancedTextField(
          '入口用户名',
          _username,
          enabled: !saving && !_clearPassword,
        ),
        advancedTextField(
          '入口密码',
          _password,
          enabled: !saving && !_clearPassword,
          secret: true,
          hint: widget.entry?.hasPassword == true ? '留空保留原密码' : null,
        ),
        if (widget.entry?.hasPassword == true)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('清除现有认证'),
            value: _clearPassword,
            onChanged: saving
                ? null
                : (value) => setState(() => _clearPassword = value!),
          ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('启用此节点入口'),
          value: _enabled,
          onChanged: saving
              ? null
              : (value) => setState(() => _enabled = value!),
        ),
        const Text('保存后由本机后端应用；核心已运行时，端口可能立即开始监听。'),
      ],
    ),
  );
}

class _NodeEntryPicker extends StatefulWidget {
  const _NodeEntryPicker({required this.library});

  final LibraryOptionsApi library;

  @override
  State<_NodeEntryPicker> createState() => _NodeEntryPickerState();
}

class _NodeEntryPickerState extends State<_NodeEntryPicker> {
  static const _pageSize = 25;
  final _search = TextEditingController();
  String _keyword = '';
  int _offset = 0;
  late var _result = _page();

  Future<DesktopNodePage> _page() => widget.library.listNodes(
    keyword: _keyword,
    enabled: true,
    offset: _offset,
    limit: _pageSize,
  );

  void _find() => setState(() {
    _keyword = _search.text.trim();
    _offset = 0;
    _result = _page();
  });

  void _turn(int offset) => setState(() {
    _offset = offset;
    _result = _page();
  });

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    title: const Text('选择目标节点'),
    content: Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('advanced-node-search'),
          controller: _search,
          autofocus: true,
          onSubmitted: (_) => _find(),
          decoration: InputDecoration(
            labelText: '搜索节点名称',
            suffixIcon: IconButton(
              tooltip: '搜索',
              icon: const Icon(Icons.search_rounded),
              onPressed: _find,
            ),
          ),
        ),
        FutureBuilder(
          future: _result,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const AckwrapEmptyState(message: '正在读取节点…', loading: true);
            }
            if (snapshot.hasError) {
              return AckwrapNotice(
                message: '节点读取失败：${advancedToolError(snapshot.error)}',
                isError: true,
              );
            }
            final data = snapshot.requireData;
            final choices = data.items
                .whereType<LibraryNode>()
                .where((item) => item.enabled && item.subscriptionId != null)
                .toList(growable: false);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                if (choices.isEmpty)
                  const AckwrapEmptyState(message: '没有匹配的已启用节点。')
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: ListView.builder(
                      primary: false,
                      shrinkWrap: true,
                      itemCount: choices.length,
                      itemBuilder: (context, index) {
                        final node = choices[index];
                        final name = sourceLabel(node.name, '未命名节点');
                        final source = sourceLabel(
                          node.source,
                          '订阅 #${node.subscriptionId}',
                        );
                        return ListTile(
                          dense: true,
                          title: AckwrapFlagText(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '$source · ${node.protocol}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => Navigator.pop<NodeEntryTarget>(context, (
                            subscriptionId: node.subscriptionId!,
                            uid: node.uid,
                            name: name,
                            protocol: node.protocol,
                            source: source,
                          )),
                        );
                      },
                    ),
                  ),
                if (_offset > 0 || data.total > _pageSize)
                  AckwrapPagination(
                    offset: _offset,
                    pageSize: _pageSize,
                    total: data.total,
                    onOffsetChanged: _turn,
                    onPageSizeChanged: null,
                    pageSizes: const [_pageSize],
                  ),
              ],
            );
          },
        ),
      ],
    ),
    actions: [
      AckwrapActionButton(label: '取消', onPressed: () => Navigator.pop(context)),
    ],
  );
}
