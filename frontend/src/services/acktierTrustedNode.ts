import type { AckTierBridge, Locale } from "@acktier-openwrt/client.js";
import { request } from "./api";

const endpoint = "/acktier/trusted-node";

export type AckTierTrustedNodeStatus = {
  supported: boolean;
  paired: boolean;
  versionText?: string;
  expiresAt?: string;
  serverUrl?: string;
  trust?: unknown;
  policy?: unknown;
};

export function getAckTierTrustedNodeStatus() {
  return request<AckTierTrustedNodeStatus>(endpoint);
}

export function ackTierTrustedNodeBridge(
  locale: Locale,
  onPaired: (serverUrl: string) => Promise<string>,
): Pick<
  AckTierBridge,
  | "trustedStatus"
  | "trustedPair"
  | "trustedApply"
  | "trustedPrepareMember"
  | "trustedRenew"
  | "trustedRequests"
  | "trustedKeys"
  | "trustedKeyCreate"
  | "trustedKeyRevoke"
> & {
  trustedRequestReject: (key: string) => Promise<{
    ok: boolean;
    error?: string;
  }>;
} {
  function action<T extends { ok: boolean }>(
    path: string,
    method: "POST" | "PUT" | "DELETE",
    body?: object,
  ): Promise<T | { ok: false; error: string }> {
    return request<T>(endpoint + path, {
      method,
      body: JSON.stringify(body),
    }).catch((cause: unknown) => ({
      ok: false,
      error:
        cause instanceof Error
          ? cause.message
          : locale === "zh"
            ? "可信节点操作失败"
            : "Trusted node operation failed",
    }));
  }

  return {
    trustedStatus: getAckTierTrustedNodeStatus,
    trustedPair: async (code, serverUrl) => {
      const result = await action("/pair", "POST", { code, serverUrl });
      if (!result.ok) return result;
      return { ...result, message: await onPaired(serverUrl) };
    },
    trustedApply: (policyJson, validFor, _serverUrl, expectedVersion) =>
      action("/policy", "PUT", {
        policy: JSON.parse(policyJson),
        validFor,
        expectedVersion,
      }),
    trustedPrepareMember: (approvalJson) => {
      const { nodeKey, name, draft } = JSON.parse(approvalJson);
      return action<{ ok: boolean; member: Record<string, unknown> }>(
        "/members/prepare",
        "POST",
        { nodeKey, name, policy: draft },
      );
    },
    trustedRenew: (validFor) => action("/renew", "POST", { validFor }),
    trustedRequests: () =>
      request<{ ok: boolean; items: Record<string, unknown>[] }>(
        endpoint + "/requests",
      ),
    trustedRequestReject: (key) =>
      action(`/requests/${encodeURIComponent(key)}`, "DELETE"),
    trustedKeys: () =>
      request<{ ok: boolean; items: Record<string, unknown>[] }>(
        endpoint + "/keys",
      ),
    trustedKeyCreate: (label, reusable, ttlHours) =>
      action<{ ok: boolean; key: { key: string } }>("/keys", "POST", {
        label,
        reusable,
        ttlHours,
      }),
    trustedKeyRevoke: (id) => action("/keys/revoke", "POST", { id }),
  };
}
