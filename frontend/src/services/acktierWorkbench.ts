import type {
  AckTierBridge,
  ClientCapabilities,
  ConfigValues,
  DnsResult,
  NetCheckResult,
  Overview,
  PingResult,
  TransportListeners,
} from "@acktier-openwrt/client.js";
import { automaticListenAddress } from "@acktier-openwrt/client.js";
import { request } from "./api";
import { translate } from "./i18n";

interface Preferences {
  server_url: string;
  hostname: string;
  udp_listen: string;
  transport_listeners?: TransportListeners;
}

export const getAckTierPreferences = () =>
  request<Preferences>("/acktier/preferences");

export const deleteAckTierEnrollment = () =>
  request<{ ok: true }>("/acktier/enrollment", {
    method: "DELETE",
    body: JSON.stringify({ confirm: true }),
  });

export function ackTierWorkbenchBridge(
  locale: "zh" | "en",
  capabilities: ClientCapabilities,
  deleteEnrollment?: AckTierBridge["deleteEnrollment"],
): AckTierBridge {
  return {
    locale,
    capabilities,
    deleteEnrollment,
    transportListeners: deleteEnrollment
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
          label: locale === "en" ? "Connection settings" : "连接参数",
          fields: [
            {
              key: "server_url",
              label: locale === "en" ? "Control server URL" : "控制中心地址",
              placeholder: "https://mesh.example.com",
              type: "url",
            },
            {
              key: "hostname",
              label: locale === "en" ? "Device hostname" : "本机设备名称",
              placeholder:
                locale === "en"
                  ? "Use system hostname when blank"
                  : "留空默认使用系统主机名",
            },
          ],
        },
      ],
      load: async (): Promise<ConfigValues> => {
        const { server_url, hostname } = await getAckTierPreferences();
        return { server_url, hostname };
      },
      save: async (values) => {
        await request<Preferences>("/acktier/preferences", {
          method: "PUT",
          body: JSON.stringify(values),
        });
      },
    },
  };
}
