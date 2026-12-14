import { onBeforeUnmount, onMounted, reactive } from "vue";
import { displayLanguage, translate } from "./i18n";

export interface NativeVpnState {
  connected: boolean;
  connecting: boolean;
  ready: boolean;
  message: string;
  error: string;
  errorEn?: string;
  errorZh?: string;
}

function vpnError(state: Partial<NativeVpnState>): string {
  const localized = displayLanguage.value === "en" ? state.errorEn : state.errorZh;
  if (typeof localized === "string") return localized;
  return typeof state.error === "string" ? state.error : "";
}

interface AckwrapMobileBridge {
  getVpnState?: () => string;
  toggleVpn?: () => void;
  connectVpn?: () => void;
  disconnectVpn?: () => void;
  setTheme?: (theme: "dark" | "light") => void;
  notifyAppReady?: () => void;
}

declare global {
  interface Window {
    AckwrapMobile?: AckwrapMobileBridge;
    __ackwrapHandleBack?: () => boolean;
  }
}

export function hasNativeMobileShell(): boolean {
  return typeof window !== "undefined" && Boolean(window.AckwrapMobile);
}

export function syncNativeShellTheme(theme: "dark" | "light"): void {
  try {
    window.AckwrapMobile?.setTheme?.(theme);
  } catch {
    // Ignore bridge errors on unsupported hosts.
  }
}

export function notifyNativeAppReady(): void {
  try {
    window.AckwrapMobile?.notifyAppReady?.();
  } catch {
    // Ignore bridge errors on unsupported hosts.
  }
}

export function toggleNativeMobileVpn(): void {
  try {
    window.AckwrapMobile?.toggleVpn?.();
  } catch {
    // Ignore bridge errors on unsupported hosts.
  }
}

export function getNativeMobileVpnSnapshot(): Partial<NativeVpnState> | null {
  if (!hasNativeMobileShell()) return null;
  try {
    return parseVpnState(window.AckwrapMobile?.getVpnState?.());
  } catch {
    return null;
  }
}

let activeVpnWaiters = 0;

function waitForNativeVpnTarget(
  targetConnected: boolean,
  trigger: () => void,
  timeoutMs = 30000,
): Promise<void> {
  if (!hasNativeMobileShell()) {
    return Promise.reject(new Error(translate("系统 VPN 服务不可用")));
  }
  const current = getNativeMobileVpnSnapshot();
  if (current && !current.connecting && current.connected === targetConnected) {
    return Promise.resolve();
  }
  return new Promise<void>((resolve, reject) => {
    let settled = false;
    activeVpnWaiters++;
    const cleanup = () => {
      if (settled) return;
      settled = true;
      window.clearTimeout(timer);
      window.removeEventListener("ackwrap-mobile-vpn", handleEvent);
      queueMicrotask(() => {
        activeVpnWaiters = Math.max(0, activeVpnWaiters - 1);
      });
    };
    const handleEvent = (event: Event) => {
      const detail = parseVpnState((event as CustomEvent).detail);
      if (!detail || detail.connecting) return;
      if (detail.connected === targetConnected) {
        cleanup();
        resolve();
      } else {
        cleanup();
        reject(new Error(vpnError(detail) || translate("VPN 操作失败")));
      }
    };
    const timer = window.setTimeout(() => {
      cleanup();
      reject(new Error(translate("VPN 操作超时")));
    }, timeoutMs);
    window.addEventListener("ackwrap-mobile-vpn", handleEvent);
    try {
      trigger();
    } catch (error) {
      cleanup();
      reject(error instanceof Error ? error : new Error(String(error)));
    }
  });
}

export function connectNativeMobileVpn(): Promise<void> {
  return waitForNativeVpnTarget(true, () => {
    const bridge = window.AckwrapMobile;
    if (bridge?.connectVpn) bridge.connectVpn();
    else bridge?.toggleVpn?.();
  });
}

export function disconnectNativeMobileVpn(): Promise<void> {
  return waitForNativeVpnTarget(false, () => {
    const bridge = window.AckwrapMobile;
    if (bridge?.disconnectVpn) bridge.disconnectVpn();
    else bridge?.toggleVpn?.();
  });
}

function parseVpnState(raw: unknown): Partial<NativeVpnState> | null {
  if (!raw) return null;
  if (typeof raw === "string") {
    try {
      return JSON.parse(raw) as Partial<NativeVpnState>;
    } catch {
      return null;
    }
  }
  if (typeof raw === "object") {
    return raw as Partial<NativeVpnState>;
  }
  return null;
}

export function useNativeMobileVpn(onError?: (message: string) => void) {
  const isNative = hasNativeMobileShell();
  const state = reactive<NativeVpnState>({
    connected: false,
    connecting: false,
    ready: false,
    message: "",
    error: "",
  });
  let reportedError = "";

  function applyState(raw: unknown, reportErrors = true) {
    const parsed = parseVpnState(raw);
    if (!parsed) return;
    if (typeof parsed.connected === "boolean")
      state.connected = parsed.connected;
    if (typeof parsed.connecting === "boolean") {
      state.connecting = parsed.connecting;
      if (parsed.connecting) reportedError = "";
    }
    if (typeof parsed.ready === "boolean") state.ready = parsed.ready;
    if (typeof parsed.message === "string") state.message = parsed.message;
    const nextError = vpnError(parsed);
    if (!nextError) {
      reportedError = "";
    } else if (
      reportErrors &&
      nextError !== reportedError &&
      activeVpnWaiters === 0
    ) {
      reportedError = nextError;
      onError?.(nextError);
    }
    state.error = nextError;
  }

  if (isNative) {
    try {
      applyState(window.AckwrapMobile?.getVpnState?.(), false);
    } catch {
      // Ignore initial snapshot errors on unsupported hosts.
    }
  }

  function handleEvent(event: Event) {
    applyState((event as CustomEvent).detail);
  }

  onMounted(() => {
    if (!isNative) return;
    try {
      applyState(window.AckwrapMobile?.getVpnState?.(), false);
    } catch {
      // Ignore snapshot errors on unsupported hosts.
    }
    window.addEventListener("ackwrap-mobile-vpn", handleEvent);
  });

  onBeforeUnmount(() => {
    if (!isNative) return;
    window.removeEventListener("ackwrap-mobile-vpn", handleEvent);
  });

  return {
    isNative,
    state,
    toggle: toggleNativeMobileVpn,
  };
}

export function registerNativeBackHandler(handler: () => boolean): () => void {
  if (!hasNativeMobileShell()) return () => {};
  window.__ackwrapHandleBack = handler;
  return () => {
    if (window.__ackwrapHandleBack === handler) {
      delete window.__ackwrapHandleBack;
    }
  };
}
