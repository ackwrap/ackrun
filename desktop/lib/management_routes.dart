import 'l10n/desktop_language.dart';

enum ManagementWire {
  json,
  noContent,
  content,
  websocket,
  jsonOrWebSocket,
  upload,
  download,
}

/// The method/path contract of Ackwrap's `/api/v1` management surface.
/// `management_routes_test.dart` checks this against the Go registrations.
enum ManagementRoute {
  getAiStatus('GET', 'ai/status'),
  postAiWorkspace('POST', 'ai/workspace'),
  postAiSwitch('POST', 'ai/gateway/switch'),
  getAiHistory('GET', 'ai/history'),
  getAiQuotas('GET', 'ai/quotas'),
  getAiModels('GET', 'ai/models'),
  postAiTestProvider('POST', 'ai/providers/test'),
  postAiStart('POST', 'ai/gateway/start'),
  postAiStop('POST', 'ai/gateway/stop'),
  getRuntime('GET', 'runtime'),
  getRuntimeSummary('GET', 'runtime/summary'),
  getRuntimeNetwork('GET', 'runtime/network'),
  postRuntimeNetworkCheckup('POST', 'runtime/network-checkup'),
  getRuntimeTrafficInsights('GET', 'runtime/traffic-insights'),
  deleteRuntimeTrafficInsights('DELETE', 'runtime/traffic-insights'),
  getInstallerSingBox('GET', 'installer/sing-box'),
  postInstallerSingBoxInstall('POST', 'installer/sing-box/install'),
  getConfigStatus('GET', 'config/status'),
  getConfigFiles('GET', 'config/files'),
  getConfigBackups('GET', 'config/backups'),
  putConfigActive('PUT', 'config/active'),
  postConfigDefault('POST', 'config/default'),
  postConfigRulesUpdate('POST', 'config/rules/update'),
  postConfigBackup('POST', 'config/backup'),
  postConfigRestore('POST', 'config/restore'),
  postCoreStart('POST', 'core/start'),
  postCoreStop('POST', 'core/stop'),
  postCoreRestart('POST', 'core/restart'),
  postCoreReloadConfig('POST', 'core/reload-config'),
  getLocalTrafficProtection('GET', 'settings/local-traffic-protection'),
  putLocalTrafficProtection('PUT', 'settings/local-traffic-protection'),
  getAckTier('GET', 'acktier'),
  postAckTierStart('POST', 'acktier/start'),
  postAckTierStop('POST', 'acktier/stop'),
  getAckTierOverview('GET', 'acktier/overview'),
  getAckTierPreferences('GET', 'acktier/preferences'),
  putAckTierPreferences('PUT', 'acktier/preferences'),
  putAckTierTransportListeners('PUT', 'acktier/transport-listeners'),
  deleteAckTierEnrollment('DELETE', 'acktier/enrollment'),
  postAckTierRestart('POST', 'acktier/restart'),
  postAckTierP2PInit('POST', 'acktier/p2p/init'),
  postAckTierP2PJoin('POST', 'acktier/p2p/join'),
  postAckTierP2PResume('POST', 'acktier/p2p/resume'),
  postAckTierP2PInvite('POST', 'acktier/p2p/invite'),
  postAckTierP2PApprove('POST', 'acktier/p2p/approve'),
  postAckTierP2PRevoke('POST', 'acktier/p2p/revoke'),
  postAckTierP2PRecoveryExport('POST', 'acktier/p2p/recovery/export'),
  postAckTierP2PRecoveryImport('POST', 'acktier/p2p/recovery/import'),
  deleteAckTierP2PEnrollment('DELETE', 'acktier/p2p/enrollment'),
  getAckTierP2PPolicy('GET', 'acktier/p2p/policy'),
  putAckTierP2PPolicy('PUT', 'acktier/p2p/policy'),
  putAckTierPeerTransport('PUT', 'acktier/peer-transport'),
  putAckTierPeerRelay('PUT', 'acktier/peer-relay'),
  putAckTierTrust('PUT', 'acktier/trust'),
  postAckTierPing('POST', 'acktier/ping'),
  postAckTierNetCheck('POST', 'acktier/netcheck'),
  getAckTierDns('GET', 'acktier/dns'),
  postAckTierNetworkChange('POST', 'acktier/network-change'),
  getAckTierLogs('GET', 'acktier/logs'),
  getAckTierTrustedNode('GET', 'acktier/trusted-node'),
  postAckTierTrustedNodePair('POST', 'acktier/trusted-node/pair'),
  putAckTierTrustedNodePolicy('PUT', 'acktier/trusted-node/policy'),
  postAckTierTrustedNodeMembersPrepare(
    'POST',
    'acktier/trusted-node/members/prepare',
  ),
  postAckTierTrustedNodeRenew('POST', 'acktier/trusted-node/renew'),
  getAckTierTrustedNodeRequests('GET', 'acktier/trusted-node/requests'),
  deleteAckTierTrustedNodeRequest(
    'DELETE',
    'acktier/trusted-node/requests/:key',
  ),
  getAckTierTrustedNodeNodes('GET', 'acktier/trusted-node/nodes'),
  getAckTierTrustedNodeKeys('GET', 'acktier/trusted-node/keys'),
  postAckTierTrustedNodeKeys('POST', 'acktier/trusted-node/keys'),
  postAckTierTrustedNodeKeysRevoke('POST', 'acktier/trusted-node/keys/revoke'),
  getAckTierCenter('GET', 'acktier/center'),
  getAckTierCenterRequests('GET', 'acktier/center/requests'),
  getAckTierCenterKeys('GET', 'acktier/center/keys'),
  postAckTierCenterKeys('POST', 'acktier/center/keys'),
  deleteAckTierCenterKey('DELETE', 'acktier/center/keys/:id'),
  getAckTierAuthorization('GET', 'acktier/center/authorization'),
  putAckTierAuthorization('PUT', 'acktier/center/authorization'),
  getAckTierPolicyActive('GET', 'acktier/center/policy/active'),
  postAckTierPolicyValidate('POST', 'acktier/center/policy/validate'),
  getAckTierPolicyDrafts('GET', 'acktier/center/policy/drafts'),
  postAckTierPolicyDrafts('POST', 'acktier/center/policy/drafts'),
  getAckTierPolicyDraft('GET', 'acktier/center/policy/drafts/:id'),
  putAckTierPolicyDraft('PUT', 'acktier/center/policy/drafts/:id'),
  deleteAckTierPolicyDraft('DELETE', 'acktier/center/policy/drafts/:id'),
  postAckTierPolicyAcl('POST', 'acktier/center/policy/drafts/:id/acl'),
  postAckTierPolicyMember('POST', 'acktier/center/policy/drafts/:id/members'),
  deleteAckTierPolicyMember(
    'DELETE',
    'acktier/center/policy/drafts/:id/members/:key',
  ),
  getAckTierPolicyExport(
    'GET',
    'acktier/center/policy/drafts/:id/export',
    ManagementWire.content,
  ),
  postAckTierPolicyPreview(
    'POST',
    'acktier/center/policy/authorization/preview',
  ),
  postAckTierPolicyPublish('POST', 'acktier/center/policy/authorization'),
  getAckTierPolicyHistory('GET', 'acktier/center/policy/authorization/history'),
  getAckTierPolicyVersion(
    'GET',
    'acktier/center/policy/authorization/history/:version',
  ),
  getSettingsCoreRestart('GET', 'settings/core-restart'),
  putSettingsCoreRestart('PUT', 'settings/core-restart'),
  getLogsCore('GET', 'logs/core'),
  deleteLogsCore('DELETE', 'logs/core'),
  getLogsTool('GET', 'logs/tool'),
  deleteLogsTool('DELETE', 'logs/tool'),
  getSettingsUpdate('GET', 'settings/update'),
  putSettingsUpdate('PUT', 'settings/update'),
  getAppUpdate('GET', 'app/update'),
  getAppUpdateStatus('GET', 'app/update/status'),
  postAppUpdate('POST', 'app/update'),
  getSettingsTrafficBypass('GET', 'settings/traffic-bypass'),
  putSettingsTrafficBypass('PUT', 'settings/traffic-bypass'),
  getSettingsLog('GET', 'settings/log'),
  putSettingsLog('PUT', 'settings/log'),
  getSettingsConnectivity('GET', 'settings/connectivity'),
  putSettingsConnectivity('PUT', 'settings/connectivity'),
  getSettingsConnectivityTargets('GET', 'settings/connectivity-targets'),
  postSettingsConnectivityTargets('POST', 'settings/connectivity-targets'),
  putSettingsConnectivityTargetsById(
    'PUT',
    'settings/connectivity-targets/:id',
  ),
  deleteSettingsConnectivityTargetsById(
    'DELETE',
    'settings/connectivity-targets/:id',
  ),
  getSettingsGeoipProviders('GET', 'settings/geoip-providers'),
  postSettingsGeoipProviders('POST', 'settings/geoip-providers'),
  putSettingsGeoipProvidersById('PUT', 'settings/geoip-providers/:id'),
  deleteSettingsGeoipProvidersById('DELETE', 'settings/geoip-providers/:id'),
  getSettingsNtp('GET', 'settings/ntp'),
  putSettingsNtp('PUT', 'settings/ntp'),
  getSettingsGeneral('GET', 'settings/general'),
  putSettingsGeneral('PUT', 'settings/general'),
  getSettingsLanguage('GET', 'settings/language'),
  putSettingsLanguage('PUT', 'settings/language'),
  getSettingsMixedInbound('GET', 'settings/mixed-inbound'),
  putSettingsMixedInbound('PUT', 'settings/mixed-inbound'),
  getSettingsDns('GET', 'settings/dns'),
  putSettingsDns('PUT', 'settings/dns'),
  getSettingsInboundMode('GET', 'settings/inbound-mode'),
  putSettingsInboundMode('PUT', 'settings/inbound-mode'),
  getSettingsProxyMode('GET', 'settings/proxy-mode'),
  putSettingsProxyMode('PUT', 'settings/proxy-mode'),
  getSettingsExperimental('GET', 'settings/experimental'),
  putSettingsExperimental('PUT', 'settings/experimental'),
  getSettingsNodeFilters('GET', 'settings/node-filters'),
  postSettingsNodeFilters('POST', 'settings/node-filters'),
  putSettingsNodeFiltersById('PUT', 'settings/node-filters/:id'),
  deleteSettingsNodeFiltersById('DELETE', 'settings/node-filters/:id'),
  getSubscriptions('GET', 'subscriptions'),
  getSubscriptionsUserAgents('GET', 'subscriptions/user-agents'),
  postSubscriptions('POST', 'subscriptions'),
  postSubscriptionsSync('POST', 'subscriptions/sync'),
  putSubscriptionsById('PUT', 'subscriptions/:id'),
  deleteSubscriptionsById('DELETE', 'subscriptions/:id'),
  postSubscriptionsByIdSync('POST', 'subscriptions/:id/sync'),
  getNodesFacets('GET', 'nodes/facets'),
  getNodes('GET', 'nodes'),
  getNodesByIdShare('GET', 'nodes/:id/share'),
  postNodesImportPreview('POST', 'nodes/import/preview'),
  postNodesImport('POST', 'nodes/import'),
  postNodesTcping('POST', 'nodes/tcping'),
  postNodesByUidExitIp('POST', 'nodes/:uid/exit-ip'),
  postNodesByUidTraceroute('POST', 'nodes/:uid/traceroute'),
  deleteNodesByUidTracerouteByTraceId(
    'DELETE',
    'nodes/:uid/traceroute/:traceID',
  ),
  postNodesAddEmoji('POST', 'nodes/add-emoji'),
  postNodesFlag('POST', 'nodes/flag'),
  postNodesFlags('POST', 'nodes/flags'),
  postNodesBatchRename('POST', 'nodes/batch-rename'),
  postNodesBatchDelete('POST', 'nodes/batch-delete'),
  putNodesByUidEnabled('PUT', 'nodes/:uid/enabled'),
  putNodesByUidPreferred('PUT', 'nodes/:uid/preferred'),
  getCollections('GET', 'collections'),
  postCollections('POST', 'collections'),
  postCollectionsReorder('POST', 'collections/reorder'),
  getCollectionsById('GET', 'collections/:id'),
  putCollectionsById('PUT', 'collections/:id'),
  deleteCollectionsById('DELETE', 'collections/:id'),
  putCollectionsByIdEnabled('PUT', 'collections/:id/enabled'),
  postCollectionsByIdTest('POST', 'collections/:id/test'),
  getConfigReconcile('GET', 'config/reconcile'),
  postConfigReconcile('POST', 'config/reconcile'),
  getConfigGenerate('GET', 'config/generate'),
  postConfigGenerate('POST', 'config/generate'),
  getConfigPreview('GET', 'config/preview'),
  postConfigApply('POST', 'config/apply'),
  getRules('GET', 'rules'),
  getRulesStrategies('GET', 'rules/strategies'),
  getRulesShare('GET', 'rules/share'),
  postRulesImport('POST', 'rules/import'),
  postRules('POST', 'rules'),
  getRulesSubscriptions('GET', 'rules/subscriptions'),
  postRulesSubscriptions('POST', 'rules/subscriptions'),
  postRulesSubscriptionsSync('POST', 'rules/subscriptions/sync'),
  getRulesSubscriptionsByIdContent(
    'GET',
    'rules/subscriptions/:id/content',
    ManagementWire.content,
  ),
  postRulesSubscriptionsByIdSync('POST', 'rules/subscriptions/:id/sync'),
  putRulesSubscriptionsById('PUT', 'rules/subscriptions/:id'),
  deleteRulesSubscriptionsById('DELETE', 'rules/subscriptions/:id'),
  getRulesGeo('GET', 'rules/geo'),
  getRulesGeoTags('GET', 'rules/geo/tags'),
  getRulesGeoDomains('GET', 'rules/geo/domains'),
  getRulesGeoLookup('GET', 'rules/geo/lookup'),
  getRulesGeoRuleSetsByTagContent(
    'GET',
    'rules/geo/rule-sets/:tag/content',
    ManagementWire.content,
  ),
  postRulesGeoSync('POST', 'rules/geo/sync'),
  putRulesGeoById('PUT', 'rules/geo/:id'),
  postRulesGeoByIdSync('POST', 'rules/geo/:id/sync'),
  postRulesReorder('POST', 'rules/reorder'),
  getRulesPreview('GET', 'rules/preview'),
  putRulesById('PUT', 'rules/:id'),
  deleteRulesById('DELETE', 'rules/:id'),
  getDnsServers('GET', 'dns/servers'),
  postDnsServers('POST', 'dns/servers'),
  postDnsServersReorder('POST', 'dns/servers/reorder'),
  getDnsServersById('GET', 'dns/servers/:id'),
  putDnsServersById('PUT', 'dns/servers/:id'),
  deleteDnsServersById('DELETE', 'dns/servers/:id'),
  getDnsHosts('GET', 'dns/hosts'),
  postDnsHosts('POST', 'dns/hosts'),
  getDnsHostsById('GET', 'dns/hosts/:id'),
  putDnsHostsById('PUT', 'dns/hosts/:id'),
  deleteDnsHostsById('DELETE', 'dns/hosts/:id'),
  getDnsRules('GET', 'dns/rules'),
  postDnsRules('POST', 'dns/rules'),
  postDnsRulesReorder('POST', 'dns/rules/reorder'),
  getDnsRulesById('GET', 'dns/rules/:id'),
  putDnsRulesById('PUT', 'dns/rules/:id'),
  deleteDnsRulesById('DELETE', 'dns/rules/:id'),
  getDnsGlobal('GET', 'dns/global'),
  putDnsGlobal('PUT', 'dns/global'),
  getNodeGroups('GET', 'node-groups'),
  postNodeGroups('POST', 'node-groups'),
  postNodeGroupsReorder('POST', 'node-groups/reorder'),
  postNodeGroupsBatchDelete('POST', 'node-groups/batch-delete'),
  getNodeGroupsPreview('GET', 'node-groups/preview'),
  postNodeGroupsQuickSetup('POST', 'node-groups/quick-setup'),
  getNodeGroupsById('GET', 'node-groups/:id'),
  putNodeGroupsById('PUT', 'node-groups/:id'),
  deleteNodeGroupsById('DELETE', 'node-groups/:id'),
  getRealtimeWs('GET', 'realtime/ws', ManagementWire.websocket),
  getClashTraffic('GET', 'clash/traffic', ManagementWire.websocket),
  getClashConnections(
    'GET',
    'clash/connections',
    ManagementWire.jsonOrWebSocket,
  ),
  getClashProxies('GET', 'clash/proxies'),
  getClashProxiesByName('GET', 'clash/proxies/*name'),
  putClashProxiesByName('PUT', 'clash/proxies/*name', ManagementWire.noContent),
  getClashGroupByName('GET', 'clash/group/*name'),
  getAdvancedNodeExposures('GET', 'advanced/node-exposures'),
  getAdvancedNodeExposuresByIdShare('GET', 'advanced/node-exposures/:id/share'),
  postAdvancedNodeExposures('POST', 'advanced/node-exposures'),
  putAdvancedNodeExposuresById('PUT', 'advanced/node-exposures/:id'),
  deleteAdvancedNodeExposuresById('DELETE', 'advanced/node-exposures/:id'),
  getAdvancedSshSettings('GET', 'advanced/ssh/settings'),
  putAdvancedSshSettings('PUT', 'advanced/ssh/settings'),
  getAdvancedSshHosts('GET', 'advanced/ssh/hosts'),
  postAdvancedSshHosts('POST', 'advanced/ssh/hosts'),
  postAdvancedSshHostsImport('POST', 'advanced/ssh/hosts/import'),
  postAdvancedSshHostsShare('POST', 'advanced/ssh/hosts/share'),
  getAdvancedSshHostsById('GET', 'advanced/ssh/hosts/:id'),
  putAdvancedSshHostsById('PUT', 'advanced/ssh/hosts/:id'),
  deleteAdvancedSshHostsById('DELETE', 'advanced/ssh/hosts/:id'),
  postAdvancedSshHostsByIdShare('POST', 'advanced/ssh/hosts/:id/share'),
  postAdvancedSshHostsByIdTest('POST', 'advanced/ssh/hosts/:id/test'),
  postAdvancedSshHostsByIdSingBoxInstall(
    'POST',
    'advanced/ssh/hosts/:id/sing-box/install',
  ),
  postAdvancedSshHostsByIdSingBoxDeploy(
    'POST',
    'advanced/ssh/hosts/:id/sing-box/deploy',
  ),
  postAdvancedSshHostsByIdSessions('POST', 'advanced/ssh/hosts/:id/sessions'),
  deleteAdvancedSshSessionsBySessionId(
    'DELETE',
    'advanced/ssh/sessions/:sessionID',
  ),
  getAdvancedSshSessionsBySessionIdMonitor(
    'GET',
    'advanced/ssh/sessions/:sessionID/monitor',
  ),
  getAdvancedSshSessionsBySessionIdDetails(
    'GET',
    'advanced/ssh/sessions/:sessionID/details',
  ),
  getAdvancedSshSessionsBySessionIdSftp(
    'GET',
    'advanced/ssh/sessions/:sessionID/sftp',
  ),
  postAdvancedSshSessionsBySessionIdSftpMkdir(
    'POST',
    'advanced/ssh/sessions/:sessionID/sftp/mkdir',
  ),
  postAdvancedSshSessionsBySessionIdSftpTouch(
    'POST',
    'advanced/ssh/sessions/:sessionID/sftp/touch',
  ),
  postAdvancedSshSessionsBySessionIdSftpRename(
    'POST',
    'advanced/ssh/sessions/:sessionID/sftp/rename',
  ),
  postAdvancedSshSessionsBySessionIdSftpCopy(
    'POST',
    'advanced/ssh/sessions/:sessionID/sftp/copy',
  ),
  getAdvancedSshSessionsBySessionIdSftpText(
    'GET',
    'advanced/ssh/sessions/:sessionID/sftp/text',
  ),
  putAdvancedSshSessionsBySessionIdSftpText(
    'PUT',
    'advanced/ssh/sessions/:sessionID/sftp/text',
  ),
  deleteAdvancedSshSessionsBySessionIdSftp(
    'DELETE',
    'advanced/ssh/sessions/:sessionID/sftp',
  ),
  postAdvancedSshSessionsBySessionIdSftpUpload(
    'POST',
    'advanced/ssh/sessions/:sessionID/sftp/upload',
    ManagementWire.upload,
  ),
  getAdvancedSshSessionsBySessionIdSftpDownload(
    'GET',
    'advanced/ssh/sessions/:sessionID/sftp/download',
    ManagementWire.download,
  ),
  getAdvancedSshHostsByIdHostKey('GET', 'advanced/ssh/hosts/:id/host-key'),
  postAdvancedSshHostsByIdHostKeyTrust(
    'POST',
    'advanced/ssh/hosts/:id/host-key/trust',
  ),
  postAdvancedSshHostsByIdHostKeyRotate(
    'POST',
    'advanced/ssh/hosts/:id/host-key/rotate',
  ),
  deleteAdvancedSshHostsByIdHostKey(
    'DELETE',
    'advanced/ssh/hosts/:id/host-key',
  ),
  getAdvancedSshCredentials('GET', 'advanced/ssh/credentials'),
  postAdvancedSshCredentials('POST', 'advanced/ssh/credentials'),
  postAdvancedSshCredentialsByIdRevealPassword(
    'POST',
    'advanced/ssh/credentials/:id/reveal-password',
  ),
  putAdvancedSshCredentialsById('PUT', 'advanced/ssh/credentials/:id'),
  deleteAdvancedSshCredentialsById('DELETE', 'advanced/ssh/credentials/:id'),
  getMcpSettings('GET', 'mcp/settings'),
  putMcpSettings('PUT', 'mcp/settings'),
  getAdvancedSshMcpSettings('GET', 'advanced/ssh/mcp/settings'),
  putAdvancedSshMcpSettings('PUT', 'advanced/ssh/mcp/settings');

  const ManagementRoute(
    this.method,
    this.template, [
    this.wire = ManagementWire.json,
  ]);

  final String method, template;
  final ManagementWire wire;

  bool get needsSshSessionToken =>
      template.startsWith('advanced/ssh/sessions/:sessionID/');

  Iterable<String> get pathParameters => template
      .split('/')
      .where(_dynamic)
      .map((segment) => segment.substring(1));

  /// Values are unescaped here. The transport encodes each segment once.
  List<String> bind(Map<String, Object> arguments) {
    final invalid = FormatException(
      strings.pathParametersForManagingInterfaceNot,
    );
    final parameters = pathParameters.toSet();
    if (parameters.length != arguments.length ||
        !parameters.containsAll(arguments.keys)) {
      throw invalid;
    }
    return template
        .split('/')
        .map((segment) {
          if (!_dynamic(segment)) return segment;
          final value = switch (arguments[segment.substring(1)]) {
            final String text => text,
            final int number when number > 0 => '$number',
            _ => throw invalid,
          };
          if (value.isEmpty ||
              value == '.' ||
              value == '..' ||
              value.length > 4096 ||
              _control.hasMatch(value) ||
              (segment.startsWith(':') &&
                  (value.contains('/') || value.contains('\\')))) {
            throw invalid;
          }
          return value;
        })
        .toList(growable: false);
  }

  static bool _dynamic(String segment) =>
      segment.startsWith(':') || segment.startsWith('*');
  static final _control = RegExp(r'[\x00-\x1f\x7f]');
}
