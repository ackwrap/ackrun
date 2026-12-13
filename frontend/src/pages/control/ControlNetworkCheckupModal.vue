<script setup lang="ts">
import { computed, onBeforeUnmount, ref, useId, watch } from "vue";
import {
  AlertTriangle,
  CheckCircle2,
  Globe2,
  LoaderCircle,
  RefreshCw,
  ShieldAlert,
  ShieldCheck,
  X,
  XCircle,
} from "lucide-vue-next";
import { api, ApiRequestError } from "@/services/api";
import { translate } from "@/services/i18n";
import type { NetworkCheckupResponse } from "@/services/types";
import { normalizeIP, parseIPDetails, type IPDetails } from "@/utils/ipDetails";
import FlagText from "@/components/ui/FlagText.vue";

const props = defineProps<{ open: boolean }>();
const emit = defineEmits<{ close: [] }>();

const titleId = useId();
const dialogEl = ref<HTMLDialogElement | null>(null);
const loading = ref(false);
const hostError = ref("");
const hostResult = ref<NetworkCheckupResponse | null>(null);
const browserIPv4 = ref("");
const browserIPv6 = ref("");
const browserIPDetails = ref<IPDetails | null>(null);
const browserError = ref("");
const rtcState = ref<
  "idle" | "checking" | "complete" | "timeout" | "unsupported"
>("idle");
const rtcPublicIPs = ref<string[]>([]);
const browserTimezone = ref("");
const browserLanguage = ref("");

const activeControllers = new Set<AbortController>();
let stopRTC: (() => void) | undefined;
let activeRunId = 0;
let pressedOutside = false;

const supportsClosedBy =
  typeof HTMLDialogElement !== "undefined" &&
  "closedBy" in HTMLDialogElement.prototype;

function abortActiveProbes() {
  activeRunId++;
  stopRTC?.();
  stopRTC = undefined;
  activeControllers.forEach((c) => c.abort());
  activeControllers.clear();
}

async function timedBrowserFetch(url: string, timeoutMs = 6000) {
  const controller = new AbortController();
  activeControllers.add(controller);
  const timer = window.setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(url, {
      cache: "no-store",
      signal: controller.signal,
    });
    const body = await response.text();
    return { ok: response.ok, body };
  } finally {
    clearTimeout(timer);
    activeControllers.delete(controller);
  }
}

function isPublicIPv4(ip: string): boolean {
  const parts = ip.split(".").map(Number);
  if (
    parts.length !== 4 ||
    parts.some((n) => !Number.isInteger(n) || n < 0 || n > 255)
  ) {
    return false;
  }
  const [a, b] = parts;
  if (a === 10 || a === 127 || a === 0) return false;
  if (a === 169 && b === 254) return false;
  if (a === 172 && b >= 16 && b <= 31) return false;
  if (a === 192 && b === 168) return false;
  if (a === 100 && b >= 64 && b <= 127) return false;
  if (a >= 224) return false;
  return true;
}

function isPublicIPv6(ip: string): boolean {
  // Only globally routed unicast candidates, not link-local, ULA or mapped IPv4.
  return /^[23][0-9a-f]{3}:/i.test(ip);
}

function isPublicIP(ip: string): boolean {
  return ip.includes(":") ? isPublicIPv6(ip) : isPublicIPv4(ip);
}

async function probeBrowserWebRTC(runId: number) {
  if (typeof RTCPeerConnection === "undefined") {
    rtcState.value = "unsupported";
    return;
  }
  rtcState.value = "checking";
  const found = new Set<string>();
  let pc: RTCPeerConnection | null = null;
  let timer: number | undefined;
  let completed = false;
  try {
    pc = new RTCPeerConnection({
      iceServers: [
        { urls: "stun:stun.cloudflare.com:3478" },
        { urls: "stun:stun.l.google.com:19302" },
      ],
    });
    pc.createDataChannel("checkup");
    const peer = pc;
    const done = new Promise<void>((resolve, reject) => {
      stopRTC = resolve;
      timer = window.setTimeout(resolve, 2500);
      const finish = () => {
        completed = true;
        resolve();
      };
      peer.onicecandidate = ({ candidate }) => {
        if (!candidate) return finish();
        const normalized = normalizeIP(
          candidate.address || candidate.candidate.split(/\s+/)[4],
        );
        if (normalized && isPublicIP(normalized)) found.add(normalized);
      };
      peer.onicegatheringstatechange = () => {
        if (peer.iceGatheringState === "complete") finish();
      };
      peer
        .createOffer()
        .then((offer) => {
          if (peer.signalingState !== "closed")
            return peer.setLocalDescription(offer);
        })
        .catch(reject);
    });
    await done;
  } catch {
    if (runId !== activeRunId) return;
    rtcState.value = "unsupported";
    return;
  } finally {
    clearTimeout(timer);
    if (runId === activeRunId) stopRTC = undefined;
    pc?.close();
  }
  if (runId !== activeRunId) return;
  rtcPublicIPs.value = Array.from(found);
  rtcState.value = completed ? "complete" : "timeout";
}

async function probeBrowserEgress(runId: number) {
  browserTimezone.value =
    Intl.DateTimeFormat().resolvedOptions().timeZone || "";
  browserLanguage.value = navigator.language || "";

  const v4Promise = (async () => {
    const endpoints = [
      {
        url: "https://api.ipify.org?format=json",
        parse: (body: string) => JSON.parse(body).ip || "",
      },
      {
        url: "https://api.ip.sb/ip",
        parse: (body: string) => body.trim(),
      },
    ];
    for (const ep of endpoints) {
      if (runId !== activeRunId) return;
      try {
        const res = await timedBrowserFetch(ep.url, 5000);
        if (!res.ok) continue;
        const ip = normalizeIP(ep.parse(res.body));
        if (ip && !ip.includes(":")) {
          if (runId === activeRunId) browserIPv4.value = ip;
          return;
        }
      } catch {
        // try next source
      }
    }
  })();

  const v6Promise = (async () => {
    try {
      const res = await timedBrowserFetch(
        "https://api6.ipify.org?format=json",
        4000,
      );
      if (!res.ok) return;
      const ip = normalizeIP(JSON.parse(res.body).ip || "");
      if (ip && ip.includes(":") && runId === activeRunId) {
        browserIPv6.value = ip;
      }
    } catch {
      // IPv6 unavailable is normal on IPv4-only networks
    }
  })();

  await Promise.allSettled([v4Promise, v6Promise, probeBrowserWebRTC(runId)]);
  if (runId !== activeRunId) return;

  const primary = browserIPv4.value || browserIPv6.value;
  if (!primary) {
    browserError.value = translate("未获取到出口 IP");
    return;
  }
  try {
    // The provider can describe its own caller. Do not forward an address
    // observed by a different provider or by a remote management host.
    const res = await timedBrowserFetch("https://api.ip.sb/geoip", 2500);
    if (res.ok && runId === activeRunId) {
      browserIPDetails.value = parseIPDetails(JSON.parse(res.body), primary);
    }
  } catch {
    // optional GeoIP enrichment
  }
}

async function runCheckup() {
  abortActiveProbes();
  const runId = activeRunId;
  loading.value = true;
  hostError.value = "";
  hostResult.value = null;
  browserIPv4.value = "";
  browserIPv6.value = "";
  browserIPDetails.value = null;
  browserError.value = "";
  rtcPublicIPs.value = [];
  rtcState.value = "checking";

  const hostController = new AbortController();
  activeControllers.add(hostController);
  const timeout = window.setTimeout(() => hostController.abort(), 15000);

  const hostTask = (async () => {
    try {
      const res = await api.runNetworkCheckup(hostController.signal);
      if (runId !== activeRunId) return;
      if (!res?.egress || !Array.isArray(res.targets)) {
        hostError.value = translate("后端体检请求失败");
        return;
      }
      hostResult.value = res;
    } catch (err) {
      if (runId !== activeRunId) return;
      hostError.value = hostController.signal.aborted
        ? translate("请求超时")
        : err instanceof ApiRequestError && err.status === 409
          ? translate("核心不可用或已切换，请重新体检")
          : translate("后端体检请求失败");
    } finally {
      clearTimeout(timeout);
      activeControllers.delete(hostController);
    }
  })();

  await Promise.allSettled([hostTask, probeBrowserEgress(runId)]);
  if (runId === activeRunId) {
    loading.value = false;
  }
}

const rtcUnverified = computed(() => {
  const host = hostResult.value;
  return (
    !host?.core_running ||
    !host.egress.available ||
    rtcState.value !== "complete" ||
    rtcPublicIPs.value.some(
      (ip) => !(ip.includes(":") ? host.egress.ipv6 : host.egress.ipv4),
    )
  );
});

const proxyWithoutObservedIPv6 = computed(
  () =>
    hostResult.value?.probe_path === "core_default" &&
    !hostResult.value.egress.ipv6 &&
    !!hostResult.value.egress.ipv4,
);

function ipv6ProbeLabel(error?: string) {
  switch (error) {
    case "unsupported_address_family":
      return translate("不支持 IPv6");
    case "network_unreachable":
      return translate("IPv6 网络不可达");
    case "timeout":
      return translate("请求超时");
    case "connection_reset":
    case "connection_closed":
    case "connection_refused":
      return translate("IPv6 连接失败");
    default:
      return error ? translate("IPv6 探测失败") : translate("未检测到");
  }
}

const rtcMismatches = computed(() => {
  const host = hostResult.value;
  if (!host?.core_running || !host.egress.available) return [];
  return rtcPublicIPs.value.filter((ip) => {
    const isV6 = ip.includes(":");
    const refIP = isV6 ? host.egress.ipv6 : host.egress.ipv4;
    if (refIP) return ip !== refIP;
    return isV6 && proxyWithoutObservedIPv6.value;
  });
});

const egressMismatch = computed(() => {
  const hostV4 = hostResult.value?.egress.ipv4 || "";
  const brV4 = browserIPv4.value || "";
  return Boolean(hostV4 && brV4 && hostV4 !== brV4);
});

const ipv6Mismatch = computed(() => {
  const host = hostResult.value;
  if (!host?.core_running || !host.egress.available) return false;
  const hostV6 = host.egress.ipv6 || "";
  const brV6 = browserIPv6.value || "";
  if (!brV6) return false;
  if (hostV6) return hostV6 !== brV6;
  return proxyWithoutObservedIPv6.value;
});

const proxyEqualsDirect = computed(() => {
  const res = hostResult.value;
  if (!res || !res.core_running || res.probe_path !== "core_default") {
    return false;
  }
  const proxyIP = res.egress.ipv4 || "";
  const directIP = res.direct_egress?.ipv4 || "";
  return Boolean(proxyIP && directIP && proxyIP === directIP);
});

const dnsLeakDetected = computed(() => {
  const res = hostResult.value;
  if (!res || !res.core_running || res.probe_path !== "core_default") {
    return false;
  }
  const egressCountry = (res.egress.country || "").toUpperCase();
  if (!egressCountry || egressCountry === "CN") return false;
  return (res.resolvers || []).some(
    (item) => (item.country || "").toUpperCase() === "CN",
  );
});

const verdict = computed<{
  tone: "loading" | "ok" | "warn" | "error";
  title: string;
}>(() => {
  if (loading.value) {
    return { tone: "loading", title: translate("正在执行网络体检…") };
  }
  const host = hostResult.value;
  const incomplete = {
    tone: "warn",
    title: translate("未能获取完整对照结果，请稍后重试"),
  } as const;
  if (!host) return incomplete;
  if (!host.core_running) {
    return {
      tone: "warn",
      title: translate("核心未运行，当前体检仅反映系统网络"),
    };
  }
  if (!host.egress.available) return incomplete;
  if (egressMismatch.value) {
    return {
      tone: "error",
      title: translate("出口不一致：宿主/核心与浏览器走了不同出口"),
    };
  }
  if (rtcMismatches.value.length > 0) {
    return {
      tone: "error",
      title: translate("WebRTC 公网地址与核心出口不一致"),
    };
  }
  if (ipv6Mismatch.value) {
    return {
      tone: "warn",
      title: translate("IPv6 出口不一致，请检查 IPv6 路由"),
    };
  }
  if (dnsLeakDetected.value) {
    return {
      tone: "warn",
      title: translate(
        "观测到中国大陆 DNS 解析器，与出口地区不同，请核对 DNS 分流",
      ),
    };
  }
  if (proxyEqualsDirect.value) {
    return {
      tone: "warn",
      title: translate("核心与系统出口 IPv4 相同，请核对节点与规则"),
    };
  }
  const targets = host.targets;
  if (targets.some((t) => t.state !== "ok")) {
    return {
      tone: "warn",
      title: translate("部分目标站受限或不可达，请查看分阶段明细"),
    };
  }
  if (
    (!browserIPv4.value && !browserIPv6.value) ||
    (host.egress.ipv4 || "") !== browserIPv4.value ||
    (host.egress.ipv6 || "") !== browserIPv6.value ||
    host.dns_error ||
    !host.resolvers?.length ||
    !targets.length ||
    (host.probe_path === "core_default" &&
      host.egress.ipv4 &&
      !host.direct_egress?.ipv4) ||
    rtcUnverified.value
  )
    return incomplete;
  return {
    tone: "ok",
    title: translate("宿主与浏览器出口一致，未发现明显泄露"),
  };
});

function stageLabel(stage: string) {
  switch (stage) {
    case "dns":
      return translate("阶段：DNS");
    case "connection":
      return translate("阶段：连接");
    case "tls":
      return translate("阶段：TLS");
    default:
      return translate("阶段：响应");
  }
}

function targetStateLabel(state: string) {
  if (state === "ok") return translate("可达");
  if (state === "blocked") return translate("受限");
  return translate("失败");
}

function isOutsideDialog(e: PointerEvent, dialog: HTMLDialogElement) {
  const r = dialog.getBoundingClientRect();
  return (
    e.clientX < r.left ||
    e.clientX > r.right ||
    e.clientY < r.top ||
    e.clientY > r.bottom
  );
}

function onPointerDown(e: PointerEvent) {
  if (supportsClosedBy || !dialogEl.value) return;
  pressedOutside = isOutsideDialog(e, dialogEl.value);
}

function onPointerUp(e: PointerEvent) {
  if (supportsClosedBy || !dialogEl.value) return;
  if (pressedOutside && isOutsideDialog(e, dialogEl.value)) {
    dialogEl.value.close();
  }
  pressedOutside = false;
}

function closeDialog() {
  dialogEl.value?.close();
}

function onNativeClose() {
  if (dialogEl.value) dialogEl.value.returnValue = "";
  abortActiveProbes();
  loading.value = false;
  if (props.open) emit("close");
}

watch(
  () => props.open,
  (isOpen) => {
    const dialog = dialogEl.value;
    if (!dialog) return;
    if (isOpen) {
      if (!dialog.open) dialog.showModal();
      void runCheckup();
    } else if (dialog.open) {
      dialog.close();
    }
  },
);

onBeforeUnmount(() => {
  abortActiveProbes();
  if (dialogEl.value?.open) {
    dialogEl.value.close();
  }
});
</script>

<template>
  <dialog
    ref="dialogEl"
    v-bind="{ closedby: 'any' } as any"
    :aria-labelledby="titleId"
    class="aw-checkup-dialog m-auto max-h-[calc(100dvh-2rem)] w-[min(760px,calc(100vw-2rem))] flex-col overflow-hidden rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-elevated)] p-0 text-[var(--text-primary)] shadow-[var(--shadow-xl)]"
    @close="onNativeClose"
    @pointerdown="onPointerDown"
    @pointerup="onPointerUp"
  >
    <header
      class="grid shrink-0 grid-cols-[1fr_auto] items-center gap-x-2 gap-y-1 border-b border-[var(--border-light)] px-4 py-3 sm:px-5"
    >
      <h1
        :id="titleId"
        class="flex items-center gap-2 text-base font-semibold text-[var(--text-primary)]"
      >
        <ShieldCheck :size="18" class="shrink-0 text-[var(--color-primary)]" />
        <span>{{ translate("网络防漏体检") }}</span>
      </h1>
      <p class="col-span-2 row-start-2 text-xs text-[var(--text-secondary)]">
        {{
          translate(
            "按需并行采样宿主/核心出口与当前浏览器出口，检查出口一致性、IPv6/WebRTC 泄露与目标站分阶段可达性。",
          )
        }}
      </p>
      <div class="flex shrink-0 items-center gap-1">
        <button
          type="button"
          autofocus
          :disabled="loading"
          class="focus-ring inline-flex items-center gap-1.5 rounded-[var(--radius-control)] border border-[var(--border-default)] bg-[var(--bg-surface)] px-2 py-1.5 text-xs font-medium text-[var(--text-primary)] transition hover:bg-[var(--bg-inset)] disabled:opacity-50"
          @click="runCheckup"
        >
          <RefreshCw
            :size="13"
            :class="loading && 'motion-safe:animate-spin'"
          />
          <span>{{
            loading ? translate("体检中…") : translate("重新体检")
          }}</span>
        </button>
        <button
          type="button"
          class="focus-ring grid size-8 place-items-center rounded-[var(--radius-control)] text-[var(--text-secondary)] hover:bg-[var(--bg-inset)]"
          :aria-label="translate('点击关闭')"
          @click="closeDialog"
        >
          <X :size="16" aria-hidden="true" />
        </button>
      </div>
    </header>

    <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-4 py-4 sm:px-5">
      <!-- Verdict Banner -->
      <div
        role="status"
        class="flex items-center gap-2.5 rounded-[var(--radius-lg)] border px-3.5 py-2.5 text-sm font-medium"
        :class="{
          'border-[var(--border-default)] bg-[var(--bg-inset)] text-[var(--text-secondary)]':
            verdict.tone === 'loading',
          'border-[var(--border-default)] bg-[var(--color-success-bg)] text-[var(--color-success)]':
            verdict.tone === 'ok',
          'border-[var(--border-default)] bg-[var(--color-warning-bg)] text-[var(--color-warning)]':
            verdict.tone === 'warn',
          'border-[var(--border-default)] bg-[var(--color-error-bg)] text-[var(--color-error)]':
            verdict.tone === 'error',
        }"
      >
        <LoaderCircle
          v-if="verdict.tone === 'loading'"
          :size="16"
          class="shrink-0 motion-safe:animate-spin"
        />
        <CheckCircle2
          v-else-if="verdict.tone === 'ok'"
          :size="16"
          class="shrink-0"
        />
        <AlertTriangle
          v-else-if="verdict.tone === 'warn'"
          :size="16"
          class="shrink-0"
        />
        <ShieldAlert v-else :size="16" class="shrink-0" />
        <span class="min-w-0 flex-1">{{ verdict.title }}</span>
      </div>

      <!-- Side-by-side comparison -->
      <div class="grid grid-cols-1 gap-3 md:grid-cols-2">
        <!-- Host / Core side -->
        <section
          class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-3.5"
        >
          <header class="mb-2.5 flex items-center justify-between gap-2">
            <h2 class="flex items-center gap-1.5 text-sm font-semibold">
              <Globe2 :size="14" class="text-[var(--text-secondary)]" />
              <span>{{ translate("宿主 / 核心侧") }}</span>
            </h2>
            <span
              v-if="hostResult"
              class="rounded-full bg-[var(--bg-inset)] px-2 py-0.5 text-[11px] font-medium text-[var(--text-secondary)]"
            >
              {{
                hostResult.probe_path === "core_default"
                  ? translate("经核心默认出站")
                  : translate("直连")
              }}
            </span>
          </header>

          <p v-if="hostError" class="text-xs text-[var(--color-error)]">
            {{ hostError }}
          </p>
          <dl v-else class="space-y-1.5 text-xs">
            <div class="flex items-center justify-between gap-2">
              <dt class="text-[var(--text-secondary)]">IPv4</dt>
              <dd class="truncate font-mono font-semibold tabular-nums">
                {{
                  hostResult?.egress.ipv4 ||
                  (loading ? translate("检查中…") : translate("未检测到"))
                }}
              </dd>
            </div>
            <div class="flex items-center justify-between gap-2">
              <dt class="text-[var(--text-secondary)]">IPv6</dt>
              <dd class="truncate font-mono font-medium tabular-nums">
                {{
                  hostResult?.egress.ipv6 ||
                  (loading
                    ? translate("检查中…")
                    : ipv6ProbeLabel(hostResult?.egress.ipv6_error))
                }}
              </dd>
            </div>
            <div
              v-if="hostResult?.egress.country || hostResult?.egress.colo"
              class="flex items-center justify-between gap-2"
            >
              <dt class="text-[var(--text-secondary)]">
                {{ translate("边缘节点") }}
              </dt>
              <dd class="flex min-w-0 items-center gap-1 truncate">
                <span class="truncate">{{
                  [hostResult?.egress.country, hostResult?.egress.colo]
                    .filter(Boolean)
                    .join(" · ")
                }}</span>
              </dd>
            </div>
            <div
              v-if="hostResult?.egress.outbound"
              class="flex items-center justify-between gap-2"
            >
              <dt class="text-[var(--text-secondary)]">
                {{ translate("出站节点") }}
              </dt>
              <dd class="truncate font-medium">
                {{ hostResult.egress.outbound }}
              </dd>
            </div>
            <div
              v-if="hostResult?.direct_egress?.ipv4"
              class="flex items-center justify-between gap-2 border-t border-[var(--border-light)] pt-1.5"
            >
              <dt class="text-[var(--text-secondary)]">
                {{ translate("系统出口 IPv4") }}
              </dt>
              <dd
                class="truncate font-mono tabular-nums text-[var(--text-secondary)]"
              >
                {{ hostResult.direct_egress.ipv4 }}
              </dd>
            </div>
            <div class="border-t border-[var(--border-light)] pt-1.5">
              <dt class="mb-1 text-[var(--text-secondary)]">
                {{ translate("实测 DNS 解析器") }}
              </dt>
              <dd
                v-if="hostResult?.resolvers?.length"
                class="flex flex-wrap gap-1"
              >
                <span
                  v-for="r in hostResult.resolvers"
                  :key="r.ip"
                  class="inline-flex max-w-full items-center gap-1 rounded-full px-2 py-0.5 font-mono text-[11px]"
                  :class="
                    dnsLeakDetected && (r.country || '').toUpperCase() === 'CN'
                      ? 'bg-[var(--color-warning-bg)] text-[var(--color-warning)]'
                      : 'bg-[var(--bg-inset)] text-[var(--text-secondary)]'
                  "
                  :title="r.organization || r.ip"
                >
                  <span class="min-w-0 break-all">{{ r.ip }}</span>
                  <span v-if="r.country">· {{ r.country }}</span>
                </span>
              </dd>
              <dd v-else class="text-[var(--text-tertiary)]">
                {{
                  !hostResult && loading
                    ? translate("检查中…")
                    : hostResult?.dns_error &&
                        hostResult.dns_error !== "dns_no_resolvers"
                      ? translate("DNS 检测失败")
                      : translate("未观测到 DNS 解析器")
                }}
              </dd>
            </div>
          </dl>
        </section>

        <!-- Browser side -->
        <section
          class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-3.5"
        >
          <header class="mb-2.5 flex items-center justify-between gap-2">
            <h2 class="flex items-center gap-1.5 text-sm font-semibold">
              <ShieldCheck :size="14" class="text-[var(--text-secondary)]" />
              <span>{{ translate("当前浏览器侧") }}</span>
            </h2>
          </header>

          <p
            v-if="browserError && !browserIPv4 && !browserIPv6"
            class="text-xs text-[var(--color-error)]"
          >
            {{ browserError }}
          </p>
          <dl class="space-y-1.5 text-xs">
            <div class="flex items-center justify-between gap-2">
              <dt class="text-[var(--text-secondary)]">IPv4</dt>
              <dd
                class="truncate font-mono font-semibold tabular-nums"
                :class="egressMismatch && 'text-[var(--color-error)]'"
              >
                {{
                  browserIPv4 ||
                  (loading ? translate("检查中…") : translate("未检测到"))
                }}
              </dd>
            </div>
            <div class="flex items-center justify-between gap-2">
              <dt class="text-[var(--text-secondary)]">IPv6</dt>
              <dd
                class="truncate font-mono font-medium tabular-nums"
                :class="ipv6Mismatch && 'text-[var(--color-warning)]'"
              >
                {{
                  browserIPv6 ||
                  (loading ? translate("检查中…") : translate("未检测到"))
                }}
              </dd>
            </div>
            <div
              v-if="browserIPDetails?.summary"
              class="flex items-center justify-between gap-2"
            >
              <dt class="text-[var(--text-secondary)]">
                {{ translate("边缘节点") }}
              </dt>
              <dd class="flex min-w-0 items-center gap-1 truncate">
                <FlagText
                  v-if="browserIPDetails.flag"
                  :text="browserIPDetails.flag"
                  class="shrink-0"
                />
                <span class="truncate">{{ browserIPDetails.summary }}</span>
              </dd>
            </div>
            <div class="flex items-center justify-between gap-2">
              <dt class="text-[var(--text-secondary)]">
                {{ translate("WebRTC 候选") }}
              </dt>
              <dd
                class="truncate font-medium"
                :class="{
                  'text-[var(--color-success)]':
                    !rtcUnverified && !rtcMismatches.length,
                  'text-[var(--color-error)]': rtcMismatches.length > 0,
                  'text-[var(--text-secondary)]':
                    rtcUnverified && !rtcMismatches.length,
                }"
                :title="rtcPublicIPs.join(', ')"
              >
                <template
                  v-if="rtcState === 'checking' || (loading && !hostResult)"
                >
                  {{ translate("检查中…") }}
                </template>
                <template v-else-if="rtcMismatches.length > 0">
                  {{ translate("发现不同公网地址") }} ({{
                    rtcMismatches.join(", ")
                  }})
                </template>
                <template v-else-if="rtcState === 'unsupported'">
                  {{ translate("不支持或已禁用") }}
                </template>
                <template v-else-if="rtcState === 'timeout'">
                  {{ translate("请求超时") }}
                </template>
                <template v-else-if="rtcUnverified">
                  {{ translate("缺少可比出口") }}
                </template>
                <template v-else>
                  {{
                    rtcPublicIPs.length
                      ? translate("与出口一致")
                      : translate("未观测到公网地址")
                  }}
                </template>
              </dd>
            </div>
            <div
              v-if="browserTimezone || browserLanguage"
              class="flex items-center justify-between gap-2 border-t border-[var(--border-light)] pt-1.5"
            >
              <dt class="text-[var(--text-secondary)]">
                {{ translate("浏览器时区 / 语言") }}
              </dt>
              <dd class="truncate text-[var(--text-secondary)]">
                {{
                  [browserTimezone, browserLanguage].filter(Boolean).join(" · ")
                }}
              </dd>
            </div>
          </dl>
        </section>
      </div>

      <!-- Staged target diagnostics -->
      <section
        class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-3.5"
      >
        <h2 class="mb-2.5 text-sm font-semibold">
          {{ translate("目标站分阶段诊断") }}
        </h2>
        <div
          v-if="loading && !hostResult"
          class="flex items-center gap-2 py-4 text-xs text-[var(--text-secondary)]"
        >
          <LoaderCircle :size="14" class="motion-safe:animate-spin" />
          <span>{{ translate("正在执行网络体检…") }}</span>
        </div>
        <div
          v-else-if="hostResult?.targets?.length"
          class="divide-y divide-[var(--border-light)]"
        >
          <div
            v-for="item in hostResult.targets"
            :key="item.id"
            class="flex flex-wrap items-center justify-between gap-2 py-2 text-xs"
          >
            <div class="flex min-w-0 items-center gap-2">
              <CheckCircle2
                v-if="item.state === 'ok'"
                :size="14"
                class="shrink-0 text-[var(--color-success)]"
              />
              <AlertTriangle
                v-else-if="item.state === 'blocked'"
                :size="14"
                class="shrink-0 text-[var(--color-warning)]"
              />
              <XCircle
                v-else
                :size="14"
                class="shrink-0 text-[var(--color-error)]"
              />
              <span class="font-semibold">{{ item.name }}</span>
              <span class="truncate text-[var(--text-tertiary)]">{{
                item.observed_ip
                  ? [item.observed_ip, item.country, item.colo, item.protocol]
                      .filter(Boolean)
                      .join(" · ")
                  : item.host
              }}</span>
            </div>
            <div class="flex flex-wrap items-center gap-2 tabular-nums">
              <span
                class="rounded-full px-2 py-0.5 text-[11px] font-medium"
                :class="{
                  'bg-[var(--color-success-bg)] text-[var(--color-success)]':
                    item.state === 'ok',
                  'bg-[var(--color-warning-bg)] text-[var(--color-warning)]':
                    item.state === 'blocked',
                  'bg-[var(--color-error-bg)] text-[var(--color-error)]':
                    item.state === 'failed',
                }"
              >
                {{ targetStateLabel(item.state) }}
                <template v-if="item.http_status">
                  · HTTP {{ item.http_status }}</template
                >
              </span>
              <span class="text-[var(--text-secondary)]">{{
                stageLabel(item.stage)
              }}</span>
              <span class="text-[var(--text-tertiary)]"
                >{{ item.duration_ms }} ms</span
              >
            </div>
          </div>
        </div>
      </section>
    </div>
  </dialog>
</template>

<style scoped>
.aw-checkup-dialog[open] {
  display: flex;
}
.aw-checkup-dialog:modal {
  overscroll-behavior: contain;
}
.aw-checkup-dialog::backdrop {
  background: var(--bg-overlay);
  overflow: hidden;
  overscroll-behavior: contain;
}
</style>
