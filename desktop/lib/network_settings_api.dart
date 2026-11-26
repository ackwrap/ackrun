part of 'desktop_settings_api.dart';

enum NetworkOption {
  dnsmasq('dnsmasq_takeover_enabled'),
  ping('real_ip_ping_bypass_enabled'),
  protection('device_protection_enabled');

  const NetworkOption(this.field);
  final String field;
}

enum NetworkCoreStatus {
  noConfig('no_config', '无配置'),
  stopped('stopped', '已停止'),
  starting('starting', '启动中'),
  running('running', '运行中'),
  stopping('stopping', '停止中'),
  error('error', '异常'),
  notInstalled('not_installed', '未安装');

  const NetworkCoreStatus(this.wire, this.label);
  final String wire, label;

  static NetworkCoreStatus? parse(Object? wire) =>
      values.where((status) => status.wire == wire).firstOrNull;

  bool get transitioning => this == starting || this == stopping;
  bool get permitsChanges =>
      this == stopped || this == noConfig || this == error;
}

enum DeviceProtectionStatus {
  disabled('未开启'),
  protected('常驻规则已核验'),
  blocked('外网阻断规则已核验'),
  error('核验异常');

  const DeviceProtectionStatus(this.label);
  final String label;
}

typedef NetworkPreferences = ({
  bool dnsmasqEnabled,
  bool dnsmasqSupported,
  bool pingEnabled,
  bool protectionEnabled,
  bool protectionSupported,
  DeviceProtectionStatus protectionStatus,
  int protectionCount,
});

extension on NetworkPreferences {
  bool valueOf(NetworkOption option) => switch (option) {
    NetworkOption.dnsmasq => dnsmasqEnabled,
    NetworkOption.ping => pingEnabled,
    NetworkOption.protection => protectionEnabled,
  };
}

typedef NetworkCheck = ({String label, bool isError});
typedef NetworkObservation = ({NetworkCheck tun, NetworkCheck dnsmasq});

/// Configured modes and backend-observed state are separate; neither implies
/// that real LAN traffic was tested.
class NetworkSnapshot {
  const NetworkSnapshot({
    required this.preferences,
    required this.inbound,
    required this.proxy,
    required this.coreStatus,
    required this.observation,
  });

  final NetworkPreferences preferences;
  final String inbound, proxy;
  final NetworkCoreStatus? coreStatus;
  final NetworkObservation? observation;

  bool get hasProtectionMode =>
      proxy == 'rule' && (inbound == 'tun' || inbound == 'tun_mixed');

  bool allowsChange(NetworkOption option, bool enabled) {
    if (coreStatus?.permitsChanges != true ||
        preferences.protectionStatus == DeviceProtectionStatus.protected) {
      return false;
    }
    return switch (option) {
      NetworkOption.dnsmasq => preferences.dnsmasqSupported,
      NetworkOption.ping => true,
      NetworkOption.protection =>
        !enabled || (preferences.protectionSupported && hasProtectionMode),
    };
  }

  bool sameSettingsAs(NetworkSnapshot other) =>
      coreStatus == other.coreStatus &&
      inbound == other.inbound &&
      proxy == other.proxy &&
      preferences == other.preferences;

  bool confirms(NetworkOption option, bool enabled) {
    if (preferences.valueOf(option) != enabled) return false;
    if (option != NetworkOption.protection) return true;
    return enabled
        ? switch (preferences.protectionStatus) {
            DeviceProtectionStatus.protected ||
            DeviceProtectionStatus.blocked => true,
            _ => false,
          }
        : preferences.protectionStatus == DeviceProtectionStatus.disabled;
  }
}

extension NetworkSettingsApi on DesktopSettingsApi {
  Future<NetworkCoreStatus?> getNetworkCoreStatus() async {
    if (await _request('GET', const ['runtime']) case {
      'status': final String status,
    }) {
      return NetworkCoreStatus.parse(status);
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<NetworkSnapshot> getNetworkSnapshot() async {
    final (general, inbound, proxy, core, observation) = await (
      _request('GET', const ['settings', 'general']),
      _request('GET', const ['settings', 'inbound-mode']),
      _request('GET', const ['settings', 'proxy-mode']),
      getNetworkCoreStatus(),
      _observeNetwork(),
    ).wait;
    if (general case {
      'dnsmasq_takeover_enabled': final bool dnsmasq,
      'dnsmasq_takeover_supported': final bool canTakeOver,
      'real_ip_ping_bypass_enabled': final bool ping,
      'device_protection_enabled': final bool enabled,
      'device_protection_supported': final bool supported,
      'device_protection_status': final String status,
      'device_protection_count': final int count,
    } when count >= 0) {
      final protection = DeviceProtectionStatus.values
          .where((value) => value.name == status)
          .firstOrNull;
      if ((inbound, proxy) case (
        {'mode': final String inboundMode},
        {'mode': final String proxyMode},
      ) when protection != null) {
        return NetworkSnapshot(
          preferences: (
            dnsmasqEnabled: dnsmasq,
            dnsmasqSupported: canTakeOver,
            pingEnabled: ping,
            protectionEnabled: enabled,
            protectionSupported: supported,
            protectionStatus: protection,
            protectionCount: count,
          ),
          inbound: inboundMode,
          proxy: proxyMode,
          coreStatus: core,
          observation: observation,
        );
      }
    }
    throw DesktopSettingsApi._invalid;
  }

  Future<void> setNetworkOption(NetworkOption option, bool enabled) async {
    final result = await _request(
      'PUT',
      const ['settings', 'general'],
      body: {option.field: enabled},
    );
    if (result case {'success': true}) return;
    throw DesktopSettingsApi._invalid;
  }

  Future<NetworkObservation?> _observeNetwork() async {
    try {
      if (await _request('GET', const ['runtime', 'network']) case {
        'tun': {'status': final String tun, 'message': final String tunMessage},
        'dnsmasq': {
          'status': final String dnsmasq,
          'message': final String dnsmasqMessage,
        },
      }) {
        return (
          tun: _networkCheck(tun, tunMessage, dnsmasq: false),
          dnsmasq: _networkCheck(dnsmasq, dnsmasqMessage, dnsmasq: true),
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
    // Only fixed backend messages are safe to show. Never echo raw firewall
    // errors, device addresses, interface names, or request details.
    final fallback = switch (status) {
      'inactive' => dnsmasq ? '当前实例未接管 dnsmasq' : '当前实例没有 TUN 入站',
      'verified' => dnsmasq ? '后端已核验 dnsmasq 转发配置' : '后端已核验 TUN 接管',
      'error' => dnsmasq ? '无法确认 dnsmasq 接管' : '无法确认 TUN 接管',
      _ => '未核验，可刷新网络状态',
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
      },
      'verified': {'dnsmasq 运行中，转发配置与接管记录一致', '内核策略规则与重定向表归属已核验'},
    };
    return (
      label: safeLabels[status]?.contains(message) == true ? message : fallback,
      isError: status == 'error',
    );
  }
}
