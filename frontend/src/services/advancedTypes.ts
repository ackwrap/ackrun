export interface AckTierPendingJoin {
  nodeKey: string;
  hostname?: string;
  requestedAt?: string;
}

export interface AckTierDecentralizedStatus {
  enabled: boolean;
  isAdmin: boolean;
  networkId?: string;
  policyVersion?: number;
  pendingApproval?: boolean;
  pendingJoins?: AckTierPendingJoin[];
  relays?: string[];
}

export interface AckTierStatus {
  status: "running" | "stopped" | "reconnecting" | "error" | "unsupported";
  mode?: string;
  interface_name?: string;
  ipv4?: string;
  ipv6?: string;
  awaiting_authorization?: boolean;
  p2p_saved?: boolean;
  decentralized?: AckTierDecentralizedStatus;
  error?: string;
}

export interface AckTierP2PInitRequest {
  hostname?: string;
  autoIpv6?: boolean;
  relays?: string[];
  replaceExisting?: boolean;
}

export interface AckTierP2PJoinRequest {
  invite: string;
  hostname?: string;
  replaceExisting?: boolean;
}

export interface AckTierP2PInviteRequest {
  ttlSeconds?: number;
  autoApprove?: boolean;
}

export interface AckTierP2PInviteResponse {
  uri: string;
  joinCode: string;
  networkId: string;
  expiresAt: string;
  autoApprove: boolean;
}

export interface AckTierP2PRecoveryExportRequest {
  passphrase: string;
}

export interface AckTierP2PRecoveryExportResponse {
  recovery: Record<string, unknown>;
}

export interface AckTierP2PRecoveryImportRequest {
  recovery: Record<string, unknown>;
  passphrase: string;
  hostname?: string;
  autoIpv6?: boolean;
  relays?: string[];
  minVersion?: number;
  replaceExisting?: boolean;
}

export interface AckTierP2PPolicySnapshot {
  networkId: string;
  version: number;
  versionText: string;
  expiresAt: string;
  policy: Record<string, unknown>;
}

export interface AckTierP2PPolicyPublishRequest {
  policy: Record<string, unknown>;
  networkId: string;
  expectedVersion: string;
}

export interface AckTierStartRequest {
  server_url: string;
  auth_key?: string;
  hostname?: string;
  udp_listen?: string;
  owner_trust_file?: string;
  enrollment_trust?: string;
}

export interface NodeExposure {
  id: number;
  name: string;
  subscription_id: number;
  node_uid: string;
  inbound_type: string;
  listen: string;
  listen_port: number;
  username: string;
  has_password: boolean;
  enabled: boolean;
  created_at: number;
  updated_at: number;
  node_name: string;
  node_type: string;
  subscription_name: string;
  node_exists: boolean;
  node_enabled: boolean;
}

export interface NodeExposureRequest {
  name: string;
  subscription_id: number;
  node_uid: string;
  inbound_type: "mixed";
  listen: string;
  listen_port: number;
  username: string;
  password?: string;
  clear_password?: boolean;
  enabled: boolean;
}
