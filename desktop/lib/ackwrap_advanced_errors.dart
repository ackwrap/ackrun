part of 'ackwrap_api.dart';

/// The only error details retained by the desktop management transport.
class SshHostKeyChallenge extends ApiException {
  const SshHostKeyChallenge._({
    required this.id,
    required this.keyType,
    required this.fingerprint,
    required this.trustedFingerprint,
    required this.expiresAt,
  }) : super('SSH 主机指纹需要确认。', statusCode: HttpStatus.conflict);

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
      if (path case [
        'advanced',
        'ssh',
        'hosts',
        _,
        'test' || 'sessions',
      ] when status == HttpStatus.conflict) {
        final challenge = SshHostKeyChallenge._parse(code, error['details']);
        if (challenge != null) return challenge;
      }
      final message = switch (code) {
        'NODE_EXPOSURE_INVALID' => '节点入口设置无效，请检查目标节点、监听地址和认证。',
        'NODE_EXPOSURE_CONFLICT' => '监听端口已占用，或此入口仍被 SSH 主机引用。',
        'NODE_EXPOSURE_APPLY_FAILED' => '核心无法应用节点入口，请检查端口并刷新列表。',
        'NODE_EXPOSURE_NOT_FOUND' => '节点入口已不存在，请刷新列表。',
        'SSH_HOST_INVALID' => '主机设置无效，请检查地址、端口和连接路径。',
        'SSH_CREDENTIAL_INVALID' => '凭据无效，请检查密码、私钥或私钥口令。',
        'SSH_HOST_NOT_FOUND' ||
        'SSH_CREDENTIAL_NOT_FOUND' ||
        'SSH_NODE_EXPOSURE_NOT_FOUND' => '主机、凭据或节点入口已不存在，请刷新列表。',
        'SSH_RESOURCE_IN_USE' => '该凭据仍被 SSH 主机使用，无法删除。',
        'SSH_NAME_CONFLICT' => '名称已存在，请换一个名称。',
        'SSH_HOST_DISABLED' => '此 SSH 主机已停用。',
        'SSH_CORE_NOT_RUNNING' => '通过节点入口测试需要先启动核心。',
        'SSH_NODE_EXPOSURE_DISABLED' ||
        'SSH_NODE_EXPOSURE_UNAVAILABLE' => '节点入口不可用，请检查入口及目标节点。',
        'SSH_PROXY_CONNECT_FAILED' => '无法通过节点入口连接主机。',
        'SSH_PROXY_AUTH_FAILED' => '节点入口认证失败。',
        'SSH_CONNECT_FAILED' => '无法连接 SSH 主机，请检查地址、端口和网络。',
        'SSH_CONNECT_TIMEOUT' => 'SSH 连接超时。',
        'SSH_AUTH_FAILED' => 'SSH 认证失败，请检查用户名和凭据。',
        'SSH_SESSION_LIMIT' => '已达到 SSH 会话数量上限，请先关闭其他会话。',
        'SSH_SESSION_NOT_FOUND' || 'SSH_SESSION_CLOSED' => 'SSH 会话已关闭，请重连。',
        'SSH_MONITOR_UNSUPPORTED' => '远端主机不支持 Linux 监控。',
        'SSH_MONITOR_UNAVAILABLE' => '暂时无法读取远端监控。',
        'SSH_MONITOR_TIMEOUT' => '读取远端监控超时。',
        'SSH_MONITOR_BUSY' => '远端正在采集监控，请稍候。',
        'SSH_SFTP_INVALID_PATH' => 'SFTP 路径无效。',
        'SSH_SFTP_EXISTS' => '目标已存在，请检查名称或确认覆盖。',
        'SSH_SFTP_NOT_FOUND' => '远端文件或目录已不存在，请刷新。',
        'SSH_SFTP_CONFLICT' => '远端文件已变化，请重新打开后再编辑。',
        'SSH_SFTP_BINARY' => '该文件不是 UTF-8 文本，请下载后查看。',
        'SSH_SFTP_TEXT_TOO_LARGE' => '文本文件超过 2 MiB，请下载后查看。',
        'SSH_SFTP_UPLOAD_TOO_LARGE' => '上传文件超过 512 MiB。',
        'SSH_SFTP_PERMISSION_DENIED' => '远端没有此 SFTP 操作所需的权限。',
        'SSH_SFTP_UNSUPPORTED' => '远端 SFTP 服务不支持此操作。',
        'SSH_SFTP_UNAVAILABLE' => '无法打开 SFTP，终端仍可使用。',
        'SSH_SHARE_INVALID' => 'SSH 主机分享码无效或版本不受支持。',
        'SSH_SHARE_DECRYPT_FAILED' => '无法解密分享码，请核对分享码和密码。',
        'SSH_SHARE_PASSWORD_INVALID' => '分享密码至少需要 8 个字符，且不能超过 256 字节。',
        'SSH_SHARE_TOO_LARGE' || 'SSH_REQUEST_TOO_LARGE' => 'SSH 数据超过大小限制。',
        'SSH_HOST_KEY_UNKNOWN' ||
        'SSH_HOST_KEY_CHANGED' => '无法读取待确认的主机指纹，连接已阻止。',
        'SSH_HOST_KEY_CHALLENGE_INVALID' ||
        'SSH_HOST_KEY_ALREADY_TRUSTED' ||
        'SSH_HOST_KEY_NOT_TRUSTED' => '主机指纹状态已变化，请重新测试后确认。',
        _ => null,
      };
      if (message != null) return ApiException(message, statusCode: status);
    }
  } on ApiException {
    // Oversized or malformed error responses use the status-only message.
  }
  return fallback;
}
