part of 'routing_page.dart';

enum _EmojiGroup {
  common,
  network,
  recreation,
  security,
  region,
  symbol,
  more;

  String get label => switch (this) {
    common => strings.common,
    network => strings.network,
    recreation => strings.recreation,
    security => strings.security,
    region => strings.region,
    symbol => strings.symbol,
    more => strings.more,
  };
}

// Keep the same categories and familiar choices as the WebUI picker.
const _emojiLists = {
  _EmojiGroup.common:
      '🌐 🤖 🎬 📺 🎮 💬 🛡️ 🚫 🇨🇳 ✈️ ⚡ 🚀 ✨ 🔎 🧠 ☁️ 🔗 📡 🛰️ 🛜 🧭 🔒 🔑 📍 🎯 🌍 🧩 🛠️',
  _EmojiGroup.network:
      '🌐 🛜 📡 🛰️ ☁️ 🔗 🧭 🧬 🧠 🤖 💬 📨 📧 🔎 💻 📱 🖥️ ⌨️ 🖱️ 🧰 🧪 📦 📁 🗂️ 📶 🔌 🕸️ 🗺️ '
      '💾 💿 🔋 🪫 📲 ☎️ 🖨️ 💡 🔧 🔩 🛠️ 🧑‍💻 👾',
  _EmojiGroup.recreation:
      '🎬 📺 🎵 🎧 🎤 🎮 🕹️ 📹 📷 🎞️ 🎥 🍿 🎭 🎨 📚 📰 🏀 ⚽ 🏈 🎾 🎲 🧩 🎸 🎹 🥁 🎻 🎷 🎺 '
      '📻 🎙️ 🎼 🎟️ 🎫 🎪 🖼️ 🎁 🏆 🥇 🏅 🏓 🏸 🏐 ⚾ 🥊 ⛳ 🎳 🛹 🎿 🏂 🪁',
  _EmojiGroup.security:
      '🛡️ 🚫 🔒 🔓 🔐 🔑 🧱 ⚠️ ✅ ❌ ⛔ 🧯 🚨 👁️ 🕵️ 🧹 🗑️ 📛 🔞 ☢️ ☣️ 🧿 ⚔️ 🗝️ 🔏 📜 🧾 '
      '📝 🛑 🚧 🆘 ‼️ ❗ ❓ 👮 🦺 🩹 💊 🏥',
  _EmojiGroup.region:
      '🇨🇳 🇭🇰 🇲🇴 🇹🇼 🇯🇵 🇰🇷 🇸🇬 🇺🇸 🇬🇧 🇩🇪 🇫🇷 🇳🇱 🇨🇦 🇦🇺 🇮🇳 🇷🇺 🇧🇷 🇪🇺 🇹🇭 🇻🇳 🇲🇾 🇵🇭 '
      '🇮🇩 🇹🇷 🇵🇱 🇮🇹 🇪🇸 🇵🇹 🇨🇭 🇸🇪 🇳🇴 🇫🇮 🇩🇰 🇳🇿 🇲🇽 🇦🇷 🇨🇱 🇵🇪 🇨🇴 🇪🇬 🇿🇦 🇦🇪 🇮🇱 🇺🇳',
  _EmojiGroup.symbol:
      '⭐ 🌟 ✨ 🔥 ⚡ 💎 🎯 📌 📍 🔴 🟠 🟡 🟢 🔵 🟣 ⚫ ⚪ 🟤 🔺 🔻 🔸 🔹 🔶 🔷 ⬆️ ⬇️ ⬅️ ➡️ '
      '↗️ ↘️ ↙️ ↖️ 💠 🔘 ⭕ ❌ ✔️ ➕ ➖ ✖️ ➗ ♻️ ♾️ ©️ ®️ ™️',
  _EmojiGroup.more:
      '😀 😄 😁 😎 🤔 😺 🐶 🐱 🦊 🐼 🐳 🦄 🌈 ☀️ 🌙 ⭐ 🌍 🏠 🏢 🚗 🚄 ✈️ 🚢 ⏱️ 📅 💰 💡 🔧 🧲 🪄 '
      '😊 😂 🤣 😍 🤩 🥳 😴 😇 🤝 👍 👎 👏 🙏 💪 👀 🫡 🐭 🐹 🐰 🐻 🐨 🐯 🦁 🐸 🐵 🦉 🦋 🐝 🌸 🌺 🌻 '
      '🌲 🍀 🍎 🍔 🍕 🍜 ☕ 🍺 🎉 🎊 🛒 🎒 🧳 📬 📮 ⏰ 🔔 💬 ❤️ 💔 💯',
};
final _ruleEmojiGroups = {
  for (final item in _emojiLists.entries) item.key: item.value.split(' '),
};
final _ruleEmojis = _ruleEmojiGroups.values.expand((group) => group).toSet();
final _emojiCharacter = RegExp(
  r'[\u{1f000}-\u{1faff}\u2300-\u27ff\u2b00-\u2bff\u20e3]',
  unicode: true,
);

bool _isRuleEmoji(String value) =>
    value.isNotEmpty &&
    value.length <= 48 &&
    value.characters.length == 1 &&
    !hasLibraryControlCharacters(value) &&
    (_ruleEmojis.contains(value) || _emojiCharacter.hasMatch(value));

class _RuleEmojiPicker extends StatefulWidget {
  const _RuleEmojiPicker({required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String>? onChanged;

  @override
  State<_RuleEmojiPicker> createState() => _RuleEmojiPickerState();
}

class _RuleEmojiPickerState extends State<_RuleEmojiPicker> {
  final _menu = MenuController();
  final _trigger = FocusNode(debugLabel: strings.selectNameIcon);

  @override
  void dispose() {
    _trigger.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final size = MediaQuery.sizeOf(context);
    final width = (size.width - 32).clamp(0.0, 460.0);
    return MenuAnchor(
      controller: _menu,
      childFocusNode: _trigger,
      alignmentOffset: const Offset(0, 6),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomStart,
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        backgroundColor: WidgetStatePropertyAll(t.elevated),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(t.radiusLarge),
            side: BorderSide(color: t.border),
          ),
        ),
      ),
      menuChildren: [
        SizedBox(
          width: width,
          child: _RuleEmojiPanel(
            width: width,
            value: widget.value,
            choose: (value) {
              _menu.close();
              _trigger.requestFocus();
              widget.onChanged?.call(value);
            },
          ),
        ),
      ],
      builder: (_, controller, _) => Tooltip(
        message: strings.selectNameIcon,
        child: Semantics(
          expanded: controller.isOpen,
          child: OutlinedButton(
            focusNode: _trigger,
            onPressed: widget.onChanged == null
                ? null
                : () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
            style: ackwrapButtonStyle(context).copyWith(
              minimumSize: WidgetStatePropertyAll(Size(48, t.fieldHeight)),
              padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(t.radiusMedium),
                ),
              ),
            ),
            child: AckwrapFlagText(
              widget.value.isEmpty ? strings.none : widget.value,
            ),
          ),
        ),
      ),
    );
  }
}

class _RuleEmojiPanel extends StatefulWidget {
  const _RuleEmojiPanel({
    required this.width,
    required this.value,
    required this.choose,
  });

  final double width;
  final String value;
  final ValueChanged<String> choose;

  @override
  State<_RuleEmojiPanel> createState() => _RuleEmojiPanelState();
}

class _RuleEmojiPanelState extends State<_RuleEmojiPanel> {
  final _query = TextEditingController();
  var _group = _ruleEmojiGroups.keys.first;
  var _custom = '';

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final query = _query.text.trim();
    final rows = query.isEmpty
        ? _ruleEmojiGroups[_group]!
        : _ruleEmojis.where((emoji) {
            final code = AckwrapCountryFlag.codeForEmoji(emoji);
            return emoji.contains(query) || code == query.toUpperCase();
          }).toList();
    final customValid = _isRuleEmoji(_custom);
    final columns = ((widget.width - 26) / 52).floor().clamp(1, 8);
    final gridHeight = ((rows.length + columns - 1) ~/ columns) * 44.0 - 6;
    final maxGridHeight = (MediaQuery.sizeOf(context).height * .34).clamp(
      38.0,
      230.0,
    );
    return Padding(
      key: const ValueKey('routing-emoji-panel'),
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(strings.selectEmoji, style: theme.textTheme.titleSmall),
              AckwrapActionButton(
                label: strings.clear3,
                size: AckwrapButtonSize.small,
                onPressed: () => widget.choose(''),
              ),
            ],
          ),
          TextField(
            key: const ValueKey('routing-emoji-search'),
            controller: _query,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (query.isNotEmpty && rows.length == 1) {
                widget.choose(rows.single);
              }
            },
            decoration: InputDecoration(hintText: strings.searchOrPasteEmojiEG),
          ),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final group in _ruleEmojiGroups.keys)
                AckwrapChoice(
                  label: group.label,
                  minimumHeight: 26,
                  selected: query.isEmpty && _group == group,
                  onPressed: () => setState(() {
                    _query.clear();
                    _group = group;
                  }),
                ),
            ],
          ),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                strings.noEmojiMatchesCanBeEntered,
                textAlign: TextAlign.center,
                style: TextStyle(color: t.tertiary),
              ),
            )
          else
            // MenuAnchor measures its children before placement. A fixed grid
            // height keeps intrinsic sizing away from the lazy viewport.
            SizedBox(
              height: gridHeight.clamp(38.0, maxGridHeight),
              child: GridView.builder(
                key: ValueKey((_group, query)),
                primary: false,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisExtent: 38,
                  crossAxisSpacing: 6,
                  mainAxisSpacing: 6,
                ),
                itemCount: rows.length,
                itemBuilder: (_, index) {
                  final emoji = rows[index];
                  return Tooltip(
                    message: AckwrapCountryFlag.codeForEmoji(emoji) ?? emoji,
                    child: OutlinedButton(
                      key: ValueKey('routing-emoji:$emoji'),
                      onPressed: () => widget.choose(emoji),
                      style: ackwrapButtonStyle(context).copyWith(
                        minimumSize: const WidgetStatePropertyAll(Size.zero),
                        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                        side: emoji == widget.value
                            ? WidgetStatePropertyAll(
                                BorderSide(color: t.accent),
                              )
                            : null,
                      ),
                      child: AckwrapFlagText(
                        emoji,
                        style: const TextStyle(fontSize: 19),
                        flagSize: 20,
                      ),
                    ),
                  );
                },
              ),
            ),
          Row(
            spacing: 8,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('routing-emoji-custom'),
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  onChanged: (value) => setState(() => _custom = value.trim()),
                  onSubmitted: (_) {
                    if (customValid) widget.choose(_custom);
                  },
                  decoration: InputDecoration(
                    hintText: strings.customEmoji,
                    errorText: _custom.isNotEmpty && !customValid
                        ? strings.enterEmoji
                        : null,
                  ),
                ),
              ),
              AckwrapActionButton(
                label: strings.use,
                onPressed: customValid ? () => widget.choose(_custom) : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
