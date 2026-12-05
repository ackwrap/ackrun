import { request } from "./api";
import type { ActionResponse, NodeShareResponse } from "./types";
import type {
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
