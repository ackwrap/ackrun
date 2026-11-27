part of 'desktop_settings_api.dart';

enum NetworkOption {
  dnsmasq('dnsmasq_takeover_enabled'),
  ping('real_ip_ping_bypass_enabled'),
  protection('enabled');

  const NetworkOption(this.field);
  final String field;
}

enum NetworkCoreStatus {
  noConfig('no_config'),
  stopped('stopped'),
  starting('starting'),
  running('running'),
  stopping('stopping'),
  error('error'),
  notInstalled('not_installed');

  const NetworkCoreStatus(this.wire);
  final String wire;

  static NetworkCoreStatus? parse(Object? wire) =>
      values.where((status) => status.wire == wire).firstOrNull;

  bool get transitioning => this == starting || this == stopping;
  bool get permitsChanges =>
      this == stopped || this == noConfig || this == error;

  String get label => switch (this) {
    noConfig => strings.noConfiguration,
    stopped => strings.stopped,
    starting => strings.starting,
    running => strings.running,
    stopping => strings.stopping,
    error => strings.error,
    notInstalled => strings.notInstalled,
  };
}

enum LocalTrafficProtectionState {
  unsupported,
  disabled,
  protected,
  blocking,
  paused,
  error;

  const LocalTrafficProtectionState();

  String get label => switch (this) {
    unsupported => strings.currentBackendNotSupported,
    disabled => strings.unopened,
    protected => strings.systemBlockingRulesVerified,
    blocking => strings.blockingWhileCoreRecovers,
    paused => strings.protectionPausedAfterManualStop,
    error => strings.verificationFailed,
  };
}

typedef LocalTrafficProtection = ({
  bool supported,
  bool enabled,
  bool canEnable,
  LocalTrafficProtectionState state,
});

const _localTrafficPath = ['settings', 'local-traffic-protection'];

typedef NetworkPreferences = ({
  bool dnsmasqEnabled,
  bool dnsmasqSupported,
  bool pingEnabled,
  bool openWrtRulesActive,
});

typedef NetworkCheck = ({String label, bool isError});
typedef NetworkObservation = ({
  NetworkCheck tun,
  NetworkCheck? dnsmasq,
  NetworkCheck? systemDns,
});

/// Configured modes and backend-observed state are separate; neither implies
/// that real LAN traffic was tested.
class NetworkSnapshot {
  const NetworkSnapshot({
    required this.preferences,
    required this.inbound,
    required this.proxy,
    required this.coreStatus,
    required this.observation,
    required this.platform,
    required this.protection,
  });

  final NetworkPreferences preferences;
  final String inbound, proxy;
  final NetworkCoreStatus? coreStatus;
  final NetworkObservation? observation;
  final String? platform;
  final LocalTrafficProtection? protection;

  bool get isOpenWrt =>
      (platform == 'linux' || platform == null) && preferences.dnsmasqSupported;

  bool allowsChange(NetworkOption option, bool enabled) {
    if (option == NetworkOption.protection) {
      final local = protection;
      return local?.supported == true &&
          (enabled
              ? local!.canEnable
              : local!.enabled ||
                    local.state == LocalTrafficProtectionState.error);
    }
    if (coreStatus?.permitsChanges != true || preferences.openWrtRulesActive) {
      return false;
    }
    return switch (option) {
      NetworkOption.dnsmasq => isOpenWrt,
      NetworkOption.ping => true,
      NetworkOption.protection => false,
    };
  }

  bool sameSettingsAs(NetworkSnapshot other) =>
      coreStatus == other.coreStatus &&
      inbound == other.inbound &&
      proxy == other.proxy &&
      platform == other.platform &&
      preferences == other.preferences &&
      protection == other.protection;

  bool confirms(NetworkOption option, bool enabled) => switch (option) {
    NetworkOption.dnsmasq => preferences.dnsmasqEnabled == enabled,
    NetworkOption.ping => preferences.pingEnabled == enabled,
    NetworkOption.protection =>
      protection?.enabled == enabled &&
          (enabled
              ? protection?.state == LocalTrafficProtectionState.protected
              : protection?.state == LocalTrafficProtectionState.disabled),
  };
}

extension NetworkSettingsApi on DesktopSettingsApi {
  Future<NetworkCoreStatus?> getNetworkCoreStatus() async =>
      (await _networkRuntime()).status;

  Future<({NetworkCoreStatus? status, String? platform})>
  _networkRuntime() async {
    final response = await _request('GET', const ['runtime']);
    if (response case {'status': final String status}) {
      final platform = response['platform'];
      return (
        status: NetworkCoreStatus.parse(status),
        platform: platform is String ? platform : null,
      );
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<NetworkSnapshot> getNetworkSnapshot() async {
    final (general, inbound, proxy, runtime, observation, protection) = await (
      _request('GET', const ['settings', 'general']),
      _request('GET', const ['settings', 'inbound-mode']),
      _request('GET', const ['settings', 'proxy-mode']),
      _networkRuntime(),
      _observeNetwork(),
      _observeLocalProtection(),
    ).wait;
    if (general case {
      'dnsmasq_takeover_enabled': final bool dnsmasq,
      'dnsmasq_takeover_supported': final bool canTakeOver,
      'real_ip_ping_bypass_enabled': final bool ping,
    }) {
      if ((inbound, proxy) case (
        {'mode': final String inboundMode},
        {'mode': final String proxyMode},
      )) {
        return NetworkSnapshot(
          preferences: (
            dnsmasqEnabled: dnsmasq,
            dnsmasqSupported: canTakeOver,
            pingEnabled: ping,
            openWrtRulesActive:
                general['device_protection_status'] == 'protected',
          ),
          inbound: inboundMode,
          proxy: proxyMode,
          coreStatus: runtime.status,
          observation: observation,
          platform: runtime.platform,
          protection: protection,
        );
      }
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<void> setNetworkOption(NetworkOption option, bool enabled) async {
    if (option == NetworkOption.protection) {
      _parseLocalProtection(
        await _request('PUT', _localTrafficPath, body: {'enabled': enabled}),
      );
      return;
    }
    final result = await _request(
      'PUT',
      const ['settings', 'general'],
      body: {option.field: enabled},
    );
    if (result case {'success': true}) return;
    throw DesktopSettingsApi._invalid;
  }

  Future<LocalTrafficProtection?> _observeLocalProtection() async {
    try {
      return _parseLocalProtection(await _request('GET', _localTrafficPath));
    } catch (_) {
      // Older backends do not provide a local protection API.
      return null;
    }
  }

  LocalTrafficProtection _parseLocalProtection(Object? response) {
    if (response case {
      'supported': final bool supported,
      'enabled': final bool enabled,
      'can_enable': final bool canEnable,
      'status': final String status,
    }) {
      final state = LocalTrafficProtectionState.values
          .where((value) => value.name == status)
          .firstOrNull;
      if (state != null) {
        return (
          supported: supported,
          enabled: enabled,
          canEnable: canEnable,
          state: state,
        );
      }
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<NetworkObservation?> _observeNetwork() async {
    try {
      final data = await _request('GET', const ['runtime', 'network']);
      if (data case {
        'tun': {'status': final String tun, 'message': final String tunMessage},
      }) {
        return (
          tun: _networkCheck(tun, tunMessage, dnsmasq: false),
          dnsmasq: switch (data['dnsmasq']) {
            {'status': final String status, 'message': final String message} =>
              _networkCheck(status, message, dnsmasq: true),
            _ => null,
          },
          systemDns: switch (data['system_dns']) {
            {'status': 'verified'} => (
              label: strings.localTunDnsVerified,
              isError: false,
            ),
            {'status': 'inactive'} => (
              label: strings.localDnsNotTakenOver,
              isError: false,
            ),
            {'status': 'error'} => (
              label: strings.localTunDnsUnverified,
              isError: true,
            ),
            _ => null,
          },
        );
      }
    } catch (_) {
      // The observation is optional; a missing route cannot confirm takeover.
    }
    return null;
  }

  static NetworkCheck _networkCheck(
    String status,
    String message, {
    required bool dnsmasq,
  }) {
    if (!dnsmasq && status == 'verified' && message == '本机 TUN 接口和配置地址已核验') {
      return (label: strings.tunInterfaceMatchesConfiguration, isError: false);
    }
    // Only fixed backend messages are safe to show. Never echo raw firewall
    // errors, device addresses, interface names, or request details.
    final fallback = switch (status) {
      'inactive' =>
        dnsmasq
            ? strings.currentInstanceDidNotTakeOver
            : strings.currentInstanceDoesNotHaveTun,
      'verified' =>
        dnsmasq
            ? strings.backendVerifiedDnsmasqForwardingConfiguration
            : strings.tunCheckPass,
      'error' =>
        dnsmasq
            ? strings.unableToConfirmDnsmasqTakeover
            : strings.unableToConfirmTunTakeover,
      _ => strings.networkNotVerified,
    };
    const safeLabels = {
      'unknown': {
        '核心未就绪',
        '当前 TUN 没有可核验的自动接管记录',
        '当前平台不能核验 dnsmasq 转发设置',
        '核心在核验期间已切换，请重新核验',
        '无法读取当前 TUN 接管状态',
        '当前平台不能核验 OpenWrt TUN 接管',
      },
      'error': {
        'dnsmasq 未运行或转发设置已变更，无法确认接管',
        'TUN 策略规则或重定向表与启动记录不一致',
        'TUN 接口不存在或未启用',
        'TUN 接口未启用或地址与运行配置不一致',
      },
      'verified': {'dnsmasq 运行中，转发配置与接管记录一致', '内核策略规则与重定向表归属已核验'},
    };
    return (
      label: safeLabels[status]?.contains(message) == true ? message : fallback,
      isError: status == 'error',
    );
  }
}
