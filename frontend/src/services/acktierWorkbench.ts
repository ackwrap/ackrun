import type {
  AckTierBridge,
  ClientCapabilities,
  ConfigValues,
  DnsResult,
  Locale,
  NetCheckResult,
  Overview,
  PingResult,
  TransportListeners,
} from "@acktier-openwrt/client.js";
import { automaticListenAddress } from "@acktier-openwrt/client.js";
import { request } from "./api";
import { translate } from "./i18n";
import {
  buildAckTierConfigGroups,
  normalizeAckTierPreferencesPayload,
  type AckTierRelayMode,
} from "./acktierConfigSchema";

export {
  buildAckTierConfigGroups,
  normalizeAckTierPreferencesPayload,
  type AckTierRelayMode,
};

export interface AckTierPreferences {
  server_url: string;
  hostname: string;
  udp_listen: string;
  tls_ca_file?: string;
  allow_insecure_http?: boolean;
  enable_upnp?: boolean;
  enable_lan_discovery?: boolean;
  relay_mode?: AckTierRelayMode;
  relay_max_mbps?: number;
  owner_trust_configured?: boolean;
  transport_listeners?: TransportListeners;
}

export const getAckTierPreferences = () =>
  request<AckTierPreferences>("/acktier/preferences");

export const deleteAckTierEnrollment = () =>
  request<{ ok: true }>("/acktier/enrollment", {
    method: "DELETE",
    body: JSON.stringify({ confirm: true }),
  });

export const restartAckTier = () =>
  request<unknown>("/acktier/restart", { method: "POST" });

export const saveAckTierTrust = (content: string) =>
  request<{ ok: true }>("/acktier/trust", {
    method: "PUT",
    body: JSON.stringify({ content }),
  });

export const setAckTierPeerTransport = (peer: string, protocol: string) =>
  request<{ ok: true }>("/acktier/peer-transport", {
    method: "PUT",
    body: JSON.stringify({ peer, protocol }),
  });

export interface AckTierWorkbenchHooks {
  deleteEnrollment?: AckTierBridge["deleteEnrollment"];
  restart?: AckTierBridge["restart"];
  saveTrust?: AckTierBridge["saveTrust"];
  onStatusChange?: () => void | Promise<void>;
}

export function ackTierWorkbenchBridge(
  locale: Locale,
  capabilities: ClientCapabilities,
  hooks: AckTierWorkbenchHooks = {},
): AckTierBridge {
  const supported = Boolean(hooks.deleteEnrollment);
  return {
    locale,
    capabilities: {
      ...capabilities,
      get policy() {
        return capabilities.policy;
      },
      saveTrust: supported,
      restart: supported && Boolean(hooks.restart),
      setPeerTransport: supported,
    },
    deleteEnrollment: hooks.deleteEnrollment,
    restart: hooks.restart,
    saveTrust: supported
      ? async (content) => {
          try {
            return await (hooks.saveTrust ?? saveAckTierTrust)(content);
          } catch (cause) {
            return {
              error: cause instanceof Error ? cause.message : translate("请求失败"),
            };
          }
        }
      : undefined,
    setPeerTransport: supported
      ? async (peer, protocol) => {
          await setAckTierPeerTransport(peer, protocol);
          await hooks.onStatusChange?.();
        }
      : undefined,
    transportListeners: supported
      ? {
          async load() {
            const preferences = await getAckTierPreferences();
            return (
              preferences.transport_listeners ?? {
                udp: preferences.udp_listen || automaticListenAddress,
              }
            );
          },
          save: (listeners) =>
            request<{ ok: true }>("/acktier/transport-listeners", {
              method: "PUT",
              body: JSON.stringify(listeners),
            }),
        }
      : undefined,
    joinDefaults: (values) => ({
      serverUrl: String(values?.server_url ?? ""),
      hostname: String(values?.hostname ?? ""),
    }),
    overview: () => request<Overview>("/acktier/overview"),
    ping: (target) =>
      request<PingResult>("/acktier/ping", {
        method: "POST",
        body: JSON.stringify({ target }),
      }),
    netcheck: () =>
      request<NetCheckResult>("/acktier/netcheck", { method: "POST" }),
    dns: (name) =>
      request<DnsResult>(`/acktier/dns?${new URLSearchParams({ name })}`),
    networkChange: () =>
      request<{ ok: boolean }>("/acktier/network-change", { method: "POST" }),
    logs: (limit) => request<{ logs: string }>(`/acktier/logs?limit=${limit}`),
    configuration: {
      title: translate("组网配置"),
      source: translate("保存后，下次启动组网时生效。"),
      backup: true,
      backupName: "acktier-preferences",
      groups: buildAckTierConfigGroups(locale),
      load: async (): Promise<ConfigValues> => {
        const prefs = await getAckTierPreferences();
        return {
          server_url: prefs.server_url ?? "",
          hostname: prefs.hostname ?? "",
          tls_ca_file: prefs.tls_ca_file ?? "",
          relay_mode: prefs.relay_mode ?? "off",
          relay_max_mbps: prefs.relay_max_mbps ?? 0,
          enable_upnp: prefs.enable_upnp !== false,
          enable_lan_discovery: prefs.enable_lan_discovery !== false,
          allow_insecure_http: Boolean(prefs.allow_insecure_http),
        };
      },
      save: async (values) => {
        await request<AckTierPreferences>("/acktier/preferences", {
          method: "PUT",
          body: JSON.stringify(normalizeAckTierPreferencesPayload(values)),
        });
      },
    },
  };
}
