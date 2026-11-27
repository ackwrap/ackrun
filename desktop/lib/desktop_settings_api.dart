import 'dart:convert';
import 'dart:io';

import 'ackwrap_api.dart' show ApiException;
import 'management_routes.dart';
import 'workspace_request.dart';
import 'l10n/desktop_language.dart';

part 'settings_resources_api.dart';
part 'network_settings_api.dart';
part 'traffic_bypass_api.dart';
part 'experimental_settings_api.dart';
part 'app_update_api.dart';
part 'mcp_settings_api.dart';
part 'mixed_auth_api.dart';

enum RestartMode { off, daily, weekly }

typedef CoreRestartSchedule = ({RestartMode mode, String time, int weekday});
typedef NtpSettings = ({
  bool enabled,
  String server,
  int port,
  String interval,
  String detour,
});

class DesktopSettingsApi {
  DesktopSettingsApi(this._request);

  final WorkspaceRequest _request;
  static const _restart = ['settings', 'core-restart'];
  static const _ntp = ['settings', 'ntp'];
  static ApiException get _invalid =>
      ApiException(strings.configurationFormatReturnedByServerNot);

  Future<CoreRestartSchedule> getRestartSchedule() async =>
      _readSchedule(await _request('GET', _restart));

  Future<CoreRestartSchedule> setRestartSchedule(
    CoreRestartSchedule schedule,
  ) async {
    if (!isScheduleTime(schedule.time) ||
        schedule.weekday < 0 ||
        schedule.weekday > 6) {
      throw ApiException(strings.scheduledStartTimeOrWeekInvalid);
    }
    return _readSchedule(
      await _request(
        'PUT',
        _restart,
        body: {
          'mode': schedule.mode.name,
          'time': '${schedule.time}:00',
          'weekday': schedule.weekday,
        },
      ),
    );
  }

  static bool isScheduleTime(String value) =>
      RegExp(r'^(?:[01][0-9]|2[0-3]):[0-5][0-9]$').hasMatch(value);

  static CoreRestartSchedule _readSchedule(Object? data) {
    if (data case {
      'mode': final String name,
      'time': final String time,
      'weekday': final int weekday,
    } when weekday >= 0 && weekday <= 6) {
      final hhmm = time.endsWith(':00') && time.length == 8
          ? time.substring(0, 5)
          : time;
      final mode = RestartMode.values
          .where((mode) => mode.name == name)
          .firstOrNull;
      if (mode != null && isScheduleTime(hhmm)) {
        return (mode: mode, time: hhmm, weekday: weekday);
      }
    }
    throw _invalid;
  }

  Future<NtpSettings> getNtp() async {
    final data = await _request('GET', _ntp);
    if (data
        case {
          'enabled': final bool enabled,
          'server': final String server,
          'server_port': final int port,
          'interval': final String interval,
          'detour': final String detour,
        }
        when validNtpHost(server) &&
            port > 0 &&
            port <= 65535 &&
            validNtpInterval(interval) &&
            _ntpDetours.contains(detour)) {
      return (
        enabled: enabled,
        server: server,
        port: port,
        interval: interval,
        detour: detour,
      );
    }
    throw _invalid;
  }

  Future<void> setNtp(NtpSettings settings) async {
    if (!validNtpHost(settings.server) ||
        settings.port < 1 ||
        settings.port > 65535 ||
        !validNtpInterval(settings.interval) ||
        !_ntpDetours.contains(settings.detour)) {
      throw ApiException(strings.ntpSettingsNotValid);
    }
    final data = await _request(
      'PUT',
      _ntp,
      body: {
        'enabled': settings.enabled,
        'server': settings.server,
        'server_port': settings.port,
        'interval': settings.interval,
        'detour': settings.detour,
      },
    );
    if (data case {'success': true}) return;
    throw _invalid;
  }

  static const _ntpDetours = {'direct', 'proxy'};

  static bool validNtpHost(String value) {
    if (value.isEmpty || value.length > 253) return false;
    if (!RegExp(r'^[a-zA-Z0-9.:\-]+$').hasMatch(value)) return false;
    if (InternetAddress.tryParse(value) != null) return true;
    final host = value.endsWith('.')
        ? value.substring(0, value.length - 1)
        : value;
    final label = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$');
    return host.split('.').every(label.hasMatch);
  }

  static bool validNtpInterval(String value) =>
      value.length <= 24 &&
      RegExp(
        r'^(?:[0-9]{1,5}(?:\.[0-9]{1,6})?(?:ms|us|ns|[hms]))+$',
      ).hasMatch(value) &&
      RegExp(r'[1-9]').hasMatch(value);
}
