import { request } from "./api";
import type { ActionResponse } from "./types";

export interface AckTierCenterNode {
  id: string;
  name: string;
  hostname: string;
  os: string;
  ipv4?: string;
  ipv6?: string;
  routes?: string[];
  online: boolean;
  key_revoked?: boolean;
  last_seen?: string;
}

export interface AckTierCenterRequest {
  node_key: string;
  hostname: string;
  os?: string;
  routes?: string[];
  last_seen?: string;
}

export interface AckTierCenterKey {
  id: string;
  label: string;
  reusable: boolean;
  revoked: boolean;
  used_count: number;
  expires_at?: string;
}

export interface AckTierCenterPublication {
  version?: string;
  expires_at?: string;
}

type AckTierCenterStatus =
  | { status: "unconfigured" }
  | { status: "available"; nodes: AckTierCenterNode[] };

interface CreateKeyRequest {
  label: string;
  ttl_hours: number;
  reusable: boolean;
}

const center = "/acktier/center";

export const ackTierCenterApi = {
  status: () => request<AckTierCenterStatus>(center),
  requests: () => request<AckTierCenterRequest[]>(`${center}/requests`),
  keys: () => request<AckTierCenterKey[]>(`${center}/keys`),
  createKey: (body: CreateKeyRequest) =>
    request<AckTierCenterKey & { key: string }>(`${center}/keys`, {
      method: "POST",
      body: JSON.stringify(body),
    }),
  revokeKey: (id: string) =>
    request<ActionResponse>(`${center}/keys/${encodeURIComponent(id)}`, {
      method: "DELETE",
    }),
  publication: () =>
    request<AckTierCenterPublication>(`${center}/authorization`),
  publish: (body: string) =>
    request<{ version: string }>(`${center}/authorization`, {
      method: "PUT",
      body,
    }),
};
