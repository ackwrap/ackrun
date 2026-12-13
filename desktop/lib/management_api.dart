import 'config_preview_values.dart';

class TrafficSample {
  const TrafficSample({required this.up, required this.down});

  final int up;
  final int down;
}

class DashboardUsage {
  const DashboardUsage({
    required this.monthlyBytes,
    required this.subscriptionBytes,
    required this.expiredCount,
    required this.nextExpiry,
    required this.recordingError,
    this.nextExpiryName,
  });

  final int monthlyBytes;
  final int? subscriptionBytes;
  final int expiredCount;
  final DateTime? nextExpiry;
  final String? nextExpiryName;
  final bool recordingError;
}

class DesktopFlow {
  const DesktopFlow({
    required this.id,
    required this.source,
    required this.target,
    required this.outbound,
    required this.uploadBytes,
    required this.downloadBytes,
    this.startedAt,
    this.rule = '',
    this.host = '',
    this.destinationIP = '',
    this.sourceIP = '',
    this.processName = '',
  });

  final String id, source, target, outbound;
  final int uploadBytes, downloadBytes;
  final DateTime? startedAt;
  final String rule, host, destinationIP, sourceIP, processName;
}

class TrafficInsightExit {
  const TrafficInsightExit({
    required this.outbound,
    required this.direction,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.connections,
  });

  final String outbound, direction;
  final int uploadBytes, downloadBytes, connections;
}

class TrafficInsightMatch {
  const TrafficInsightMatch({
    required this.rule,
    required this.outbound,
    required this.direction,
    required this.chain,
    required this.atMs,
  });

  final String rule, outbound, direction;
  final List<String> chain;
  final int atMs;
}

class TrafficInsightRow {
  const TrafficInsightRow({
    required this.key,
    required this.label,
    required this.dimension,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.connections,
    required this.activeConnections,
    required this.blockedCount,
    required this.lastSeenAtMs,
    required this.exits,
    this.latestMatch,
    this.sampleDomain = '',
    this.sampleIP = '',
    this.sampleProcess = '',
    this.sampleSourceIP = '',
  });

  final String key, label, dimension;
  final int uploadBytes, downloadBytes, connections, activeConnections;
  final int blockedCount, lastSeenAtMs;
  final List<TrafficInsightExit> exits;
  final TrafficInsightMatch? latestMatch;
  final String sampleDomain, sampleIP, sampleProcess, sampleSourceIP;
}

class TrafficInsightsSummary {
  const TrafficInsightsSummary({
    required this.totalUploadBytes,
    required this.totalDownloadBytes,
    required this.totalConnections,
    required this.activeConnections,
    required this.blockedConnections,
    required this.proxyBytes,
    required this.directBytes,
    required this.evicted,
  });

  final int totalUploadBytes, totalDownloadBytes, totalConnections;
  final int activeConnections, blockedConnections, proxyBytes, directBytes;
  final bool evicted;
}

class TrafficInsightsSnapshot {
  const TrafficInsightsSnapshot({
    required this.coreRunning,
    required this.dimension,
    required this.direction,
    required this.summary,
    required this.rows,
  });

  final bool coreRunning;
  final String dimension, direction;
  final TrafficInsightsSummary summary;
  final List<TrafficInsightRow> rows;
}

class DashboardConnections {
  const DashboardConnections({
    required this.activeCount,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.memoryBytes,
    required this.flows,
  });

  static const flowLimit = 200;

  final int activeCount, uploadBytes, downloadBytes;
  final int? memoryBytes;
  final List<DesktopFlow> flows;
}

class DesktopSubscription {
  const DesktopSubscription({
    required this.id,
    required this.name,
    this.syncStatus = 'idle',
    this.nodeCount = 0,
    this.syncProgress = 0,
    this.lastSync,
    this.isManual = false,
  });

  final int id;
  final String name;
  final String syncStatus;
  final int nodeCount;

  /// A percentage on the backend's 0–100 scale.
  final double syncProgress;
  final DateTime? lastSync;
  final bool isManual;
}

class DesktopNode {
  const DesktopNode({
    this.id,
    required this.uid,
    required this.name,
    required this.protocol,
    this.source = '',
    this.enabled = true,
    this.preferred = false,
    this.latencyMs,
  });

  final int? id;
  final String uid;
  final String name;
  final String protocol;
  final String source;
  final bool enabled;
  final bool preferred;
  final int? latencyMs;
}

class DesktopNodePage {
  const DesktopNodePage({required this.items, required this.total});

  final List<DesktopNode> items;
  final int total;
}

class NodeImportPreview {
  const NodeImportPreview({required this.items});

  final List<({String name, String protocol})> items;
  int get count => items.length;
}

typedef NodeImportResult = ({
  int imported,
  int subscriptionId,
  bool hasWarning,
});

class DesktopConfigFile {
  const DesktopConfigFile({
    required this.name,
    this.active = false,
    this.sizeBytes = 0,
    this.updatedAt,
  });

  final String name;
  final bool active;
  final int sizeBytes;
  final DateTime? updatedAt;
}

// The backup index is regenerated on every read, so its row ID is not stable.
typedef DesktopConfigBackup = ({
  String configName,
  String fileName,
  int sizeBytes,
  DateTime createdAt,
});

abstract interface class DashboardApi {
  Stream<TrafficSample> traffic();
  Future<String> getProxyMode();
  Future<String> getInboundMode();
  Future<DashboardUsage> getUsage();
  Future<DashboardConnections> getConnections();
}

abstract interface class LibraryApi {
  Future<List<DesktopSubscription>> listSubscriptions();
  Future<void> saveSubscription({
    DesktopSubscription? existing,
    required String name,
    String? url,
  });
  Future<void> syncSubscriptions({int? id});
  Future<void> deleteSubscription(int id);
  Future<void> clearLocalSubscription(int id);
  Future<DesktopNodePage> listNodes({
    String keyword = '',
    int offset = 0,
    int limit = 50,
  });
  Future<void> setNodeEnabled(String uid, bool value, {int? id});
  Future<void> setNodePreferred(String uid, bool value, {int? id});
  Future<int?> testNode(String uid);
  Future<NodeImportPreview> previewNodeImport(String content);
  Future<NodeImportResult> importNodes(String content);
}

abstract interface class ModeSettingsApi {
  Future<void> setProxyMode(String mode);
  Future<void> setInboundMode(String mode);
}

const configLogLevels = [
  'trace',
  'debug',
  'info',
  'warn',
  'error',
  'fatal',
  'panic',
];

typedef ConfigGenerationDefaults = ({
  String? outbound,
  int? mixedPort,
  String? logLevel,
  String? tunIpv4,
  String? tunIpv6,
});

enum ConfigModule {
  log,
  inbounds,
  outbounds,
  endpoints,
  routingRules,
  ruleSets,
  dnsServers,
  dnsRules,
  ntp,
  experimental,
}

/// Read-only details of the validated candidate for local preview and copy.
class ConfigGenerationPreview {
  ConfigGenerationPreview(
    Map<String, Object?> config, {
    String? managementToken,
  }) : config = configPreviewValues(config, managementToken: managementToken);

  final Map<String, Object?> config;

  late final counts = Map<ConfigModule, int>.unmodifiable({
    for (final module in ConfigModule.values)
      module: switch (moduleData(module)) {
        List<Object?> values => values.length,
        Map<String, Object?> values =>
          module == ConfigModule.experimental ? values.length : 1,
        _ => 0,
      },
  });

  Object? moduleData(ConfigModule module) => switch (module) {
    ConfigModule.routingRules => _field('route', 'rules'),
    ConfigModule.ruleSets => _field('route', 'rule_set'),
    ConfigModule.dnsServers => _field('dns', 'servers'),
    ConfigModule.dnsRules => _field('dns', 'rules'),
    _ => config[module.name],
  };

  Object? _field(String section, String key) => switch (config[section]) {
    final Map<String, Object?> value => value[key],
    _ => null,
  };

  String? get logLevel => switch (_field('log', 'level')) {
    final String level when configLogLevels.contains(level) => level,
    _ => null,
  };
}

abstract interface class DesktopConfigApi implements ModeSettingsApi {
  Future<List<DesktopConfigFile>> listConfigFiles();
  Future<String> getProxyMode();
  Future<String> getInboundMode();
  Future<void> selectConfig(String name);
  Future<ConfigGenerationDefaults> getGenerationDefaults();
  Future<ConfigGenerationPreview> generateConfiguration({
    int? mixedPort,
    String? outbound,
    String? logLevel,
    String? tunIpv4,
    String? tunIpv6,
  });
  Future<void> saveGeneratedConfig(String name);
  Future<void> backupConfig();
  Future<void> generateDefaultConfig();
  Future<List<DesktopConfigBackup>> listConfigBackups();
  Future<void> restoreLatestConfigBackup();
}
