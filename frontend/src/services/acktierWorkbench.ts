import type {
  AckTierBridge,
  ClientCapabilities,
  ConfigValues,
  DecentralizedStatus,
  DnsResult,
  Locale,
  NetCheckResult,
  Overview,
  PingResult,
  TransportListeners,
} from "@acktier-openwrt/client.js";
import { automaticListenAddress } from "@acktier-openwrt/client.js";
import { advancedApi } from "./advancedApi";
import type { AckTierDecentralizedStatus } from "./advancedTypes";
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

export function toDecentralizedStatus(
  status?: AckTierDecentralizedStatus | null,
): DecentralizedStatus {
  return {
    enabled: Boolean(status?.enabled),
    isAdmin: Boolean(status?.isAdmin),
    networkId: status?.networkId ?? "",
    policyVersion: status?.policyVersion ?? 0,
    pendingApproval: Boolean(status?.pendingApproval),
    pendingJoins: (status?.pendingJoins ?? []).map((item) => ({
      nodeKey: item.nodeKey,
      hostname: item.hostname ?? "",
      requestedAt: item.requestedAt ?? "",
    })),
    relays: status?.relays ?? [],
  };
}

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
  onDecentralizedChange?: (status: AckTierDecentralizedStatus | null) => void;
}

export function ackTierWorkbenchBridge(
  locale: Locale,
  capabilities: ClientCapabilities,
  hooks: AckTierWorkbenchHooks = {},
): AckTierBridge {
  const toError = (cause: unknown) => ({
    error: cause instanceof Error ? cause.message : translate("请求失败"),
  });

  async function runP2PStart(
    execute: (replaceExisting: boolean) => Promise<AckTierDecentralizedStatus>,
  ): Promise<DecentralizedStatus | { error: string }> {
    const apply = async (res: AckTierDecentralizedStatus) => {
      const normalized = toDecentralizedStatus(res);
      hooks.onDecentralizedChange?.(normalized);
      await hooks.onStatusChange?.();
      return normalized;
    };
    try {
      return await apply(await execute(false));
    } catch (cause) {
      if (
        cause instanceof ApiRequestError &&
        cause.code === "ACKTIER_P2P_CONFLICT"
      ) {
        const current = await advancedApi
          .getAckTierStatus()
          .catch(() => undefined);
        if (current?.p2p_saved || current?.decentralized?.enabled) {
          if (
            !window.confirm(
              translate("已存在无中心组网身份，是否覆盖并切换到新网络？"),
            )
          ) {
            return { error: translate("已取消切换组网。") };
          }
          try {
            return await apply(await execute(true));
          } catch (retryCause) {
            return toError(retryCause);
          }
        }
      }
      return toError(cause);
    }
  }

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
      get p2p() {
        return capabilities.p2p ?? Boolean(hooks.deleteEnrollment);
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
        return toError(cause);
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
      const active =
        overview.daemonRunning && status && "state" in status ? status : null;
      hooks.onDecentralizedChange?.(active?.decentralized ?? null);
      if (!selfHostname || !status || !("state" in status)) return overview;
      return { ...overview, status: { ...status, selfName: selfHostname } };
    },
    p2pStatus: async () => {
      try {
        const current = await advancedApi.getAckTierStatus();
        const normalized = toDecentralizedStatus(current.decentralized);
        hooks.onDecentralizedChange?.(
          current.decentralized?.enabled ? normalized : null,
        );
        return normalized;
      } catch (cause) {
        return toError(cause);
      }
    },
    p2pInit: (req) =>
      runP2PStart((replaceExisting) =>
        advancedApi.p2pInit({ ...req, replaceExisting }),
      ),
    p2pJoin: (req) =>
      runP2PStart((replaceExisting) =>
        advancedApi.p2pJoin({ ...req, replaceExisting }),
      ),
    p2pInvite: async (req) => {
      try {
        const ttlSeconds = Math.min(
          86400,
          Math.max(60, Math.floor(Number(req.ttlSeconds || 3600))),
        );
        return await advancedApi.p2pInvite({
          ttlSeconds,
          autoApprove: Boolean(req.autoApprove),
        });
      } catch (cause) {
        return toError(cause);
      }
    },
    p2pApprove: async (nodeKey) => {
      try {
        const next = toDecentralizedStatus(
          await advancedApi.p2pApprove(nodeKey),
        );
        hooks.onDecentralizedChange?.(next);
        await hooks.onStatusChange?.();
        return next;
      } catch (cause) {
        return toError(cause);
      }
    },
    p2pRevoke: async (nodeKey) => {
      try {
        const next = toDecentralizedStatus(
          await advancedApi.p2pRevoke(nodeKey),
        );
        hooks.onDecentralizedChange?.(next);
        await hooks.onStatusChange?.();
        return next;
      } catch (cause) {
        return toError(cause);
      }
    },
    p2pRecoveryExport: async (req) => {
      try {
        return await advancedApi.p2pRecoveryExport(req);
      } catch (cause) {
        return toError(cause);
      }
    },
    p2pRecoveryImport: (req) =>
      runP2PStart((replaceExisting) =>
        advancedApi.p2pRecoveryImport({ ...req, replaceExisting }),
      ),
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
