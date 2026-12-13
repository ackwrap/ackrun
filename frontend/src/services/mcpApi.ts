import { request } from "./api";

export type MCPAccessMode = "read_only" | "control" | "full";
export type MCPToolProfile = "compact" | "full";

export interface MCPSettings {
  enabled: boolean;
  token_configured: boolean;
  endpoint_path: string;
  access_mode?: MCPAccessMode;
  tool_profile?: MCPToolProfile;
  token?: string;
}

export const mcpApi = {
  getSettings: () => request<MCPSettings>("/mcp/settings"),
  updateSettings: (body: {
    enabled: boolean;
    generate_token?: boolean;
    access_mode?: MCPAccessMode;
    tool_profile?: MCPToolProfile;
  }) =>
    request<MCPSettings>("/mcp/settings", {
      method: "PUT",
      body: JSON.stringify(body),
    }),
};
