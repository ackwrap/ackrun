part of 'acktier_page.dart';

class _AckTierMembers extends StatelessWidget {
  const _AckTierMembers({
    required this.members,
    required this.busy,
    required this.onAdd,
    required this.onRemove,
  });

  final List<AckTierMember> members;
  final bool busy;
  final VoidCallback onAdd;
  final ValueChanged<AckTierMember> onRemove;

  @override
  Widget build(BuildContext context) {
    final compact = _ackTierCompact(context);
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                strings.ackTierDraftMembers,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              AckwrapActionButton(
                label: strings.ackTierAddMember,
                icon: Icons.person_add_alt_1_outlined,
                size: AckwrapButtonSize.toolbar,
                onPressed: busy ? null : onAdd,
              ),
            ],
          ),
          if (members.isEmpty)
            Text(strings.ackTierNoMembers)
          else
            AckwrapMobileTable(
              key: const ValueKey('acktier-members-mobile-table'),
              rowCount: members.length,
              rowIdentity: (row) => members[row].key,
              columns: [
                AckwrapMobileColumn(strings.ackTierDraftMembers),
                const AckwrapMobileColumn(
                  '',
                  width: 28,
                  cellAlignment: Alignment.center,
                  scaleWidth: false,
                  horizontalPadding: 0,
                ),
              ],
              cells: (context, row, scope) {
                final member = members[row];
                final subtitle = [
                  if (member.ipv4.isNotEmpty)
                    member.ipv4
                  else if (member.ipv6.isNotEmpty)
                    member.ipv6,
                  if (member.tags.isNotEmpty) member.tags.join(', '),
                ].join(' · ');
                return [
                  AckwrapMobileTitleCell(
                    title: _ackTierName(
                      member.name,
                      _ackTierShortKey(member.key),
                    ),
                    subtitle: subtitle.isEmpty
                        ? _ackTierShortKey(member.key)
                        : subtitle,
                  ),
                  AckwrapMobileChevron(
                    expanded: scope.expanded,
                    onTap: scope.toggleExpanded,
                    label: strings.details,
                  ),
                ];
              },
              expandedBuilder: (context, row) {
                final member = members[row];
                return AckwrapMobileDetailDrawer(
                  items: [
                    AckwrapMobileDetailItem(
                      strings.ackTierPublicKey,
                      SelectableText(
                        member.key,
                        style: const TextStyle(fontFamily: 'Consolas'),
                      ),
                      fullWidth: true,
                    ),
                    if (member.ipv4.isNotEmpty || member.ipv6.isNotEmpty)
                      AckwrapMobileDetailItem(
                        strings.address,
                        SelectableText(
                          [
                            member.ipv4,
                            member.ipv6,
                          ].where((ip) => ip.isNotEmpty).join(' · '),
                        ),
                        fullWidth: true,
                      ),
                    if (member.tags.isNotEmpty)
                      AckwrapMobileDetailItem(
                        strings.ackTierTags,
                        Text(member.tags.join(', ')),
                        fullWidth: true,
                      ),
                    if (member.routes.isNotEmpty)
                      AckwrapMobileDetailItem(
                        strings.ackTierAuthorizedRoutes,
                        Text(member.routes.join(', ')),
                        fullWidth: true,
                      ),
                  ],
                  actions: [
                    AckwrapActionButton(
                      label: strings.ackTierRemoveMember,
                      size: AckwrapButtonSize.row,
                      variant: AckwrapButtonVariant.danger,
                      onPressed: busy ? null : () => onRemove(member),
                    ),
                  ],
                );
              },
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        _AckTierItem(
          title: strings.ackTierDraftMembers,
          actions: [
            AckwrapActionButton(
              label: strings.ackTierAddMember,
              icon: Icons.person_add_alt_1_outlined,
              onPressed: busy ? null : onAdd,
            ),
          ],
        ),
        if (members.isEmpty) Text(strings.ackTierNoMembers),
        for (final member in members)
          _AckTierItem(
            title: _ackTierName(member.name, member.key),
            lines: [
              '${strings.ackTierPublicKey}: ${member.key}',
              if (member.ipv4.isNotEmpty || member.ipv6.isNotEmpty)
                [
                  member.ipv4,
                  member.ipv6,
                ].where((ip) => ip.isNotEmpty).join(' · '),
              if (member.tags.isNotEmpty)
                '${strings.ackTierTags}: ${member.tags.join(', ')}',
              if (member.routes.isNotEmpty)
                '${strings.ackTierAuthorizedRoutes}: ${member.routes.join(', ')}',
            ],
            actions: [
              AckwrapActionButton(
                label: strings.ackTierRemoveMember,
                onPressed: busy ? null : () => onRemove(member),
              ),
            ],
          ),
      ],
    );
  }
}

class _AckTierMemberEditor extends StatefulWidget {
  const _AckTierMemberEditor({
    required this.api,
    required this.draft,
    required this.active,
    required this.request,
  });

  final AckTierPolicyApi api;
  final AckTierDraftInfo draft;
  final bool Function() active;
  final AckTierJoinRequest? request;

  @override
  State<_AckTierMemberEditor> createState() => _AckTierMemberEditorState();
}

class _AckTierMemberEditorState extends State<_AckTierMemberEditor> {
  final _key = TextEditingController();
  final _name = TextEditingController();
  final _ipv4 = TextEditingController();
  final _ipv6 = TextEditingController();
  final _tags = TextEditingController();
  final _routes = TextEditingController();
  final _approved = <String>{};

  @override
  void dispose() {
    _key.dispose();
    _name.dispose();
    _ipv4.dispose();
    _ipv6.dispose();
    _tags.dispose();
    _routes.dispose();
    super.dispose();
  }

  Future<AckTierDraft> _submit() {
    final key = widget.request?.nodeKey ?? _key.text.trim();
    if (key.isEmpty) throw ApiException(strings.ackTierPublicKeyRequired);
    return widget.api.addMember(
      widget.draft,
      nodeKey: key,
      name: _name.text.trim(),
      ipv4: _ipv4.text.trim(),
      ipv6: _ipv6.text.trim(),
      tags: _words(_tags.text).toSet().toList(),
      routes: {..._approved, ..._words(_routes.text)}.toList(),
    );
  }

  static Iterable<String> _words(String value) =>
      value.split(RegExp(r'\s+')).where((item) => item.isNotEmpty);

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final routes = request?.routes.toSet() ?? const <String>{};
    return AdvancedEditDialog<AckTierDraft>(
      title: strings.ackTierAddMember,
      label: strings.add,
      active: widget.active,
      submit: _submit,
      content: (saving) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (request == null)
            advancedTextField(strings.ackTierPublicKey, _key, enabled: !saving)
          else
            SelectableText('${strings.ackTierPublicKey}: ${request.nodeKey}'),
          Text(strings.ackTierVerifyPublicKey),
          advancedTextField(
            strings.name,
            _name,
            enabled: !saving,
            hint: strings.ackTierAssignedAutomatically,
          ),
          advancedTextField(
            strings.ackTierVirtualIpv4,
            _ipv4,
            enabled: !saving,
            hint: strings.ackTierAssignedAutomatically,
          ),
          advancedTextField(
            strings.ackTierVirtualIpv6,
            _ipv6,
            enabled: !saving,
            hint: strings.ackTierAssignedAutomatically,
          ),
          advancedTextField(
            strings.ackTierTags,
            _tags,
            enabled: !saving,
            hint: 'tag:server tag:ops',
          ),
          if (routes.isNotEmpty) ...[
            Text(strings.ackTierApproveRoutes),
            for (final route in routes)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(route),
                value: _approved.contains(route),
                onChanged: saving
                    ? null
                    : (checked) => setState(() {
                        if (checked == true) {
                          _approved.add(route);
                        } else {
                          _approved.remove(route);
                        }
                      }),
              ),
          ],
          advancedTextField(
            strings.ackTierAdditionalRoutes,
            _routes,
            enabled: !saving,
            lines: 2,
            hint: strings.ackTierOneRoutePerLine,
          ),
        ],
      ),
    );
  }
}
