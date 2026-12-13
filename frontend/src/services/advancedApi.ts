import { request } from "./api";
import type { ActionResponse, NodeShareResponse } from "./types";
import type {
  AckTierDecentralizedStatus,
  AckTierP2PInitRequest,
  AckTierP2PInviteRequest,
  AckTierP2PInviteResponse,
  AckTierP2PJoinRequest,
  AckTierP2PPolicyPublishRequest,
  AckTierP2PPolicySnapshot,
  AckTierP2PRecoveryExportRequest,
  AckTierP2PRecoveryExportResponse,
  AckTierP2PRecoveryImportRequest,
  AckTierStartRequest,
  AckTierStatus,
  NodeExposure,
  NodeExposureRequest,
} from "./advancedTypes";

export const advancedApi = {
  getAckTierStatus: () => request<AckTierStatus>("/acktier"),
  startAckTier: (body: AckTierStartRequest) =>
    request<AckTierStatus>("/acktier/start", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  stopAckTier: () =>
    request<AckTierStatus>("/acktier/stop", { method: "POST" }),

  p2pInit: (body: AckTierP2PInitRequest) =>
    request<AckTierDecentralizedStatus>("/acktier/p2p/init", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  p2pJoin: (body: AckTierP2PJoinRequest) =>
    request<AckTierDecentralizedStatus>("/acktier/p2p/join", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  p2pResume: () =>
    request<AckTierDecentralizedStatus>("/acktier/p2p/resume", {
      method: "POST",
      body: JSON.stringify({}),
    }),
  p2pDeleteEnrollment: () =>
    request<{ ok: boolean }>("/acktier/p2p/enrollment", {
      method: "DELETE",
      body: JSON.stringify({ confirm: true }),
    }),
  p2pInvite: (body: AckTierP2PInviteRequest) =>
    request<AckTierP2PInviteResponse>("/acktier/p2p/invite", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  p2pApprove: (nodeKey: string) =>
    request<AckTierDecentralizedStatus>("/acktier/p2p/approve", {
      method: "POST",
      body: JSON.stringify({ nodeKey }),
    }),
  p2pRevoke: (nodeKey: string) =>
    request<AckTierDecentralizedStatus>("/acktier/p2p/revoke", {
      method: "POST",
      body: JSON.stringify({ nodeKey }),
    }),
  p2pRecoveryExport: (body: AckTierP2PRecoveryExportRequest) =>
    request<AckTierP2PRecoveryExportResponse>("/acktier/p2p/recovery/export", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  p2pRecoveryImport: (body: AckTierP2PRecoveryImportRequest) =>
    request<AckTierDecentralizedStatus>("/acktier/p2p/recovery/import", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  getP2PPolicy: () => request<AckTierP2PPolicySnapshot>("/acktier/p2p/policy"),
  publishP2PPolicy: (body: AckTierP2PPolicyPublishRequest) =>
    request<AckTierDecentralizedStatus>("/acktier/p2p/policy", {
      method: "PUT",
      body: JSON.stringify(body),
    }),

  getNodeExposures: () => request<NodeExposure[]>("/advanced/node-exposures"),
  getNodeExposureShare: (id: number) =>
    request<NodeShareResponse>(`/advanced/node-exposures/${id}/share`),
  createNodeExposure: (body: NodeExposureRequest) =>
    request<NodeExposure>("/advanced/node-exposures", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateNodeExposure: (id: number, body: NodeExposureRequest) =>
    request<NodeExposure>(`/advanced/node-exposures/${id}`, {
      method: "PUT",
      body: JSON.stringify(body),
    }),
  deleteNodeExposure: (id: number) =>
    request<ActionResponse>(`/advanced/node-exposures/${id}`, {
      method: "DELETE",
    }),
};
