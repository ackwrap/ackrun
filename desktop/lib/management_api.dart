class TrafficSample {
  const TrafficSample({required this.up, required this.down});

  final int up;
  final int down;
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
    required this.uid,
    required this.name,
    required this.protocol,
    this.source = '',
    this.enabled = true,
    this.preferred = false,
    this.latencyMs,
  });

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
  const NodeImportPreview({required this.count, required this.names});

  final int count;
  final List<String> names;
}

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

abstract interface class DashboardApi {
  Stream<TrafficSample> traffic();
  Future<String> getProxyMode();
  Future<String> getInboundMode();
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
  Future<DesktopNodePage> listNodes({
    String keyword = '',
    int offset = 0,
    int limit = 50,
  });
  Future<void> setNodeEnabled(String uid, bool value);
  Future<void> setNodePreferred(String uid, bool value);
  Future<int?> testNode(String uid);
  Future<NodeImportPreview> previewNodeImport(String content);
  Future<int> importNodes(String content);
}

abstract interface class DesktopConfigApi {
  Future<List<DesktopConfigFile>> listConfigFiles();
  Future<String> getProxyMode();
  Future<String> getInboundMode();
  Future<void> setProxyMode(String mode);
  Future<void> setInboundMode(String mode);
  Future<void> selectConfig(String name);
  Future<void> generateConfiguration({int? mixedPort});
  Future<void> saveGeneratedConfig(String name);
  Future<void> backupConfig();
}
