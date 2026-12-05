import { translate } from "@/services/i18n";
import { onBeforeUnmount, ref, watch, type Ref } from "vue";
import {
  getClashClient,
  type ConnectionsSnapshot,
  type ProxyMap,
} from "@/services/clash";
import { computeProxyChainRates } from "@/utils/controlActivity";

export function useControlActivity(isRunning: Ref<boolean>) {
  const connections = ref<ConnectionsSnapshot | null>(null);
  const proxies = ref<ProxyMap | null>(null);
  const proxyRates = ref<Record<string, number>>({});
  const connectionError = ref("");
  const proxyError = ref("");
  const client = getClashClient();
  let generation = 0;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let controller: AbortController | undefined;
  let pendingImmediate = false;
  let lastSnapshotAt = 0;

  function stop() {
    generation++;
    clearTimeout(timer);
    pendingImmediate = false;
    controller?.abort();
    controller = undefined;
  }

  async function refresh() {
    if (!isRunning.value) return;
    if (controller) {
      pendingImmediate = true;
      return;
    }
    clearTimeout(timer);
    const run = generation;
    const request = new AbortController();
    controller = request;
    const [connectionResult, proxyResult] = await Promise.allSettled([
      client.getConnections(request.signal),
      client.getProxies(request.signal),
    ]);
    if (run !== generation) return;
    controller = undefined;
    const now = Date.now();
    if (connectionResult.status === "fulfilled") {
      const next = connectionResult.value;
      proxyRates.value =
        lastSnapshotAt > 0
          ? computeProxyChainRates(connections.value, next, now - lastSnapshotAt)
          : {};
      lastSnapshotAt = now;
      connections.value = next;
      connectionError.value = "";
    } else {
      connections.value = null;
      proxyRates.value = {};
      lastSnapshotAt = 0;
      connectionError.value =
        connectionResult.reason?.message || translate("连接读取失败");
    }
    proxies.value =
      proxyResult.status === "fulfilled" ? proxyResult.value.proxies : null;
    proxyError.value =
      proxyResult.status === "rejected"
        ? proxyResult.reason?.message || translate("策略组读取失败")
        : "";
    if (pendingImmediate) {
      pendingImmediate = false;
      void refresh();
      return;
    }
    timer = setTimeout(refresh, 2500);
  }

  watch(
    isRunning,
    () => {
      stop();
      connections.value = null;
      proxies.value = null;
      proxyRates.value = {};
      lastSnapshotAt = 0;
      connectionError.value = "";
      proxyError.value = "";
      void refresh();
    },
    { immediate: true },
  );
  onBeforeUnmount(stop);

  return {
    connections,
    proxies,
    proxyRates,
    connectionError,
    proxyError,
    refresh,
  };
}
