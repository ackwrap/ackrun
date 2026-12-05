export interface AckTierStatus {
  status: "running" | "stopped" | "reconnecting" | "error" | "unsupported";
  mode?: "standalone" | "shared";
  interface_name?: string;
  ipv4?: string;
  ipv6?: string;
  awaiting_authorization?: boolean;
  error?: string;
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
