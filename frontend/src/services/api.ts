import type {
  ConfigReconcileState,
  DisplayLanguage,
  LanguageSettings,
  RuntimeResponse,
  RuntimeNetworkStatus,
  NetworkCheckupResponse,
  TrafficInsightsDimension,
  TrafficInsightsDirection,
  TrafficInsightsResponse,
  ControlSummary,
  ConfigStatus,
  ConfigFileItem,
  ConfigBackup,
  ActionResponse,
  UpdateSettings,
  UpdateSettingsResponse,
  AppUpdateStatus,
  AppUpdateInstallResponse,
  AppUpdateInstallStatus,
  TrafficBypassSettings,
  LogSettings,
  LogSettingsResponse,
  ConnectivitySettings,
  ConnectivityTarget,
  ConnectivityTargetRequest,
  GeoIPProvider,
  GeoIPProviderRequest,
  GeoIPProviderListResponse,
  NTPSettings,
  NTPSettingsResponse,
  GeneralSettings,
  GeneralSettingsUpdate,
  MixedInboundSettings,
  DNSSettings,
  DNSSettingsResponse,
  ExperimentalSettings,
  NodeFilter,
  NodeFilterRequest,
  Subscription,
  SubscriptionRequest,
  NodeListParams,
  NodeListResponse,
  NodeFacetsResponse,
  NodeShareResponse,
  NodeBatchRenameRequest,
  NodeBatchResult,
  NodeTCPingResult,
  NodeExitIPResponse,
  NodeTracerouteStartResponse,
  NodeFlagRequest,
  NodeFlagResponse,
  NodeFlagBatchItem,
  NodeFlagBatchResponse,
  NodeImportRequest,
  NodeImportPreviewResponse,
  NodeImportResponse,
  UserAgentOption,
  RouteRule,
  DeviceAddressResult,
  RouteRuleRequest,
  RouteRulePreviewResponse,
  RouteRuleShareResponse,
  RouteRuleImportResponse,
  RouteRuleSubscription,
  RouteRuleSubscriptionRequest,
  GeoAsset,
  GeoAssetRequest,
  GeoDomainsResponse,
  GeoTagsResponse,
  GeoLookupResponse,
  ProxyCollectionWithNodes,
  ProxyCollectionRequest,
  StrategyItem,
  CollectionTestResponse,
  ConfigGenerateRequest,
  ConfigGenerateResponse,
  ConfigApplyRequest,
  CoreRestartSettings,
  CoreLogEntry,
  ToolLogEntry,
  ApiError,
} from "./types";
import { authenticatedFetch } from "./apiAuth";

const API_BASE = "/api/v1";

export class ApiRequestError extends Error {
  constructor(
    message: string,
    readonly code: string,
    readonly details: unknown,
    readonly status: number,
  ) {
    super(message);
    this.name = "ApiRequestError";
  }
}

export async function request<T>(
  endpoint: string,
  options: RequestInit = {},
): Promise<T> {
  return (await requestResponse(endpoint, options)).json();
}

export async function requestResponse(
  endpoint: string,
  options: RequestInit = {},
): Promise<Response> {
  const url = `${API_BASE}${endpoint}`;
  const res = await authenticatedFetch(url, {
    headers: { "Content-Type": "application/json", ...options.headers },
    ...options,
  });
  if (!res.ok) {
    const payload = (await res.json().catch(() => ({
      error: { code: "UNKNOWN", message: res.statusText },
    }))) as ApiError;
    throw new ApiRequestError(
      payload.error?.message || `API Error: ${res.status}`,
      payload.error?.code || "UNKNOWN",
      payload.error?.details,
      res.status,
    );
  }
  return res;
}

export const api = {
  getLanguageSettings: (signal?: AbortSignal) =>
    request<LanguageSettings>("/settings/language", { signal }),
  setLanguageSettings: (language: DisplayLanguage) =>
    request<LanguageSettings>("/settings/language", {
      method: "PUT",
      body: JSON.stringify({ language }),
    }),
  getRuntime: () => request<RuntimeResponse>("/runtime"),
  getRuntimeNetwork: () => request<RuntimeNetworkStatus>("/runtime/network"),
  runNetworkCheckup: (signal?: AbortSignal) =>
    request<NetworkCheckupResponse>("/runtime/network-checkup", {
      method: "POST",
      signal,
    }),
  getControlSummary: (signal?: AbortSignal) =>
    request<ControlSummary>("/runtime/summary", { signal }),
  getTrafficInsights: (
    params?: {
      dimension?: TrafficInsightsDimension;
      direction?: TrafficInsightsDirection;
      search?: string;
      limit?: number;
    },
    signal?: AbortSignal,
  ) => {
    const query = new URLSearchParams();
    if (params?.dimension) query.set("dimension", params.dimension);
    if (params?.direction) query.set("direction", params.direction);
    if (params?.search) query.set("search", params.search);
    if (params?.limit) query.set("limit", String(params.limit));
    const suffix = query.toString();
    return request<TrafficInsightsResponse>(
      `/runtime/traffic-insights${suffix ? `?${suffix}` : ""}`,
      { signal },
    );
  },
  resetTrafficInsights: () =>
    request<ActionResponse>("/runtime/traffic-insights", { method: "DELETE" }),

  getConfigStatus: (validate = true) =>
    request<ConfigStatus>(`/config/status${validate ? "" : "?validate=false"}`),
  getConfigFiles: (validate = true) =>
    request<ConfigFileItem[]>(
      `/config/files${validate ? "" : "?validate=false"}`,
    ),
  getConfigBackups: () => request<ConfigBackup[]>("/config/backups"),
  setActiveConfig: (fileName: string) =>
    request<ConfigStatus>("/config/active", {
      method: "PUT",
      body: JSON.stringify({ file_name: fileName }),
    }),
  generateDefaultConfig: () =>
    request<ActionResponse>("/config/default", { method: "POST" }),
  updateRules: () =>
    request<ActionResponse>("/config/rules/update", { method: "POST" }),
  backupConfig: () =>
    request<ActionResponse>("/config/backup", { method: "POST" }),
  restoreConfig: () =>
    request<ActionResponse>("/config/restore", { method: "POST" }),

  startCore: () => request<ActionResponse>("/core/start", { method: "POST" }),
  stopCore: () => request<ActionResponse>("/core/stop", { method: "POST" }),
  restartCore: () =>
    request<ActionResponse>("/core/restart", { method: "POST" }),
  getConfigReconcile: () => request<ConfigReconcileState>("/config/reconcile"),
  resolveConfig: (revision: string) =>
    request<ConfigReconcileState>("/config/reconcile", {
      method: "POST",
      body: JSON.stringify({ revision }),
    }),
  reloadConfig: () =>
    request<ActionResponse>("/core/reload-config", { method: "POST" }),
  getCoreRestartSettings: () =>
    request<CoreRestartSettings>("/settings/core-restart"),
  updateCoreRestartSettings: (data: CoreRestartSettings) =>
    request<CoreRestartSettings>("/settings/core-restart", {
      method: "PUT",
      body: JSON.stringify(data),
    }),
  getCoreLogs: (limit = 500) =>
    request<CoreLogEntry[]>(`/logs/core?limit=${limit}`),
  clearCoreLogs: () =>
    request<ActionResponse>("/logs/core", { method: "DELETE" }),
  getToolLogs: (limit = 500) =>
    request<ToolLogEntry[]>(`/logs/tool?limit=${limit}`),
  clearToolLogs: () =>
    request<ActionResponse>("/logs/tool", { method: "DELETE" }),

  getUpdateSettings: () => request<UpdateSettingsResponse>("/settings/update"),
  setUpdateSettings: (body: UpdateSettings) =>
    request<ActionResponse>("/settings/update", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  checkAppUpdate: () => request<AppUpdateStatus>("/app/update"),
  getAppUpdateInstallStatus: (signal?: AbortSignal) =>
    request<AppUpdateInstallStatus>("/app/update/status", {
      signal,
      cache: "no-store",
    }),
  installAppUpdate: (version: string) =>
    request<AppUpdateInstallResponse>("/app/update", {
      method: "POST",
      body: JSON.stringify({ expected_version: version }),
    }),
  getTrafficBypassSettings: () =>
    request<TrafficBypassSettings>("/settings/traffic-bypass"),
  setTrafficBypassSettings: (body: TrafficBypassSettings) =>
    request<ActionResponse>("/settings/traffic-bypass", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getLogSettings: () => request<LogSettingsResponse>("/settings/log"),
  setLogSettings: (body: LogSettings) =>
    request<ActionResponse>("/settings/log", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getConnectivitySettings: () =>
    request<ConnectivitySettings>("/settings/connectivity"),
  setConnectivitySettings: (body: ConnectivitySettings) =>
    request<ActionResponse>("/settings/connectivity", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getConnectivityTargets: () =>
    request<ConnectivityTarget[]>("/settings/connectivity-targets"),
  createConnectivityTarget: (body: ConnectivityTargetRequest) =>
    request<ConnectivityTarget>("/settings/connectivity-targets", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateConnectivityTarget: (id: number, body: ConnectivityTargetRequest) =>
    request<ConnectivityTarget>(`/settings/connectivity-targets/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  deleteConnectivityTarget: (id: number) =>
    request<ActionResponse>(`/settings/connectivity-targets/${id}`, {
      method: "DELETE",
    }),
  getGeoIPProviders: () =>
    request<GeoIPProviderListResponse>("/settings/geoip-providers"),
  createGeoIPProvider: (body: GeoIPProviderRequest) =>
    request<GeoIPProvider>("/settings/geoip-providers", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateGeoIPProvider: (id: number, body: GeoIPProviderRequest) =>
    request<GeoIPProvider>(`/settings/geoip-providers/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  deleteGeoIPProvider: (id: number) =>
    request<ActionResponse>(`/settings/geoip-providers/${id}`, {
      method: "DELETE",
    }),
  getNTPSettings: () => request<NTPSettingsResponse>("/settings/ntp"),
  setNTPSettings: (body: NTPSettings) =>
    request<ActionResponse>("/settings/ntp", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getGeneralSettings: () => request<GeneralSettings>("/settings/general"),
  setGeneralSettings: (body: GeneralSettingsUpdate) =>
    request<ActionResponse>("/settings/general", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getMixedInboundSettings: () =>
    request<MixedInboundSettings>("/settings/mixed-inbound"),
  setMixedInboundSettings: (body: MixedInboundSettings) =>
    request<ActionResponse>("/settings/mixed-inbound", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getDNSSettings: () => request<DNSSettingsResponse>("/settings/dns"),
  setDNSSettings: (body: DNSSettings) =>
    request<ActionResponse>("/settings/dns", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getInboundMode: () => request<{ mode: string }>("/settings/inbound-mode"),
  setInboundMode: (mode: string) =>
    request<ActionResponse>("/settings/inbound-mode", {
      method: "PUT",
      body: JSON.stringify({ mode }),
    }),
  getProxyMode: () => request<{ mode: string }>("/settings/proxy-mode"),
  setProxyMode: (mode: string) =>
    request<ActionResponse>("/settings/proxy-mode", {
      method: "PUT",
      body: JSON.stringify({ mode }),
    }),
  getExperimentalSettings: () =>
    request<ExperimentalSettings>("/settings/experimental"),
  setExperimentalSettings: (body: ExperimentalSettings) =>
    request<ActionResponse>("/settings/experimental", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  getNodeFilters: () => request<NodeFilter[]>("/settings/node-filters"),
  createNodeFilter: (body: NodeFilterRequest) =>
    request<NodeFilter>("/settings/node-filters", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateNodeFilter: (id: number, body: NodeFilterRequest) =>
    request<NodeFilter>(`/settings/node-filters/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  deleteNodeFilter: (id: number) =>
    request<ActionResponse>(`/settings/node-filters/${id}`, {
      method: "DELETE",
    }),

  getSubscriptions: () => request<Subscription[]>("/subscriptions"),
  getSubscriptionUserAgents: () =>
    request<UserAgentOption[]>("/subscriptions/user-agents"),
  createSubscription: (body: SubscriptionRequest) =>
    request<Subscription>("/subscriptions", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateSubscription: (id: number, body: SubscriptionRequest) =>
    request<Subscription>(`/subscriptions/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  deleteSubscription: (id: number) =>
    request<ActionResponse>(`/subscriptions/${id}`, { method: "DELETE" }),
  syncSubscription: (id: number) =>
    request<ActionResponse>(`/subscriptions/${id}/sync`, { method: "POST" }),
  syncAllSubscriptions: () =>
    request<ActionResponse>("/subscriptions/sync", { method: "POST" }),

  getNodes: (params: NodeListParams = {}) => {
    const search = new URLSearchParams();
    Object.entries(params).forEach(([key, value]) => {
      if (value !== undefined && value !== "" && value !== null)
        search.set(key, String(value));
    });
    const query = search.toString();
    return request<NodeListResponse>(`/nodes${query ? `?${query}` : ""}`);
  },
  getNodeFacets: () => request<NodeFacetsResponse>("/nodes/facets"),
  getNodeShare: (id: number, signal?: AbortSignal) =>
    request<NodeShareResponse>(`/nodes/${id}/share`, { signal }),
  previewImportNodes: (body: NodeImportRequest) =>
    request<NodeImportPreviewResponse>("/nodes/import/preview", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  importNodes: (body: NodeImportRequest) =>
    request<NodeImportResponse>("/nodes/import", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  tcpingNodes: (uids: string[]) =>
    request<NodeTCPingResult[]>("/nodes/tcping", {
      method: "POST",
      body: JSON.stringify({ uids }),
    }),
  checkNodeExitIP: (uid: string, geoProvider = "") =>
    request<NodeExitIPResponse>(
      `/nodes/${encodeURIComponent(uid)}/exit-ip?geo_provider=${encodeURIComponent(geoProvider)}`,
      { method: "POST" },
    ),
  startNodeTraceroute: (uid: string, traceID: string, geoProvider: string) =>
    request<NodeTracerouteStartResponse>(
      `/nodes/${encodeURIComponent(uid)}/traceroute`,
      {
        method: "POST",
        body: JSON.stringify({
          trace_id: traceID,
          geo_provider: geoProvider,
        }),
      },
    ),
  cancelNodeTraceroute: (uid: string, traceID: string) =>
    request<ActionResponse>(
      `/nodes/${encodeURIComponent(uid)}/traceroute/${encodeURIComponent(traceID)}`,
      { method: "DELETE" },
    ),
  addNodeEmoji: (ids: number[]) =>
    request<NodeBatchResult>("/nodes/add-emoji", {
      method: "POST",
      body: JSON.stringify({ ids }),
    }),
  inferNodeFlag: (body: NodeFlagRequest) =>
    request<NodeFlagResponse>("/nodes/flag", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  inferNodeFlags: (items: NodeFlagBatchItem[]) =>
    request<NodeFlagBatchResponse>("/nodes/flags", {
      method: "POST",
      body: JSON.stringify({ items }),
    }),
  batchRenameNodes: (body: NodeBatchRenameRequest) =>
    request<NodeBatchResult>("/nodes/batch-rename", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  batchDeleteNodes: (ids: number[]) =>
    request<NodeBatchResult>("/nodes/batch-delete", {
      method: "POST",
      body: JSON.stringify({ ids }),
    }),
  setNodeEnabled: (uid: string, id: number, value: boolean) =>
    request<ActionResponse>(`/nodes/${encodeURIComponent(uid)}/enabled`, {
      method: "PUT",
      body: JSON.stringify({ id, value }),
    }),
  setNodePreferred: (uid: string, id: number, value: boolean) =>
    request<ActionResponse>(`/nodes/${encodeURIComponent(uid)}/preferred`, {
      method: "PUT",
      body: JSON.stringify({ id, value }),
    }),

  getRouteRules: () => request<RouteRule[]>("/rules"),
  lookupDeviceAddresses: (sources: string[]) =>
    request<DeviceAddressResult>("/runtime/device-addresses", {
      method: "POST",
      body: JSON.stringify({ sources }),
    }),
  getRouteStrategies: () => request<StrategyItem[]>("/rules/strategies"),
  shareRouteRules: () => request<RouteRuleShareResponse>("/rules/share"),
  importRouteRules: (code: string) =>
    request<RouteRuleImportResponse>("/rules/import", {
      method: "POST",
      body: JSON.stringify({ code }),
    }),
  createRouteRule: (body: RouteRuleRequest) =>
    request<RouteRule>("/rules", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateRouteRule: (id: number, body: RouteRuleRequest) =>
    request<RouteRule>(`/rules/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  deleteRouteRule: (id: number) =>
    request<ActionResponse>(`/rules/${id}`, { method: "DELETE" }),
  reorderRouteRules: (ids: number[]) =>
    request<ActionResponse>("/rules/reorder", {
      method: "POST",
      body: JSON.stringify({ ids }),
    }),
  previewRouteRules: () => request<RouteRulePreviewResponse>("/rules/preview"),
  getRouteRuleSubscriptions: () =>
    request<RouteRuleSubscription[]>("/rules/subscriptions"),
  createRouteRuleSubscription: (body: RouteRuleSubscriptionRequest) =>
    request<RouteRuleSubscription>("/rules/subscriptions", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateRouteRuleSubscription: (
    id: number,
    body: RouteRuleSubscriptionRequest,
  ) =>
    request<RouteRuleSubscription>(`/rules/subscriptions/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  deleteRouteRuleSubscription: (id: number) =>
    request<ActionResponse>(`/rules/subscriptions/${id}`, { method: "DELETE" }),
  getRouteRuleSubscriptionContent: (id: number) =>
    request<unknown>(`/rules/subscriptions/${id}/content`),
  syncRouteRuleSubscription: (id: number) =>
    request<ActionResponse>(`/rules/subscriptions/${id}/sync`, {
      method: "POST",
    }),
  syncAllRouteRuleSubscriptions: () =>
    request<ActionResponse>("/rules/subscriptions/sync", { method: "POST" }),
  getGeoAssets: () => request<GeoAsset[]>("/rules/geo"),
  updateGeoAsset: (id: number, body: GeoAssetRequest) =>
    request<GeoAsset>(`/rules/geo/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  syncGeoAsset: (id: number, tag?: string) =>
    request<ActionResponse>(
      `/rules/geo/${id}/sync${tag ? "?tag=" + encodeURIComponent(tag) : ""}`,
      { method: "POST" },
    ),
  syncAllGeoAssets: () =>
    request<ActionResponse>("/rules/geo/sync", { method: "POST" }),
  lookupGeo: (target: string, dnsServer?: string) =>
    request<GeoLookupResponse>(
      `/rules/geo/lookup?target=${encodeURIComponent(target)}${dnsServer ? `&dns_server=${encodeURIComponent(dnsServer)}` : ""}`,
    ),
  lookupGeositeDomains: (tag: string, limit = 100, offset = 0) =>
    request<GeoDomainsResponse>(
      `/rules/geo/domains?tag=${encodeURIComponent(tag)}&limit=${limit}&offset=${offset}`,
    ),
  getGeoTags: (type: "geoip" | "geosite", query = "", limit = 100) => {
    const search = new URLSearchParams({ type, limit: String(limit) });
    if (query) search.set("q", query);
    return request<GeoTagsResponse>(`/rules/geo/tags?${search.toString()}`);
  },

  generateConfig: (data: ConfigGenerateRequest) =>
    request<ConfigGenerateResponse>("/config/generate", {
      method: "POST",
      body: JSON.stringify(data),
    }),
  getConfigGenerateRequest: () =>
    request<ConfigGenerateRequest>("/config/generate"),
  previewConfig: (defaultOutbound?: string) =>
    request<Record<string, any>>(
      `/config/preview${defaultOutbound ? `?default_outbound=${defaultOutbound}` : ""}`,
    ),
  applyConfig: (data: ConfigApplyRequest) =>
    request<ActionResponse>("/config/apply", {
      method: "POST",
      body: JSON.stringify(data),
    }),

  getProxyCollections: () =>
    request<ProxyCollectionWithNodes[]>("/collections"),
  getProxyCollection: (id: number) =>
    request<ProxyCollectionWithNodes>(`/collections/${id}`),
  createProxyCollection: (data: ProxyCollectionRequest) =>
    request<ProxyCollectionWithNodes>("/collections", {
      method: "POST",
      body: JSON.stringify(data),
    }),
  updateProxyCollection: (id: number, data: ProxyCollectionRequest) =>
    request<ActionResponse>(`/collections/${id}`, {
      method: "PUT",
      body: JSON.stringify(data),
    }),
  deleteProxyCollection: (id: number) =>
    request<ActionResponse>(`/collections/${id}`, { method: "DELETE" }),
  toggleProxyCollectionEnabled: (id: number) =>
    request<ActionResponse>(`/collections/${id}/enabled`, { method: "PUT" }),
  testProxyCollection: (id: number) =>
    request<CollectionTestResponse>(`/collections/${id}/test`, {
      method: "POST",
    }),
};
