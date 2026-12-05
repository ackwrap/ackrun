import 'dart:convert';
import 'dart:io';

import 'ackwrap_api.dart';
import 'ui/window_title_bar.dart';

const _linuxPanelDirectory = '/run/ackwrap-panel';
const _macOSPanelDirectory = '/Library/Ackwrap/PanelConnections';

String? get managedServiceSocketPath {
  if (Platform.isLinux) return '$_linuxPanelDirectory/management.sock';
  if (Platform.isMacOS) return '$_macOSPanelDirectory/management.sock';
  return null;
}

Future<ManagedServiceDetails?> readManagedServiceConnection() async {
  if (Platform.isLinux) return _readLinuxManagedConnection();
  final service = await ackwrapWindowChannel.invokeMapMethod<String, Object?>(
    'managedServiceConnection',
  );
  if (service case {
    'pid': final int runningPID,
    'record': final String record,
  }) {
    if (jsonDecode(record) case {
      'pid': final int writerPID,
      'port': final int port,
      'token': final String token,
    } when runningPID > 0 && runningPID == writerPID) {
      return (port: port, token: token);
    }
  }
  return null;
}

final _linuxEffectiveUID = _readLinuxEffectiveUID();

Future<String?> _readLinuxEffectiveUID() async {
  final status = await File('/proc/self/status').readAsString();
  return RegExp(
    r'^Uid:\s+\d+\s+(\d+)',
    multiLine: true,
  ).firstMatch(status)?.group(1);
}

Future<ManagedServiceDetails?> _readLinuxManagedConnection() async {
  final uid = await _linuxEffectiveUID;
  if (uid == null || uid == '0') return null;
  final record = await File('$_linuxPanelDirectory/$uid.json').readAsString();
  if (jsonDecode(record) case {
    'pid': final int pid,
    'port': final int port,
    'token': final String token,
  } when pid > 0) {
    final status = await File('/proc/$pid/status').readAsString();
    if (RegExp(r'^Uid:\s+0\s+0\s', multiLine: true).hasMatch(status) &&
        RegExp(r'^Name:\s*ackwrap\s*$', multiLine: true).hasMatch(status)) {
      return (port: port, token: token);
    }
  }
  return null;
}
