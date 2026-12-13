part of 'ackwrap_api.dart';

/// The only error details retained by the desktop management transport.
class SshHostKeyChallenge extends ApiException {
  SshHostKeyChallenge._({
    required this.id,
    required this.keyType,
    required this.fingerprint,
    required this.trustedFingerprint,
    required this.expiresAt,
  }) : super(
         strings.sshHostKeyConfirmationRequired,
         statusCode: HttpStatus.conflict,
       );

  final String id, keyType, fingerprint;
  final String? trustedFingerprint;
  final DateTime expiresAt;

  bool get rotate => trustedFingerprint != null;

  static final _idPattern = RegExp(r'^[a-f0-9]{48}$');
  static final _keyTypePattern = RegExp(r'^[a-zA-Z0-9@._+-]{1,128}$');
  static final _fingerprintPattern = RegExp(r'^SHA256:[a-zA-Z0-9+/]{43}$');

  static SshHostKeyChallenge? _parse(String code, Object? data) {
    final changed = code == 'SSH_HOST_KEY_CHANGED';
    if (!changed && code != 'SSH_HOST_KEY_UNKNOWN') return null;
    if (data
        case {
          'challenge_id': final String id,
          'key_type': final String type,
          'fingerprint_sha256': final String fingerprint,
          'expires_at': final int expires,
        }
        when _idPattern.hasMatch(id) &&
            _keyTypePattern.hasMatch(type) &&
            _fingerprintPattern.hasMatch(fingerprint) &&
            expires > 0 &&
            expires <= AckwrapApi._maxDateMilliseconds) {
      final trusted = data['trusted_fingerprint'];
      if (changed &&
          (trusted is! String || !_fingerprintPattern.hasMatch(trusted))) {
        return null;
      }
      return SshHostKeyChallenge._(
        id: id,
        keyType: type,
        fingerprint: fingerprint,
        trustedFingerprint: changed ? trusted as String : null,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(expires, isUtc: true),
      );
    }
    return null;
  }
}

Future<ApiException> _advancedHttpError(
  HttpClientResponse response,
  List<String> path,
) async {
  final status = response.statusCode;
  final fallback = AckwrapApi._httpError(status);
  if (status == HttpStatus.unauthorized ||
      status == HttpStatus.forbidden ||
      response.headers.contentType?.mimeType != 'application/json') {
    return fallback;
  }
  try {
    final data = AckwrapApi._decodeJson(
      await AckwrapApi._readResponseBytes(response, 8192),
    );
    if (data case {'error': {'code': final String code} && final Map error}) {
      if (path case ['advanced', 'ssh', 'hosts', _, 'test' || 'sessions']
          when status == HttpStatus.conflict) {
        final challenge = SshHostKeyChallenge._parse(code, error['details']);
        if (challenge != null) return challenge;
      }
      final message = switch (code) {
        'NODE_EXPOSURE_INVALID' => strings.nodeEntranceSettingsNotValidCheck,
        'NODE_EXPOSURE_CONFLICT' => strings.listeningPortOccupiedOrPortalStill,
        'NODE_EXPOSURE_APPLY_FAILED' => strings.nodeEntrancesCannotBeAppliedTo,
        'NODE_EXPOSURE_NOT_FOUND' => strings.nodeEntrancesNoLongerExistUpdate,
        'SSH_HOST_INVALID' => strings.hostSettingsNotValidCheckAddress,
        'SSH_CREDENTIAL_INVALID' =>
          strings.ifCertificateInvalidCheckPasswordPrivate,
        'SSH_HOST_NOT_FOUND' ||
        'SSH_CREDENTIAL_NOT_FOUND' ||
        'SSH_NODE_EXPOSURE_NOT_FOUND' => strings.updateListOfMainsFormsOr,
        'SSH_RESOURCE_IN_USE' => strings.documentStillUsedBySshHost,
        'SSH_NAME_CONFLICT' => strings.nameAlreadyExistsChangeName,
        'SSH_HOST_DISABLED' => strings.thisSshHostDisabled,
        'SSH_CORE_NOT_RUNNING' => strings.coreNeedsToBeActivatedFirst,
        'SSH_NODE_EXPOSURE_DISABLED' || 'SSH_NODE_EXPOSURE_UNAVAILABLE' =>
          strings.nodeEntranceNotAvailableCheckEntrance,
        'SSH_PROXY_CONNECT_FAILED' => strings.nodeEntryHostConnectionFailed,
        'SSH_PROXY_AUTH_FAILED' => strings.nodeEntryAuthenticationFailed,
        'SSH_CONNECT_FAILED' => strings.sshConnectionFailed,
        'SSH_CONNECT_TIMEOUT' => strings.sshConnectionTimedOut,
        'SSH_AUTH_FAILED' => strings.sshAuthenticationFailed,
        'SSH_SESSION_LIMIT' => strings.maximumNumberOfSshSessionsHas,
        'SSH_SESSION_NOT_FOUND' ||
        'SSH_SESSION_CLOSED' => strings.sshSessionClosedReconnect,
        'SSH_MONITOR_UNSUPPORTED' => strings.remoteHostDoesNotSupportLinux,
        'SSH_MONITOR_UNAVAILABLE' => strings.itNotPossibleToReadRemote,
        'SSH_MONITOR_TIMEOUT' => strings.readRemoteSurveillanceTimeout,
        'SSH_MONITOR_BUSY' => strings.remoteCollectingSurveillanceWait,
        'SSH_SFTP_INVALID_PATH' => strings.sftpPathInvalid,
        'SSH_SFTP_EXISTS' => strings.targetAlreadyExistsCheckNameOr,
        'SSH_SFTP_NOT_FOUND' => strings.remoteFileOrDirectoryDoesNot,
        'SSH_SFTP_CONFLICT' => strings.remoteFileHasChangedOpenAgain,
        'SSH_SFTP_BINARY' => strings.sftpNotUtf8Text,
        'SSH_SFTP_TEXT_TOO_LARGE' => strings.textFilesExceed2MibAnd,
        'SSH_SFTP_UPLOAD_TOO_LARGE' => strings.uploadsMoreThan512Mib,
        'SSH_SFTP_PERMISSION_DENIED' =>
          strings.remotelyDoesNotHavePermissionsRequired,
        'SSH_SFTP_UNSUPPORTED' => strings.remoteSftpServiceDoesNotSupport,
        'SSH_SFTP_UNAVAILABLE' => strings.sftpUnavailableTerminalStillAvailable,
        'SSH_SHARE_INVALID' => strings.sshHostShareCodeInvalidOr,
        'SSH_SHARE_DECRYPT_FAILED' => strings.decryptHostShareFailed,
        'SSH_SHARE_PASSWORD_INVALID' => strings.sharingPasswordRequiresAtLeast8,
        'SSH_SHARE_TOO_LARGE' ||
        'SSH_REQUEST_TOO_LARGE' => strings.sshDataExceedsSizeLimit,
        'SSH_HOST_KEY_UNKNOWN' ||
        'SSH_HOST_KEY_CHANGED' => strings.mainframeFingerprintsCouldNotBeRead,
        'SSH_HOST_KEY_CHALLENGE_INVALID' ||
        'SSH_HOST_KEY_ALREADY_TRUSTED' ||
        'SSH_HOST_KEY_NOT_TRUSTED' =>
          strings.hostFingerprintStatusHasChangedAnd,
        _ => null,
      };
      if (message != null) return ApiException(message, statusCode: status);
    }
  } on ApiException {
    // Oversized or malformed error responses use the status-only message.
  }
  return fallback;
}

Future<ApiException> _ackTierHttpError(HttpClientResponse response) async {
  final status = response.statusCode;
  final fallback = AckwrapApi._httpError(status);
  if (response.headers.contentType?.mimeType != 'application/json') {
    return fallback;
  }
  try {
    final data = AckwrapApi._decodeJson(
      await AckwrapApi._readResponseBytes(response, 8192),
    );
    if (data case {'error': {'code': final String code}}) {
      final message = switch (code) {
        'ACKTIER_UNSUPPORTED' => strings.ackTierUnsupported,
        'ACKTIER_CORE_CONFLICT' => strings.ackTierBackendClosing,
        'ACKTIER_START_FAILED' => strings.ackTierStartFailed,
        'ACKTIER_P2P_CONFLICT' => strings.ackTierP2PConflict,
        'ACKTIER_P2P_POLICY_CONFLICT' => strings.ackTierDraftChanged,
        'ACKTIER_P2P_ADMIN' => strings.ackTierP2PAdmin,
        'ACKTIER_P2P_PENDING' => strings.ackTierP2PPending,
        'ACKTIER_P2P_START_FAILED' => strings.ackTierP2PStartFailed,
        'ACKTIER_P2P_FAILED' => strings.ackTierP2PFailed,
        'ACKTIER_TRUSTED_NODE_FORBIDDEN' => strings.ackTierSignerAccess,
        'ACKTIER_TRUSTED_NODE_STATE' => strings.ackTierTrustedNodeStateConflict,
        'ACKTIER_TRUSTED_NODE_FAILED' => strings.ackTierTrustedNodeFailed,
        'ACKTIER_STOP_FAILED' => strings.ackTierStopFailed,
        'ACKTIER_AWAITING_OWNER' => strings.ackTierAwaitingOwner,
        'ACKTIER_CONFIG_FAILED' => strings.ackTierConfigFailed,
        'ACKTIER_HOSTNAME_SYNC_FAILED' => strings.ackTierHostnameSyncFailed,
        'ACKTIER_ENROLLMENT_DELETE_FAILED' => strings.ackTierDeleteFailed,
        'ACKTIER_NOT_AUTHORIZED' => strings.ackTierNotAuthorized,
        'ACKTIER_DIAGNOSTIC_FAILED' => strings.ackTierDiagnosticFailed,
        'ACKTIER_CENTER_UNCONFIGURED' ||
        'ACKTIER_CENTER_CONFIG' => strings.ackTierCenterUnconfigured,
        'ACKTIER_CENTER_FORBIDDEN' => strings.ackTierDelegationRequired,
        'ACKTIER_CENTER_POLICY_UNSUPPORTED' => strings.ackTierPolicyUnsupported,
        'ACKTIER_CENTER_UNAVAILABLE' => strings.ackTierCenterUnavailable,
        'ACKTIER_CENTER_CONFLICT' => strings.ackTierCenterConflict,
        'draft_changed' || 'bad_revision' => strings.ackTierDraftChanged,
        'policy_source_required' => strings.ackTierPolicySourceRequired,
        'too_many_drafts' => strings.ackTierTooManyDrafts,
        'invalid_draft' => strings.ackTierDraftCannotExport,
        'invalid_json' || 'invalid_policy' => strings.ackTierInvalidPolicy,
        'invalid_acl_json' || 'invalid_acl' => strings.ackTierInvalidAcl,
        'bad_meta' => strings.ackTierDraftMetadataLimit,
        'bad_key' ||
        'bad_ipv4' ||
        'bad_ipv6' ||
        'bad_tag' ||
        'bad_route' ||
        'invalid_member' ||
        'member_conflict' => strings.ackTierInvalidMember,
        'invalid_envelope' ||
        'wrong_network' ||
        'expired' ||
        'rollback' ||
        'invalid_snapshot' ||
        'bad_signature' => strings.ackTierPreviewRejected,
        'INVALID_REQUEST' ||
        'ACKTIER_CENTER_REJECTED' => strings.ackTierRequestRejected,
        _ => null,
      };
      if (message != null) {
        return ApiException(message, statusCode: status, code: code);
      }
    }
  } on ApiException {
    // Do not surface raw diagnostics that could include connection credentials.
  }
  return fallback;
}
