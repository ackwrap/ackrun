import { translate } from "./i18n.ts";
import { ref } from "vue";

export const apiTokenRequired = ref(false);
export const managementTokenPrefix = "#access_token=";

// Consume the LuCI link before Vue Router records the initial URL in history.
export function takeManagementToken(): string | undefined {
  const url = new URL(window.location.href);
  if (!url.hash.startsWith(managementTokenPrefix)) return;

  const token = url.hash.slice(managementTokenPrefix.length);
  url.hash = "";
  // A fragment-only navigation may already have stored the link in router state.
  window.history.replaceState(null, "", url);
  return /^[A-Za-z0-9._~-]{16,128}$/.test(token) ? token : undefined;
}

export async function authenticatedFetch(
  input: RequestInfo | URL,
  init: RequestInit = {},
): Promise<Response> {
  const response = await fetch(input, { credentials: "same-origin", ...init });
  if (response.status === 401) apiTokenRequired.value = true;
  return response;
}

export async function establishAPISession(
  token: string,
  signal?: AbortSignal,
): Promise<void> {
  const response = await authenticatedFetch("/api/v1/runtime", {
    headers: { Authorization: `Bearer ${token}` },
    cache: "no-store",
    redirect: "error",
    signal,
  });
  if (response.ok) return;
  const body = await response.json().catch(() => null);
  throw new Error(
    body?.error?.message ||
      translate("API Token 验证失败 ({0})", response.status),
  );
}
