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
import { ApiRequestError, request } from "./api";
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
  request<{ ok: true; trustedNodeReset?: boolean }>("/acktier/enrollment", {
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
  const transportListeners: NonNullable<AckTierBridge["transportListeners"]> = {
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
  };
  return {
    locale,
    capabilities: {
      ...capabilities,
      get policy() {
        return capabilities.policy;
      },
      get trustedPair() {
        return capabilities.trustedPair;
      },
      get saveTrust() {
        return Boolean(hooks.deleteEnrollment);
      },
      get restart() {
        return Boolean(hooks.deleteEnrollment && hooks.restart);
      },
      get setPeerTransport() {
        return Boolean(hooks.deleteEnrollment);
      },
      get setPeerRelay() {
        return Boolean(hooks.deleteEnrollment);
      },
    },
    get deleteEnrollment() {
      return hooks.deleteEnrollment;
    },
    get restart() {
      return hooks.restart;
    },
    async saveTrust(content) {
      try {
        return await (hooks.saveTrust ?? saveAckTierTrust)(content);
      } catch (cause) {
        return {
          error: cause instanceof Error ? cause.message : translate("请求失败"),
        };
      }
    },
    async setPeerTransport(peer, protocol) {
      await setAckTierPeerTransport(peer, protocol);
      await hooks.onStatusChange?.();
    },
    async setPeerRelay(peer, peerRelay, hops) {
      await request<{ ok: true }>("/acktier/peer-relay", {
        method: "PUT",
        body: JSON.stringify({ peer, peerRelay, hops }),
      });
      await hooks.onStatusChange?.();
    },
    get transportListeners() {
      return hooks.deleteEnrollment ? transportListeners : undefined;
    },
    joinDefaults: (values) => ({
      serverUrl: String(values?.server_url ?? ""),
      hostname: String(values?.hostname ?? ""),
    }),
    overview: async () => {
      const overview = await request<Overview & { selfHostname?: string }>(
        "/acktier/overview",
      );
      const { status, selfHostname } = overview;
      if (!selfHostname || !status || !("state" in status)) return overview;
      return { ...overview, status: { ...status, selfName: selfHostname } };
    },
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
      source:
        locale === "en"
          ? "Saving the device name syncs it to mesh peers without a restart. Other settings apply the next time mesh networking starts."
          : "设备名称保存后同步到组网节点，无需重启；其他设置在下次启动组网时生效。",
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
        try {
          await request<AckTierPreferences>("/acktier/preferences", {
            method: "PUT",
            body: JSON.stringify(normalizeAckTierPreferencesPayload(values)),
          });
        } catch (cause) {
          if (
            locale === "zh" &&
            cause instanceof ApiRequestError &&
            cause.code === "ACKTIER_HOSTNAME_SYNC_FAILED"
          ) {
            return { error: "设置已保存，但设备名称未能同步到中心，请重试。" };
          }
          throw cause;
        }
      },
    },
  };
}
