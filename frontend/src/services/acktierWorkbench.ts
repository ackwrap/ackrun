import type {
  AckTierBridge,
  ClientCapabilities,
  ConfigValues,
  DnsResult,
  NetCheckResult,
  Overview,
  PingResult,
} from "@acktier-openwrt/client.js";
import { request } from "./api";
import { translate } from "./i18n";

interface Preferences {
  server_url: string;
  hostname: string;
  udp_listen: string;
}

export const getAckTierPreferences = () =>
  request<Preferences>("/acktier/preferences");

export function ackTierWorkbenchBridge(
  locale: "zh" | "en",
  capabilities: ClientCapabilities,
): AckTierBridge {
  return {
    locale,
    capabilities,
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
      groups: [
        {
          labelKey: "navConfig",
          fields: [
            { key: "server_url", labelKey: "lblServerUrl", type: "url" },
            { key: "hostname", labelKey: "lblHostname" },
            {
              key: "udp_listen",
              label: translate("UDP 监听地址"),
              placeholder: "0.0.0.0:0",
            },
          ],
        },
      ],
      load: async (): Promise<ConfigValues> => ({
        ...(await getAckTierPreferences()),
      }),
      save: async (values) => {
        await request<Preferences>("/acktier/preferences", {
          method: "PUT",
          body: JSON.stringify(values),
        });
      },
    },
  };
}
