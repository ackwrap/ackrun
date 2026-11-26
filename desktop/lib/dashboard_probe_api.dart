import 'dart:convert';
import 'dart:io';

import 'library_label.dart';

enum DashboardProbeTarget {
  ipv4('IPv4 · IPIFY', 'https://api.ipify.org?format=json'),
  ipv6('IPv6 · IPIFY', 'https://api6.ipify.org?format=json'),
  ipSb('IP.SB', 'https://api.ip.sb/ip'),
  ident('IDENT.ME', 'https://ident.me'),
  baidu('百度搜索', 'https://www.baidu.com/favicon.ico', 'baidu'),
  chatgpt('ChatGPT', 'https://chatgpt.com/favicon.ico', 'chatgpt'),
  github('GitHub', 'https://github.com/favicon.ico', 'github'),
  youtube('YouTube', 'https://www.youtube.com/favicon.ico', 'youtube');

  const DashboardProbeTarget(this.label, this._url, [this.asset]);

  final String label, _url;
  final String? asset;
  bool get isAddress => asset == null;
}

typedef DashboardIPDetails = ({String countryCode, String summary});
typedef DashboardProbeReading = ({
  String? address,
  int? milliseconds,
  DashboardIPDetails? details,
});
typedef DashboardProbe =
    Future<DashboardProbeReading> Function(DashboardProbeTarget);

/// These are client-side measurements, like the WebUI's browser fetches.
/// They use a separate HTTP client, without Ackwrap credentials or cookies.
class DashboardProbeApi {
  const DashboardProbeApi({this.uriFor = _publicUri});

  final Uri Function(DashboardProbeTarget) uriFor;
  static const _timeout = Duration(seconds: 6);
  static const _maxAddressBody = 1024;

  static Uri _publicUri(DashboardProbeTarget target) => Uri.parse(target._url);

  Future<DashboardProbeReading> run(DashboardProbeTarget target) async {
    final uri = uriFor(target);
    if (target == DashboardProbeTarget.ipSb) {
      // The same service can report its caller's exit and location together.
      // Never put another probe's IP in a URL or add a third-party host.
      const geoBudget = Duration(seconds: 2);
      try {
        return await _read(target, uri.resolve('geoip'), geoBudget, geo: true);
      } on Exception {
        return _read(target, uri, _timeout - geoBudget);
      }
    }
    return _read(target, uri, _timeout);
  }

  static Future<DashboardProbeReading> _read(
    DashboardProbeTarget target,
    Uri uri,
    Duration timeout, {
    bool geo = false,
  }) async {
    final client = HttpClient();
    try {
      return await _request(client, target, uri, geo: geo).timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  static Future<DashboardProbeReading> _request(
    HttpClient client,
    DashboardProbeTarget target,
    Uri uri, {
    required bool geo,
  }) async {
    final timer = Stopwatch()..start();
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache, no-store');
    if (target == DashboardProbeTarget.ipSb) {
      request.headers.set(HttpHeaders.userAgentHeader, 'Ackwrap Desktop');
    }
    final response = await request.close();
    if (!target.isAddress) {
      // WebUI's opaque fetch reports any HTTP response as reachable. No
      // response body, login or application availability is checked here.
      final duration = timer.elapsedMilliseconds;
      return (
        address: null,
        milliseconds: duration < 1 ? 1 : duration,
        details: null,
      );
    }
    if (response.statusCode != HttpStatus.ok) throw _invalidAddress;
    final bytes = <int>[];
    final bodyLimit = geo ? 4096 : _maxAddressBody;
    await for (final part in response) {
      if (bytes.length + part.length > bodyLimit) throw _invalidAddress;
      bytes.addAll(part);
    }
    final body = utf8.decode(bytes);
    final json =
        geo ||
        target == DashboardProbeTarget.ipv4 ||
        target == DashboardProbeTarget.ipv6;
    final Object? data = json ? jsonDecode(body) : null;
    final raw = json
        ? (data is Map<String, Object?> ? data['ip'] : null)
        : body;
    if (raw is! String) throw _invalidAddress;
    final value = raw.trim();
    if (value.length > 45 || value.contains('%')) throw _invalidAddress;
    final address = InternetAddress.tryParse(value);
    if (address == null ||
        target == DashboardProbeTarget.ipv4 &&
            address.type != InternetAddressType.IPv4 ||
        target == DashboardProbeTarget.ipv6 &&
            address.type != InternetAddressType.IPv6) {
      throw _invalidAddress;
    }
    return (
      address: InternetAddress.fromRawAddress(address.rawAddress).address,
      milliseconds: null,
      details: geo ? _details(data) : null,
    );
  }

  static DashboardIPDetails? _details(Object? data) {
    if (data is! Map<String, Object?>) return null;
    String label(String key) {
      final value = data[key];
      return value is String ? libraryDisplayLabel(value, '') : '';
    }

    final code = label('country_code').toUpperCase();
    final countryCode = RegExp(r'^[A-Z]{2}$').hasMatch(code) ? code : '';
    final city = label('city');
    final owner = [
      label('isp'),
      label('organization'),
      label('asn_organization'),
    ].where((value) => value.isNotEmpty).firstOrNull;
    final parts = {
      label('country'),
      city.isNotEmpty ? city : label('region'),
      ?owner,
    }..remove('');
    if (countryCode.isEmpty && parts.isEmpty) return null;
    return (countryCode: countryCode, summary: parts.join(' · '));
  }
}

const _invalidAddress = FormatException('无法识别 IP 响应。');
