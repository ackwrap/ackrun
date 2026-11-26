part of 'desktop_settings_api.dart';

typedef MixedAuth = ({String username, String password});

String? mixedAuthError(MixedAuth auth) {
  final username = auth.username.trim();
  final password = auth.password;
  if (username.isEmpty != password.isEmpty) return '用户名和密码须同时填写或同时清空。';
  if (username.runes.length > 64 || _mixedAuthControl.hasMatch(username)) {
    return '用户名须为不超过 64 个字符的单行文本。';
  }
  if (password.runes.length > 128 || _mixedAuthControl.hasMatch(password)) {
    return '密码须为不超过 128 个字符的单行文本。';
  }
  return null;
}

final _mixedAuthControl = RegExp(r'[\r\n\x00]');

extension MixedAuthApi on DesktopSettingsApi {
  Future<MixedAuth> getMixedAuth() async {
    const route = ManagementRoute.getSettingsMixedInbound;
    final data = await _request(route.method, route.bind(const {}));
    if (data case {
      'username': final String username,
      'password': final String password,
    }) {
      final auth = (username: username, password: password);
      if (mixedAuthError(auth) == null) return auth;
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<MixedAuth> saveMixedAuth(MixedAuth input) async {
    final auth = (username: input.username.trim(), password: input.password);
    if (mixedAuthError(auth) case final message?) throw ApiException(message);
    const route = ManagementRoute.putSettingsMixedInbound;
    final data = await _request(
      route.method,
      route.bind(const {}),
      body: {'username': auth.username, 'password': auth.password},
    );
    if (data case {'success': true}) {
      final saved = await getMixedAuth();
      if (saved == auth) return saved;
    }
    throw const ApiException('未能读回与预期一致的 Mixed 认证设置。');
  }
}
