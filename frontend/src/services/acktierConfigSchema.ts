import type {
  ConfigGroup,
  ConfigValues,
  Locale,
} from "@acktier-openwrt/client.js";

export type AckTierRelayMode = "off" | "auto" | "on";

export function buildAckTierConfigGroups(locale: Locale): ConfigGroup[] {
  const isEn = locale === "en";
  return [
    {
      label: isEn ? "Connection settings" : "连接参数",
      fields: [
        {
          key: "server_url",
          label: isEn ? "Control server URL" : "控制中心地址",
          placeholder: "https://mesh.example.com",
          type: "url",
        },
        {
          key: "hostname",
          label: isEn ? "Device hostname" : "本机设备名称",
          placeholder: isEn
            ? "Use system hostname when blank"
            : "留空默认使用系统主机名",
        },
        {
          key: "tls_ca_file",
          label: isEn
            ? "Custom TLS CA path (optional)"
            : "自定义 TLS CA 证书路径（可选）",
          placeholder: isEn
            ? "/etc/ssl/certs/mesh-ca.pem"
            : "留空使用系统受信任根证书",
        },
      ],
    },
    {
      label: isEn ? "Peer relay" : "中继转发",
      fields: [
        {
          key: "relay_mode",
          label: isEn ? "Peer relay mode" : "节点互助中继模式",
          type: "select",
          default: "off",
          options: [
            {
              value: "off",
              label: isEn
                ? "Off (never relay others)"
                : "关闭（不代转发他节点流量）",
            },
            {
              value: "auto",
              label: isEn
                ? "Auto (when public IP / UPnP)"
                : "自动（存在公网或端口映射时开启）",
            },
            {
              value: "on",
              label: isEn ? "On (force relay)" : "始终开启（作为中继跳板）",
            },
          ],
        },
        {
          key: "relay_max_mbps",
          label: isEn
            ? "Relay bandwidth cap (Mbps, 0 = unlimited)"
            : "中继转发限速（Mbps，0 为不限）",
          type: "number",
          default: 0,
          min: 0,
        },
      ],
    },
    {
      label: isEn ? "Network features" : "网络特性",
      fields: [
        {
          key: "enable_upnp",
          label: isEn
            ? "Enable UPnP / NAT-PMP port mapping"
            : "启用 UPnP / NAT-PMP 自动端口映射",
          type: "checkbox",
          default: true,
        },
        {
          key: "enable_lan_discovery",
          label: isEn
            ? "Enable LAN multicast direct discovery"
            : "启用局域网组播直连发现",
          type: "checkbox",
          default: true,
        },
        {
          key: "allow_insecure_http",
          label: isEn
            ? "Allow plain HTTP control server (trusted LAN only)"
            : "允许纯 HTTP 控制中心（仅受信任内网）",
          type: "checkbox",
          default: false,
        },
      ],
    },
  ];
}

export function normalizeAckTierPreferencesPayload(values: ConfigValues) {
  const relayModeRaw = String(values.relay_mode ?? "off").trim();
  const relay_mode: AckTierRelayMode =
    relayModeRaw === "auto" || relayModeRaw === "on" ? relayModeRaw : "off";
  const cap = Number(values.relay_max_mbps ?? 0);
  const relay_max_mbps = Number.isFinite(cap) && cap >= 0 ? cap : 0;

  return {
    server_url: String(values.server_url ?? "").trim(),
    hostname: String(values.hostname ?? "").trim(),
    tls_ca_file: String(values.tls_ca_file ?? "").trim(),
    allow_insecure_http: Boolean(values.allow_insecure_http),
    enable_upnp: values.enable_upnp !== false,
    enable_lan_discovery: values.enable_lan_discovery !== false,
    relay_mode,
    relay_max_mbps,
  };
}
