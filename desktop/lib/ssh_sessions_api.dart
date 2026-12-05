import 'dart:async';
import 'dart:convert';

import 'ackwrap_api.dart';
import 'l10n/desktop_language.dart';

part 'ssh_monitor_api.dart';
part 'ssh_sftp_api.dart';

class SshSession {
  const SshSession._(this.id, this.attachToken, this.sftpToken, this.expiresAt);

  final String id, attachToken, sftpToken;
  final DateTime expiresAt;
}

class SshSessionsApi {
  const SshSessionsApi(this._api);

  final AckwrapApi _api;
  static final _id = RegExp(r'^[a-f0-9]{48}$');
  static final _sessionToken = RegExp(r'^[a-f0-9]{64}$');
  static ApiException get _invalid =>
      ApiException(strings.sshSessionReturnsInvalidFormatting);

  Future<SshSession> create(int hostId, int columns, int rows) async {
    final data = await _api.callManagement(
      ManagementRoute.postAdvancedSshHostsByIdSessions,
      path: {'id': hostId},
      body: {'columns': columns, 'rows': rows},
    );
    if (data case {'session_id': final String id} when _id.hasMatch(id)) {
      if (data case {
        'attach_token': final String attach,
        'sftp_token': final String sftp,
        'expires_at': final int expires,
      } when _sessionToken.hasMatch(attach) && _sessionToken.hasMatch(sftp)) {
        final date = _sshDate(expires);
        if (date != null) return SshSession._(id, attach, sftp, date);
      }
      await close(id);
    }
    throw _invalid;
  }

  /// Socket closure ends attached sessions. DELETE also releases sessions
  /// created before a socket could attach.
  Future<void> close(String session) async {
    try {
      await _api.callManagement(
        ManagementRoute.deleteAdvancedSshSessionsBySessionId,
        path: {'sessionID': session},
      );
    } on ApiException {
      // The session may already be gone. Unattached sessions expire.
    }
  }

  Stream<Map<String, Object?>> events(
    void Function(SshTerminalSend send) ready,
  ) => _api.sshTerminalEvents(ready);

  SshSftpApi files(SshSession session) => SshSftpApi._(_api, session);

  Future<SshMonitorSnapshot> monitor(SshSession session) async =>
      SshMonitorSnapshot._parse(
        await _api.callManagement(
          ManagementRoute.getAdvancedSshSessionsBySessionIdMonitor,
          path: {'sessionID': session.id},
          sshSessionToken: session.sftpToken,
        ),
      );
}

DateTime? _sshDate(int milliseconds) =>
    milliseconds > 0 && milliseconds <= 8640000000000000
    ? DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true)
    : null;
