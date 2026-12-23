part of 'desktop_settings_api.dart';

enum UpdateAcceleration {
  direct(''),
  ghproxy('ghproxy'),
  ghproxyVip('ghproxy_vip'),
  ghfast('ghfast'),
  custom('custom');

  const UpdateAcceleration(this.wire);
  final String wire;

  String get label => switch (this) {
    direct => strings.noAccelerationContinent,
    ghproxy => 'https://gh-proxy.com/',
    ghproxyVip => 'https://ghproxy.vip/',
    ghfast => 'https://ghfast.top/',
    custom => strings.customMirror,
  };
}

class UpdateDownloadSettings {
  const UpdateDownloadSettings(this.acceleration, this.mirror);

  final UpdateAcceleration acceleration;
  final String mirror;

  bool matches(UpdateDownloadSettings other) =>
      acceleration == other.acceleration && mirror == other.mirror;
}

typedef AppInstallObservation = ({
  String? version,
  String? system,
  bool? desktop,
  bool updating,
  bool failed,
  String log,
});

typedef AppReleaseCheck = ({
  AppInstallObservation install,
  String latest,
  bool available,
  bool canInstall,
  bool? desktopInstaller,
  String platform,
  String architecture,
  DateTime? publishedAt,
  Uri? releaseNotes,
  String? message,
});

extension AppUpdateApi on DesktopSettingsApi {
  static const _settings = ['settings', 'update'];
  static const _status = ['app', 'update', 'status'];
  static const _check = ['app', 'update'];

  Future<UpdateDownloadSettings> getUpdateDownloadSettings() async {
    if (await _request('GET', _settings) case {
      'acceleration': final String wire,
      'custom_mirror_url': final String mirror,
    }) {
      final mode = UpdateAcceleration.values
          .where((mode) => mode.wire == wire)
          .firstOrNull;
      if (mode != null) return UpdateDownloadSettings(mode, mirror);
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<void> setUpdateDownloadSettings(UpdateDownloadSettings values) async {
    if (await _request(
          'PUT',
          _settings,
          body: {
            'acceleration': values.acceleration.wire,
            'custom_mirror_url': values.mirror,
          },
        )
        case {'success': true}) {
      return;
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<AppInstallObservation> getAppInstallObservation() async =>
      _parseInstall(await _request('GET', _status));

  /// Explicit release-metadata check through the connected backend.
  Future<AppReleaseCheck> checkAppRelease() async {
    final data = await _request('GET', _check);
    if (data
        case {
          'latest_version': final String latest,
          'update_available': final bool available,
          'can_install': final bool canInstall,
          'platform': final String platform,
          'architecture': final String architecture,
        }
        when _isReleaseVersion(latest)) {
      final published = data['published_at'];
      final asset = data['asset_name'];
      return (
        install: _parseInstall(data),
        latest: latest.replaceFirst(RegExp(r'^v'), ''),
        available: available,
        canInstall: canInstall,
        desktopInstaller: _desktopPackage(
          data['package_type'],
          platform,
          asset,
        ),
        platform: _safePlatform(platform),
        architecture: _safePlatform(architecture),
        publishedAt: published is String && published.length <= 40
            ? DateTime.tryParse(published)
            : null,
        releaseNotes: _officialReleaseNotes(data['release_url']),
        message: _releaseMessage(data['message']),
      );
    }
    throw DesktopSettingsApi._invalid;
  }

  static bool? _desktopPackage(Object? kind, Object? platform, Object? asset) {
    if (kind == 'desktop') return true;
    if (kind == 'openwrt') return false;
    if (platform == 'windows' || platform == 'darwin') return true;
    if (platform == 'linux' && asset is String) {
      if (asset.endsWith('.ipk')) return false;
      if (asset.endsWith('.deb') || asset.endsWith('.rpm')) return true;
    }
    return null;
  }

  Future<String> installAppUpdate(String version) async {
    if (await _request('POST', _check, body: {'expected_version': version})
        case {'success': true, 'version': final String version}
        when _isReleaseVersion(version)) {
      return version.replaceFirst(RegExp(r'^v'), '');
    }
    throw DesktopSettingsApi._invalid;
  }

  static AppInstallObservation _parseInstall(Object? data) {
    if (data case {
      'current_version': final String current,
      'updating': final bool updating,
    }) {
      final error = data['update_error'];
      final log = data['install_log'];
      final version = current.trim();
      final platform = data['platform'];
      final arch = data['architecture'];
      return (
        system: platform is String && arch is String
            ? '${_safePlatform(platform)} / ${_safePlatform(arch)}'
            : null,
        desktop: _desktopPackage(
          data['package_type'],
          platform,
          data['asset_name'],
        ),
        version: _isReleaseVersion(version)
            ? version.replaceFirst(RegExp(r'^v'), '')
            : version == 'dev'
            ? 'dev'
            : null,
        updating: updating,
        failed: error is String && error.trim().isNotEmpty,
        log: log is String ? _safeInstallLog(log) : '',
      );
    }
    throw DesktopSettingsApi._invalid;
  }
}

final _releaseVersion = RegExp(
  r'^v?[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(?:[-+][A-Za-z0-9][A-Za-z0-9.+-]{0,47})?$',
);
bool _isReleaseVersion(String value) =>
    value.length <= 72 && _releaseVersion.hasMatch(value);

final _platformName = RegExp(r'^[a-z0-9_]{1,16}$');
String _safePlatform(String value) =>
    _platformName.hasMatch(value) ? value : '--';

Uri? _officialReleaseNotes(Object? raw) {
  if (raw is! String || raw.length > 256) return null;
  final link = Uri.tryParse(raw);
  if (link == null ||
      link.scheme != 'https' ||
      link.authority != 'github.com' ||
      link.hasQuery ||
      link.hasFragment ||
      !link.path.startsWith('/ackwrap/ackrun/releases/tag/')) {
    return null;
  }
  final segments = link.pathSegments;
  if (segments.length != 5 || !_isReleaseVersion(segments.last)) return null;
  return link;
}

// Status notes are fixed by the backend. Do not paint upstream URLs, paths,
// configuration or credentials from arbitrary diagnostic strings.
String? _releaseMessage(Object? message) => switch (message) {
  '当前是开发构建，无法自动判断版本新旧' ||
  'Version comparison is unavailable for development builds' ||
  'Development builds cannot compare release versions automatically' =>
    strings.currentlyBuildingBeingDevelopedAndVersion,
  '当前已是最新版本' ||
  'You are running the latest version' => strings.currentVersionLatest,
  '当前系统或架构暂无自动更新包' ||
  'No update package is available for this platform or architecture' ||
  'No automatic update package is available for this platform or architecture' =>
    strings.currentSystemOrArchitectureHasNot,
  '自动安装目前仅支持 OpenWrt' ||
  'Automatic installation is currently available on OpenWrt' =>
    strings.autoInstallationCurrentlyOnlySupportsOpenwrt,
  '未找到 opkg，无法自动安装' || 'Automatic installation requires opkg' =>
    strings.okgNotFoundCannotAutomaticallyInstall,
  '最新版本缺少当前架构的 OpenWrt IPK' ||
  'The latest release has no OpenWrt IPK for this architecture' =>
    strings.openwrtIpkOfLatestVersionMissing,
  '最新发布未标记为内嵌核心整包，禁止在线安装' ||
  'The release is missing the embedded-core package marker required for online installation' =>
    strings.latestReleaseNotMarkedAsEmbedded,
  '最新整包缺少有效的 SHA-256，禁止在线安装' ||
  'The update requires a valid SHA-256 checksum' =>
    strings.latestPackageLacksValidSha256,
  '最新整包的大小或下载地址无效，禁止在线安装' ||
  'The update package has an invalid size or download URL' =>
    strings.sizeOrDownloadAddressOfLatest,
  '发现新版本，可以自动更新' || 'A new version is available for automatic installation' =>
    strings.newVersionFoundCanBeAutomatically,
  '自动更新需要通过安装包安装 Ackwrap 系统服务' ||
  'Automatic updates require a package-managed Ackwrap system service' =>
    strings.updateRequiresManagedService,
  '无法验证发布包信息' || 'The release package metadata could not be verified' =>
    strings.updateInvalidPackage,
  '系统安装器不可用' || 'The system package installer is unavailable' =>
    strings.updateMissingInstaller,
  '更新正在安装，请稍候' || 'An update is being installed. Please wait' =>
    strings.updateBeingInstalledWait,
  '上次更新安装失败' ||
  'The previous update failed to install' ||
  'The previous update failed' => strings.lastUpdateInstallationFailed,
  '移动端不支持自动更新，请从 GitHub Releases 安装最新安装包' ||
  '移动端不支持自动更新；请从 GitHub Releases 安装最新安装包' ||
  'Automatic updates are unavailable on mobile; install the latest package from GitHub Releases' ||
  'Automatic updates are unavailable on mobile; install the latest package from GitHub Releases.' =>
    desktopLocale.languageCode == 'zh'
        ? '移动端不支持自动更新，请从 GitHub Releases 安装最新安装包'
        : 'Automatic updates are unavailable on mobile; install the latest package from GitHub Releases.',
  _ => null,
};

// Installation logs are read-only diagnostics; preserve the allowed lines.
const _installMilestones = {
  '开始检查更新版本',
  'Start checking for updates',
  'Downloading the system update package',
  'Update package size and SHA-256 verified',
  'Android system installer opened',
  '已调起 Android 系统安装器',
  '更新包下载完成，大小、SHA-256 和内嵌核心包标记校验通过',
  'Update package download complete, size, SHA-256 and embedded core package tag check',
  '后台安装进程已启动',
  'Backstage installation process initiated',
  '已检测到 nohup',
  'Nohup detected',
  '未检测到 nohup，开始执行 opkg update',
  'Nohup detected, start opkg update',
  '软件索引刷新完成，开始安装 coreutils-nohup',
  'Software indexing finished and installation of coreutils-nohup started',
  'coreutils-nohup 安装完成',
  'coreutils-nohup installed',
  '安装脚本已启动',
  'Installation script started',
  'Waiting for the system installer',
  'System installer is still running',
  '开始执行 opkg install',
  'Running opkg install',
  '安装完成',
  'Installation complete',
  'Could not reopen the Ackwrap panel. Open it from the application menu.',
};
final _installTimestamp = RegExp(
  r'^\[\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:[+-]\d{2}:?\d{2})\] ',
);
final _installExit = RegExp(
  r'^(?:安装失败，退出码|Installation failed with exit code): [0-9]{1,3}$',
);

String _safeInstallLog(String value) {
  const maxLength = 64 * 1024;
  final clipped = value.length > maxLength;
  final text = clipped ? value.substring(value.length - maxLength) : value;
  final visible = <String>[];
  var hidden = clipped;
  for (final line in const LineSplitter().convert(text)) {
    final prefix = _installTimestamp.firstMatch(line);
    if (prefix != null) {
      final stage = line.substring(prefix.end);
      if (_installMilestones.contains(stage) || _installExit.hasMatch(stage)) {
        visible.add(line);
        continue;
      }
    }
    hidden |= line.trim().isNotEmpty;
  }
  return [
    ...visible.skip(visible.length > 64 ? visible.length - 64 : 0),
    if (hidden || visible.length > 64)
      strings.partiallyInstalledLogHiddenViewFull,
  ].join('\n');
}
