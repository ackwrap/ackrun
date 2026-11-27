part of 'ssh_sessions_api.dart';

typedef SshMonitorDisk = ({
  String mount,
  int totalBytes,
  int usedBytes,
  int percent,
});

class SshMonitorSnapshot {
  const SshMonitorSnapshot._({
    required this.hostName,
    required this.user,
    required this.logins,
    required this.cpuTotal,
    required this.cpuIdle,
    required this.memoryTotal,
    required this.memoryUsed,
    required this.received,
    required this.transmitted,
    required this.uptimeSeconds,
    required this.collectedAt,
    required this.disks,
  });

  final String hostName, user;
  final int logins, cpuTotal, cpuIdle, memoryTotal, memoryUsed;
  final int received, transmitted, uptimeSeconds, collectedAt;
  final List<SshMonitorDisk> disks;

  static ApiException get _invalid =>
      ApiException(strings.sshMonitorReturnsInvalidFormat);

  static SshMonitorSnapshot _parse(Object? data) {
    if (data
        case {
          'hostname': final String host,
          'username': final String user,
          'login_sessions': final int logins,
          'cpu_total': final int cpu,
          'cpu_idle': final int idle,
          'memory_total_bytes': final int memory,
          'memory_available_bytes': final int available,
          'network_received_bytes': final int received,
          'network_transmitted_bytes': final int transmitted,
          'uptime_seconds': final int uptime,
          'collected_at': final int timestamp,
          'disks': final List<Object?> disks,
        }
        when logins >= 0 &&
            cpu > 0 &&
            idle >= 0 &&
            idle <= cpu &&
            memory > 0 &&
            available >= 0 &&
            available <= memory &&
            received >= 0 &&
            transmitted >= 0 &&
            uptime >= 0 &&
            timestamp > 0 &&
            disks.length <= 12) {
      return SshMonitorSnapshot._(
        hostName: host,
        user: user,
        logins: logins,
        cpuTotal: cpu,
        cpuIdle: idle,
        memoryTotal: memory,
        memoryUsed: memory - available,
        received: received,
        transmitted: transmitted,
        uptimeSeconds: uptime,
        collectedAt: timestamp,
        disks: List.unmodifiable(disks.map(_disk)),
      );
    }
    throw _invalid;
  }

  static SshMonitorDisk _disk(Object? data) {
    if (data
        case {
          'mount_point': final String mount,
          'total_bytes': final int total,
          'used_bytes': final int used,
          'usage_percent': final int percent,
        }
        when mount.isNotEmpty &&
            total > 0 &&
            used >= 0 &&
            percent >= 0 &&
            percent <= 100) {
      return (
        mount: mount,
        totalBytes: total,
        usedBytes: used,
        percent: percent,
      );
    }
    throw _invalid;
  }
}
