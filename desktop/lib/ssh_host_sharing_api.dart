part of 'ssh_hosts_api.dart';

const maxSshShareHosts = 100;
const maxSshShareCodeLength = 1 << 20;
final _shareCode = RegExp(r'^ackwrap-ssh-v1\.[A-Za-z0-9_-]+$');

typedef SshHostImportResult = ({int hostCount, int directCount});

String? sshSharePasswordError(String password) =>
    password.length > 256 ||
        password.runes.length < 8 ||
        utf8.encode(password).length > 256
    ? strings.sharingPasswordRequiresAtLeast8
    : null;

String? sshShareCodeError(String code) {
  if (code.length > maxSshShareCodeLength) {
    return strings.sshHostSharingCodeTooBig;
  }
  if (_shareCode.matchAsPrefix(code)?.end != code.length) {
    return strings.enterValidSshHostSharingCode;
  }
  return null;
}

extension SshHostSharingApi on SshHostsApi {
  Future<String> shareHosts(List<int> ids, String password) async {
    if (ids.isEmpty ||
        ids.length > maxSshShareHosts ||
        ids.any((id) => id < 1) ||
        ids.toSet().length != ids.length) {
      throw ApiException(strings.select1To100SshHosts);
    }
    if (sshSharePasswordError(password) case final error?) {
      throw ApiException(error);
    }
    final data = await _call(
      ManagementRoute.postAdvancedSshHostsShare,
      body: {'host_ids': ids, 'password': password},
    );
    if (data case {
      'code': final String code,
      'host_count': final int count,
    } when count == ids.length && sshShareCodeError(code) == null) {
      return code;
    }
    throw SshHostsApi._invalid;
  }

  Future<SshHostImportResult> importHosts(String code, String password) async {
    final cleaned = code.trim();
    if (sshShareCodeError(cleaned) ?? sshSharePasswordError(password)
        case final error?) {
      throw ApiException(error);
    }
    final data = await _call(
      ManagementRoute.postAdvancedSshHostsImport,
      body: {'code': cleaned, 'password': password},
    );
    if (data
        case {
          'success': true,
          'host_count': final int hosts,
          'converted_to_direct_count': final int direct,
        }
        when hosts > 0 &&
            hosts <= maxSshShareHosts &&
            direct >= 0 &&
            direct <= hosts) {
      return (hostCount: hosts, directCount: direct);
    }
    throw SshHostsApi._invalid;
  }
}
