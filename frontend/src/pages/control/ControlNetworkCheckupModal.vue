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
import { api } from "@/services/api";
import { translate } from "@/services/i18n";
import type { NetworkCheckupResponse } from "@/services/types";
import {
  createIPDetailsLookup,
  normalizeIP,
  type IPDetails,
} from "@/utils/ipDetails";
import FlagText from "@/components/ui/FlagText.vue";

const props = defineProps<{ open: boolean }>();
const emit = defineEmits<{
  close: [];
  message: [message: string, type: "success" | "error" | "info"];
}>();

const titleId = useId();
const dialogEl = ref<HTMLDialogElement | null>(null);
const loading = ref(false);
const hostError = ref("");
const hostResult = ref<NetworkCheckupResponse | null>(null);
const hostIPDetails = ref<IPDetails | null>(null);
const browserIPv4 = ref("");
const browserIPv6 = ref("");
const browserIPDetails = ref<IPDetails | null>(null);
const browserError = ref("");
const rtcState = ref<"idle" | "checking" | "clear" | "leaked" | "unsupported">(
  "idle",
);
const rtcPublicIPs = ref<string[]>([]);
const browserTimezone = ref("");
const browserLanguage = ref("");

let activeControllers = new Set<AbortController>();
let activeRunId = 0;
let pressedOutside = false;

const supportsClosedBy =
  typeof HTMLDialogElement !== "undefined" &&
  "closedBy" in HTMLDialogElement.prototype;

const lookupIPDetails = createIPDetailsLookup(async (url) => {
  const response = await timedBrowserFetch(url);
  if (!response.ok) throw new Error("GeoIP lookup failed");
  return JSON.parse(response.body);
});

function abortActiveProbes() {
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
  const lower = ip.toLowerCase();
  if (!lower.includes(":")) return false;
  if (lower === "::1" || lower === "::") return false;
  if (
    lower.startsWith("fe80:") ||
    lower.startsWith("fc") ||
    lower.startsWith("fd")
  ) {
    return false;
  }
  return true;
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
  try {
    pc = new RTCPeerConnection({
      iceServers: [
        { urls: "stun:stun.cloudflare.com:3478" },
        { urls: "stun:stun.l.google.com:19302" },
      ],
    });
    pc.createDataChannel("checkup");
    const done = new Promise<void>((resolve) => {
      const timer = window.setTimeout(resolve, 2500);
      if (!pc) {
        clearTimeout(timer);
        resolve();
        return;
      }
      pc.onicecandidate = (event) => {
        if (!event.candidate) {
          clearTimeout(timer);
          resolve();
          return;
        }
        const cand = event.candidate.candidate || "";
        const match = cand.match(
          /candidate:\S+\s+\d+\s+\S+\s+\d+\s+([^\s]+)\s+\d+\s+typ\s+(\S+)/i,
        );
        if (!match) return;
        const rawHost = match[1];
        if (!rawHost || rawHost.endsWith(".local")) return;
        const normalized = normalizeIP(rawHost);
        if (normalized && isPublicIP(normalized)) {
          found.add(normalized);
        }
      };
      pc.onicegatheringstatechange = () => {
        if (pc?.iceGatheringState === "complete") {
          clearTimeout(timer);
          resolve();
        }
      };
    });
    const offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    await done;
  } catch {
    if (runId !== activeRunId) return;
    rtcState.value = "unsupported";
    return;
  } finally {
    try {
      pc?.close();
    } catch {
      // ignore close errors
    }
  }
  if (runId !== activeRunId) return;
  rtcPublicIPs.value = Array.from(found);
  rtcState.value = rtcPublicIPs.value.length > 0 ? "leaked" : "clear";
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
    const details = await lookupIPDetails(primary);
    if (runId === activeRunId) browserIPDetails.value = details;
  } catch {
    // optional GeoIP enrichment
  }
}

async function runCheckup() {
  abortActiveProbes();
  const runId = ++activeRunId;
  loading.value = true;
  hostError.value = "";
  hostResult.value = null;
  hostIPDetails.value = null;
  browserIPv4.value = "";
  browserIPv6.value = "";
  browserIPDetails.value = null;
  browserError.value = "";
  rtcPublicIPs.value = [];
  rtcState.value = "checking";

  const hostController = new AbortController();
  activeControllers.add(hostController);

  const hostTask = (async () => {
    try {
      const res = await api.runNetworkCheckup(hostController.signal);
      if (runId !== activeRunId) return;
      hostResult.value = res;
      const primary = res.egress.ipv4 || res.egress.ipv6;
      if (primary) {
        try {
          const details = await lookupIPDetails(primary);
          if (runId === activeRunId) hostIPDetails.value = details;
        } catch {
          // optional GeoIP enrichment
        }
      }
    } catch (err: any) {
      if (runId !== activeRunId || hostController.signal.aborted) return;
      hostError.value = translate(
        "后端体检请求失败: {0}",
        err?.message || "unknown",
      );
    } finally {
      activeControllers.delete(hostController);
    }
  })();

  await Promise.allSettled([hostTask, probeBrowserEgress(runId)]);
  if (runId === activeRunId) {
    loading.value = false;
  }
}

const rtcLeakedExternalIPs = computed(() => {
  const hostV4 = hostResult.value?.egress.ipv4 || "";
  const hostV6 = hostResult.value?.egress.ipv6 || "";
  return rtcPublicIPs.value.filter((ip) => ip !== hostV4 && ip !== hostV6);
});

const egressMismatch = computed(() => {
  const hostV4 = hostResult.value?.egress.ipv4 || "";
  const brV4 = browserIPv4.value || "";
  return Boolean(hostV4 && brV4 && hostV4 !== brV4);
});

const ipv6Mismatch = computed(() => {
  const hostV6 = hostResult.value?.egress.ipv6 || "";
  const brV6 = browserIPv6.value || "";
  if (!brV6) return false;
  if (!hostResult.value?.core_running) return false;
  return !hostV6 || hostV6 !== brV6;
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
  if (loading.value && !hostResult.value && !browserIPv4.value) {
    return { tone: "loading", title: translate("正在执行网络体检…") };
  }
  if (egressMismatch.value) {
    return {
      tone: "error",
      title: translate("出口不一致：宿主/核心与浏览器走了不同出口"),
    };
  }
  if (rtcLeakedExternalIPs.value.length > 0) {
    return {
      tone: "error",
      title: translate("检测到 WebRTC 公网地址泄露"),
    };
  }
  if (dnsLeakDetected.value) {
    return {
      tone: "warn",
      title: translate("检测到 DNS 潜在泄露：代理在海外但 DNS 解析落回国内"),
    };
  }
  if (ipv6Mismatch.value) {
    return {
      tone: "warn",
      title: translate("检测到 IPv6 潜在泄露或地址族不一致"),
    };
  }
  if (proxyEqualsDirect.value) {
    return {
      tone: "warn",
      title: translate("代理出口与物理直连 IP 相同，请确认节点与分流规则"),
    };
  }
  if (hostResult.value && !hostResult.value.core_running) {
    return {
      tone: "warn",
      title: translate("核心未运行，当前体检反映物理直连环境"),
    };
  }
  const targets = hostResult.value?.targets || [];
  if (targets.some((t) => t.state !== "ok")) {
    return {
      tone: "warn",
      title: translate("部分目标站受限或不可达，请查看分阶段明细"),
    };
  }
  if (
    hostResult.value?.egress.available &&
    (browserIPv4.value || browserIPv6.value)
  ) {
    return {
      tone: "ok",
      title: translate("宿主与浏览器出口一致，未发现明显泄露"),
    };
  }
  return {
    tone: "warn",
    title: translate("未能获取完整对照结果，请稍后重试"),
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
  activeRunId++;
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
      class="flex items-start justify-between gap-3 border-b border-[var(--border-light)] px-5 py-4"
    >
      <div class="min-w-0">
        <h1
          :id="titleId"
          class="flex items-center gap-2 text-base font-semibold text-[var(--text-primary)]"
        >
          <ShieldCheck
            :size="18"
            class="shrink-0 text-[var(--color-primary)]"
          />
          <span>{{ translate("网络防漏体检") }}</span>
        </h1>
        <p class="mt-1 text-xs text-[var(--text-secondary)]">
          {{
            translate(
              "按需并行采样宿主/核心出口与当前浏览器出口，检查出口一致性、IPv6/WebRTC 泄露与目标站分阶段可达性。",
            )
          }}
        </p>
      </div>
      <div class="flex shrink-0 items-center gap-2">
        <button
          type="button"
          autofocus
          :disabled="loading"
          class="focus-ring inline-flex items-center gap-1.5 rounded-[var(--radius-control)] border border-[var(--border-default)] bg-[var(--bg-surface)] px-3 py-1.5 text-xs font-medium text-[var(--text-primary)] transition hover:bg-[var(--bg-inset)] disabled:opacity-50"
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

    <div class="flex-1 space-y-4 overflow-y-auto px-5 py-4">
      <!-- Verdict Banner -->
      <div
        class="flex items-center gap-2.5 rounded-[var(--radius-lg)] border px-3.5 py-2.5 text-sm font-medium"
        :class="{
          'border-[var(--border-default)] bg-[var(--bg-inset)] text-[var(--text-secondary)]':
            verdict.tone === 'loading',
          'border-emerald-500/30 bg-emerald-500/10 text-emerald-700 dark:text-emerald-300':
            verdict.tone === 'ok',
          'border-amber-500/30 bg-amber-500/10 text-amber-700 dark:text-amber-300':
            verdict.tone === 'warn',
          'border-rose-500/30 bg-rose-500/10 text-rose-700 dark:text-rose-300':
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
                  : translate("物理直连")
              }}
            </span>
          </header>

          <p v-if="hostError" class="text-xs text-rose-600 dark:text-rose-400">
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
                  (loading ? translate("检查中…") : translate("未检测到"))
                }}
              </dd>
            </div>
            <div
              v-if="hostIPDetails?.summary || hostResult?.egress.country"
              class="flex items-center justify-between gap-2"
            >
              <dt class="text-[var(--text-secondary)]">
                {{ translate("边缘节点") }}
              </dt>
              <dd class="flex min-w-0 items-center gap-1 truncate">
                <FlagText
                  v-if="hostIPDetails?.flag"
                  :text="hostIPDetails.flag"
                  class="shrink-0"
                />
                <span class="truncate">{{
                  hostIPDetails?.summary ||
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
                {{ translate("物理直连 IPv4") }}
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
                  class="inline-flex items-center gap-1 rounded-full px-2 py-0.5 font-mono text-[11px]"
                  :class="
                    dnsLeakDetected && (r.country || '').toUpperCase() === 'CN'
                      ? 'bg-amber-500/15 text-amber-700 dark:text-amber-300'
                      : 'bg-[var(--bg-inset)] text-[var(--text-secondary)]'
                  "
                  :title="r.organization || r.ip"
                >
                  <span>{{ r.ip }}</span>
                  <span v-if="r.country">· {{ r.country }}</span>
                </span>
              </dd>
              <dd v-else class="text-[var(--text-tertiary)]">
                {{
                  loading
                    ? translate("检查中…")
                    : hostResult?.dns_error || translate("未观测到 DNS 解析器")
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
            class="text-xs text-rose-600 dark:text-rose-400"
          >
            {{ browserError }}
          </p>
          <dl class="space-y-1.5 text-xs">
            <div class="flex items-center justify-between gap-2">
              <dt class="text-[var(--text-secondary)]">IPv4</dt>
              <dd
                class="truncate font-mono font-semibold tabular-nums"
                :class="egressMismatch && 'text-rose-600 dark:text-rose-400'"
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
                :class="ipv6Mismatch && 'text-amber-600 dark:text-amber-400'"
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
                  'text-emerald-700 dark:text-emerald-300':
                    rtcState === 'clear' ||
                    (rtcState === 'leaked' &&
                      rtcLeakedExternalIPs.length === 0),
                  'text-rose-600 dark:text-rose-400':
                    rtcLeakedExternalIPs.length > 0,
                  'text-[var(--text-secondary)]':
                    rtcState === 'checking' || rtcState === 'unsupported',
                }"
              >
                <template v-if="rtcState === 'checking'">
                  {{ translate("检查中…") }}
                </template>
                <template v-else-if="rtcLeakedExternalIPs.length > 0">
                  {{ translate("发现公网暴露") }} ({{
                    rtcLeakedExternalIPs.join(", ")
                  }})
                </template>
                <template v-else-if="rtcState === 'unsupported'">
                  {{ translate("不支持或已禁用") }}
                </template>
                <template v-else>
                  {{ translate("未发现公网泄露") }}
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
                class="shrink-0 text-emerald-600 dark:text-emerald-400"
              />
              <AlertTriangle
                v-else-if="item.state === 'blocked'"
                :size="14"
                class="shrink-0 text-amber-600 dark:text-amber-400"
              />
              <XCircle
                v-else
                :size="14"
                class="shrink-0 text-rose-600 dark:text-rose-400"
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
            <div class="flex items-center gap-2 tabular-nums">
              <span
                class="rounded-full px-2 py-0.5 text-[11px] font-medium"
                :class="{
                  'bg-emerald-500/10 text-emerald-700 dark:text-emerald-300':
                    item.state === 'ok',
                  'bg-amber-500/10 text-amber-700 dark:text-amber-300':
                    item.state === 'blocked',
                  'bg-rose-500/10 text-rose-700 dark:text-rose-300':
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
