import 'dart:convert';
import 'dart:io';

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

typedef DashboardProbeReading = ({String? address, int? milliseconds});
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
    final client = HttpClient();
    try {
      return await _request(client, target, uriFor(target)).timeout(_timeout);
    } finally {
      client.close(force: true);
    }
  }

  static Future<DashboardProbeReading> _request(
    HttpClient client,
    DashboardProbeTarget target,
    Uri uri,
  ) async {
    final timer = Stopwatch()..start();
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache, no-store');
    final response = await request.close();
    if (!target.isAddress) {
      // WebUI's opaque fetch reports any HTTP response as reachable. No
      // response body, login or application availability is checked here.
      final duration = timer.elapsedMilliseconds;
      return (address: null, milliseconds: duration < 1 ? 1 : duration);
    }
    if (response.statusCode != HttpStatus.ok) throw _invalidAddress;
    final bytes = <int>[];
    await for (final part in response) {
      if (bytes.length + part.length > _maxAddressBody) throw _invalidAddress;
      bytes.addAll(part);
    }
    final body = utf8.decode(bytes);
    final Object? raw = switch (target) {
      DashboardProbeTarget.ipv4 ||
      DashboardProbeTarget.ipv6 => switch (jsonDecode(body)) {
        {'ip': final String value} => value,
        _ => null,
      },
      _ => body,
    };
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
    return (address: address.address, milliseconds: null);
  }
}

const _invalidAddress = FormatException('无法识别 IP 响应。');
