import 'dart:async';
import 'dart:math';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../desktop_settings_api.dart';
import '../l10n/desktop_language.dart';

class MixedAuthDialog extends StatefulWidget {
  const MixedAuthDialog({
    super.key,
    required this.api,
    required this.mixedEnabled,
    required this.endpoint,
    required this.port,
    required this.canSave,
    required this.onSaved,
  });

  final DesktopSettingsApi api;
  final bool mixedEnabled;
  final Uri? endpoint;
  final int? port;
  final bool Function() canSave;
  final VoidCallback onSaved;

  @override
  State<MixedAuthDialog> createState() => _MixedAuthDialogState();
}

class _MixedAuthDialogState extends State<MixedAuthDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  MixedAuth? _saved;
  var _loading = false;
  var _saving = false;
  var _unverified = false;
  var _showPassword = false;
  String? _problem;

  MixedAuth get _draft =>
      (username: _username.text.trim(), password: _password.text);
  bool get _editable => _saved != null && !_loading && !_saving && !_unverified;
  bool get _dirty => _draft != _saved;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _setAuth(MixedAuth auth) {
    _saved = auth;
    _username.text = auth.username;
    _password.text = auth.password;
    _showPassword = false;
  }

  Future<void> _load() async {
    if (_loading || _saving) return;
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final value = await widget.api.getMixedAuth();
      if (!mounted) return;
      setState(() {
        _setAuth(value);
        _unverified = false;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _problem = strings.canNotReadMixedAuthenticationSettings,
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (!_editable || !_dirty) return;
    if (!widget.canSave()) {
      setState(() => _problem = strings.connectionOrCoreStatusHasChanged);
      return;
    }
    final input = _draft;
    if (mixedAuthError(input) case final error?) {
      setState(() => _problem = error);
      return;
    }
    setState(() {
      _saving = true;
      _showPassword = false;
      _problem = null;
    });
    try {
      final saved = await widget.api.saveMixedAuth(input);
      if (!mounted) return;
      setState(() => _setAuth(saved));
      widget.onSaved();
      AckwrapToastHost.show(
        context,
        saved.username.isEmpty
            ? strings.closeedMixedAuthentication
            : strings.mixedAuthenticationHasBeenSavedAnd,
        kind: AckwrapToastKind.success,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _unverified = true;
        _problem = strings.mixedAuthSaveUnconfirmed;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _generate() {
    if (!_editable) return;
    try {
      final random = Random.secure();
      const alphabet =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
      String token(int length) => List.generate(
        length,
        (_) => alphabet[random.nextInt(alphabet.length)],
      ).join();
      setState(() {
        _username.text = 'u${token(6)}';
        _password.text = token(16);
        _problem = null;
      });
    } catch (_) {
      setState(() => _problem = strings.generateRandomCredentialsFailed);
    }
  }

  bool get _canCopy =>
      _editable &&
      !_dirty &&
      widget.mixedEnabled &&
      _saved!.username.isNotEmpty &&
      widget.endpoint != null &&
      widget.port != null &&
      widget.port! > 0 &&
      widget.port! <= 65535;

  Future<void> _copy() async {
    if (!_canCopy || !widget.canSave()) return;
    final auth = _saved!;
    final host = widget.endpoint!.host;
    final address = host.contains(':') ? '[$host]' : host;
    final user = Uri.encodeComponent(auth.username);
    final password = Uri.encodeComponent(auth.password);
    try {
      await Clipboard.setData(
        ClipboardData(text: 'http://$user:$password@$address:${widget.port}'),
      );
      if (mounted) {
        AckwrapToastHost.show(context, strings.mixedProxyAddressHasBeenCopied);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _problem = strings.copyMixedProxyAddressFailed);
      }
    }
  }

  void _changed(String _) => setState(() => _problem = null);

  @override
  Widget build(BuildContext context) {
    final status = _loading
        ? strings.reading3
        : _saved == null || _unverified
        ? strings.statusUnknown
        : !widget.mixedEnabled
        ? strings.mixedNotIncludedInCurrentSite
        : _saved!.username.isEmpty
        ? strings.unconfigurated
        : strings.configured;
    final error = _problem;
    return PopScope(
      canPop: !_saving,
      child: AckwrapDialog(
        panelKey: const ValueKey('mixed-auth-dialog'),
        title: Text(strings.mixedProxyAuthentication),
        closable: !_saving,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Text(strings.httpSonksProxyAuthentication(status.toString())),
            if (error != null)
              AckwrapNotice(
                message: error,
                isError: true,
                actionLabel: _saved == null || _unverified
                    ? strings.reload
                    : null,
                onAction: _saved == null || _unverified ? _load : null,
              ),
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 640,
              minColumnWidth: 176,
              children: [
                AckwrapField(
                  label: strings.username,
                  child: TextField(
                    key: const ValueKey('mixed-username'),
                    controller: _username,
                    enabled: _editable,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: _changed,
                  ),
                ),
                AckwrapField(
                  label: strings.password,
                  child: TextField(
                    key: const ValueKey('mixed-password'),
                    controller: _password,
                    enabled: _editable,
                    obscureText: !_showPassword,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: _changed,
                    decoration: InputDecoration(
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showPassword
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 16,
                        ),
                        tooltip: _showPassword
                            ? strings.hidePassword
                            : strings.showPassword,
                        onPressed: _editable
                            ? () =>
                                  setState(() => _showPassword = !_showPassword)
                            : null,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Text(strings.usernameAndPasswordLeftEmptyTo),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapActionButton(
                  label: strings.generateRandomAuthentication,
                  icon: Icons.casino_outlined,
                  onPressed: _editable ? _generate : null,
                ),
                AckwrapActionButton(
                  label: strings.copyProxyAddress,
                  icon: Icons.content_copy_rounded,
                  onPressed: _canCopy ? _copy : null,
                ),
              ],
            ),
          ],
        ),
        actions: [
          AckwrapActionButton(
            label: strings.close,
            onPressed: _saving ? null : () => Navigator.pop(context),
          ),
          AckwrapActionButton(
            key: const ValueKey('mixed-save'),
            label: _saving
                ? strings.savingAndChecking
                : strings.saveAuthentication,
            variant: AckwrapButtonVariant.primary,
            onPressed: _editable && _dirty ? _save : null,
          ),
        ],
      ),
    );
  }
}
