import 'dart:async';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../management_api.dart';
import 'source_widgets.dart';
import '../l10n/desktop_language.dart';

class SourceImportDialog extends StatefulWidget {
  const SourceImportDialog({
    super.key,
    required this.api,
    required this.canUse,
  });

  final LibraryApi api;
  final bool Function() canUse;

  @override
  State<SourceImportDialog> createState() => _SourceImportDialogState();
}

class _SourceImportDialogState extends State<SourceImportDialog> {
  static const _previewDelay = Duration(milliseconds: 700);
  final _input = TextEditingController();
  // A separate empty controller ensures hiding never carries the raw text
  // into TextField's fallback controller or accessibility value.
  final _maskedInput = TextEditingController();
  final _inputFocus = FocusNode();
  Timer? _debounce;
  int _revision = 0;
  NodeImportPreview? _preview;
  String? _previewError, _actionError;
  bool _pasting = false, _previewing = false, _importing = false;
  bool _showOriginal = false;

  bool get _hasContent => _input.text.trim().isNotEmpty;
  bool get _current =>
      mounted && widget.canUse() && ModalRoute.of(context)?.isCurrent == true;

  @override
  void dispose() {
    _debounce?.cancel();
    _inputFocus.dispose();
    _maskedInput.dispose();
    _input.dispose();
    super.dispose();
  }

  void _draftChanged() {
    _debounce?.cancel();
    _revision++;
    setState(() {
      _preview = null;
      _previewing = false;
      _previewError = null;
      _actionError = null;
    });
    if (_hasContent) _debounce = Timer(_previewDelay, _requestPreview);
  }

  void _clear() {
    if (!_current || _importing) return;
    _input.clear();
    _showOriginal = false;
    _draftChanged();
  }

  Future<void> _paste() async {
    if (!_current || _pasting || _importing) return;
    final revision = _revision;
    setState(() {
      _pasting = true;
      _actionError = null;
    });
    try {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!_current || revision != _revision) return;
      if (text == null || text.trim().isEmpty) {
        setState(() => _actionError = strings.clipboardDoesNotHavePastableText);
        return;
      }
      _input.text = text;
      _draftChanged();
    } catch (_) {
      if (_current && revision == _revision) {
        setState(() => _actionError = strings.readClipboardFailed);
      }
    } finally {
      if (_current) setState(() => _pasting = false);
    }
  }

  Future<void> _requestPreview() async {
    if (!_current || _importing || _previewing || !_hasContent) return;
    _debounce?.cancel();
    final revision = _revision;
    setState(() {
      _previewing = true;
      _preview = null;
      _previewError = null;
      _actionError = null;
    });
    try {
      final preview = await widget.api.previewNodeImport(_input.text);
      if (!_current || revision != _revision) return;
      setState(() {
        _preview = preview;
        _previewing = false;
      });
    } catch (_) {
      if (!_current || revision != _revision) return;
      setState(() {
        _previewError = strings.canNotParseCheckPastingAnd;
        _previewing = false;
      });
    }
  }

  Future<void> _import() async {
    if (!_current || _importing || _pasting || (_preview?.count ?? 0) == 0) {
      return;
    }
    final content = _input.text;
    final navigator = Navigator.of(context);
    _inputFocus.unfocus();
    setState(() {
      _importing = true;
      _showOriginal = false;
      _actionError = null;
    });
    try {
      final result = await widget.api.importNodes(content);
      if (!_current) return;
      _input.clear();
      navigator.pop(result);
    } catch (_) {
      if (!_current) return;
      setState(() {
        _importing = false;
        _actionError = strings.couldNotConfirmImportResultsRetry;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_importing,
      child: CallbackShortcuts(
        bindings: {
          if (!_showOriginal) ...{
            const SingleActivator(LogicalKeyboardKey.keyV, control: true):
                _paste,
            const SingleActivator(LogicalKeyboardKey.insert, shift: true):
                _paste,
          },
        },
        child: AckwrapDialog(
          title: Text(strings.importLocalSubscription),
          size: AckwrapDialogSize.wide,
          panelKey: const ValueKey('local-import-panel'),
          closable: !_importing,
          focusClose: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Text(
                strings.supportsUriListClashYamlAnd,
                style: theme.textTheme.bodySmall?.copyWith(color: t.secondary),
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    AckwrapActionButton(
                      key: const ValueKey('local-import-clear'),
                      label: strings.clear2,
                      icon: Icons.delete_outline_rounded,
                      onPressed: !_importing && _hasContent ? _clear : null,
                    ),
                    AckwrapActionButton(
                      key: const ValueKey('local-import-preview-action'),
                      label: _previewing
                          ? strings.previewing
                          : strings.nodePreview,
                      icon: Icons.data_object_rounded,
                      onPressed: !_importing && !_previewing && _hasContent
                          ? _requestPreview
                          : null,
                    ),
                    AckwrapActionButton(
                      key: const ValueKey('local-import-submit'),
                      label: _importing
                          ? strings.importing
                          : strings.importNodes,
                      icon: Icons.upload_outlined,
                      onPressed:
                          !_importing && !_pasting && (_preview?.count ?? 0) > 0
                          ? _import
                          : null,
                    ),
                  ],
                ),
              ),
              LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 675;
                  final input = _contentPane(wide ? 300 : 180);
                  final preview = _previewPane(context, wide ? 300 : 190);
                  return wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 16,
                          children: [
                            Expanded(flex: 3, child: input),
                            Expanded(flex: 2, child: preview),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 12,
                          children: [input, preview],
                        );
                },
              ),
              if (_actionError case final message?)
                AckwrapNotice(message: message, isError: true),
            ],
          ),
          actions: [
            AckwrapActionButton(
              key: const ValueKey('local-import-close'),
              label: strings.close,
              onPressed: _importing ? null : () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _contentPane(double height) => SizedBox(
    key: const ValueKey('local-import-content'),
    height: height,
    child: Stack(
      children: [
        Positioned.fill(
          child: Semantics(
            label: strings.localSubscription,
            child: TextField(
              key: const ValueKey('local-import-input'),
              focusNode: _inputFocus,
              controller: _showOriginal ? _input : _maskedInput,
              readOnly: !_showOriginal || _importing,
              enabled: !_importing,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: const TextStyle(fontFamily: 'monospace'),
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              enableInteractiveSelection: _showOriginal,
              onChanged: (_) => _draftChanged(),
              decoration: InputDecoration(
                hintText: _hasContent && !_showOriginal
                    ? strings.pasteContentsOriginalsHidden
                    : strings.pasteUriClashYamlSingBox,
                contentPadding: const EdgeInsets.fromLTRB(12, 10, 12, 52),
              ),
            ),
          ),
        ),
        PositionedDirectional(
          start: 8,
          end: 8,
          bottom: 8,
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 6,
            children: [
              AckwrapActionButton(
                key: const ValueKey('local-import-paste'),
                label: strings.paste,
                icon: Icons.content_paste_outlined,
                onPressed: _pasting || _importing ? null : _paste,
              ),
              AckwrapActionButton(
                label: _showOriginal
                    ? strings.hideOriginal
                    : strings.editOriginal,
                onPressed: _importing
                    ? null
                    : () {
                        setState(() => _showOriginal = !_showOriginal);
                        if (_showOriginal) _inputFocus.requestFocus();
                      },
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _previewPane(BuildContext context, double height) {
    final t = AckwrapTokens.of(context);
    final preview = _preview;
    final style = Theme.of(context).textTheme.bodySmall;
    return Container(
      key: const ValueKey('local-import-preview'),
      height: height,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: t.line),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              _previewing
                  ? strings.parsing
                  : preview != null
                  ? strings.nodesIdentified(preview.count.toString())
                  : _previewError ?? strings.automaticParsingAfterPasting,
              style: style?.copyWith(
                color: _previewError == null ? t.text : t.error,
              ),
            ),
          ),
          if (preview != null && preview.items.isNotEmpty)
            Expanded(
              child: ListView.separated(
                primary: false,
                padding: EdgeInsets.zero,
                itemCount: preview.count.clamp(0, 50),
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final item = preview.items[index];
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: t.line),
                      borderRadius: BorderRadius.circular(t.radiusSmall),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        spacing: 8,
                        children: [
                          Expanded(
                            child: AckwrapFlagText(
                              sourceLabel(item.name, strings.unnamedNode),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(item.protocol, style: style),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          if ((preview?.count ?? 0) > 50)
            Text(strings.only50NodesBeforePreview, style: style),
        ],
      ),
    );
  }
}
