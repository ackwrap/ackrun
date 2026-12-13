<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onBeforeUnmount, onMounted, ref, watch } from "vue";
import {
  CircleAlert,
  CircleCheck,
  CircleDashed,
  Globe2,
  RefreshCw,
  ShieldCheck,
  Wifi,
} from "lucide-vue-next";
import { writeClipboardText } from "@/utils/clipboard";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import { vSpotlight } from "@/directives/spotlight";
import CardTexture from "@/components/ui/CardTexture.vue";
import CreamSticker from "@/components/ui/CreamSticker.vue";
import FlagText from "@/components/ui/FlagText.vue";
import AnimatedMetric from "@/components/ui/AnimatedMetric.vue";
import ControlAccessRace from "./ControlAccessRace.vue";
import ControlNetworkCheckupModal from "./ControlNetworkCheckupModal.vue";
import {
  createIPDetailsLookup,
  normalizeIP,
  type IPDetails,
} from "@/utils/ipDetails";
import baiduIcon from "@/assets/access-icons/baidu.ico";
import chatGPTIcon from "@/assets/access-icons/chatgpt.ico";
import githubIcon from "@/assets/access-icons/github.ico";
import youtubeIcon from "@/assets/access-icons/youtube.ico";
import jerryWithCheese from "../../../../packages/ackwrap_ui/assets/dashboard/access-race-jerry.webp";

const props = defineProps<{
  isRunning?: boolean;
  proxyMode?: string;
  vpnConnected?: boolean;
}>();
const emit = defineEmits<{
  message: [message: string, type: "success" | "error" | "info"];
}>();
const sources = [
  {
    label: "IPIFY",
    url: "https://api.ipify.org?format=json",
    parse: (body: string) => JSON.parse(body).ip || "",
  },
  {
    label: "IP.SB",
    url: "https://api.ip.sb/ip",
    parse: (body: string) => body.trim(),
  },
  {
    label: "IDENT.ME",
    url: "https://ident.me",
    parse: (body: string) => body.trim(),
  },
  {
    label: "IPv6",
    url: "https://api6.ipify.org?format=json",
    parse: (body: string) => JSON.parse(body).ip || "",
  },
];
const targets = [
  {
    label: translate("百度搜索"),
    url: "https://www.baidu.com/favicon.ico",
    icon: baiduIcon,
  },
  {
    label: "ChatGPT",
    url: "https://chatgpt.com/favicon.ico",
    icon: chatGPTIcon,
  },
  { label: "GitHub", url: "https://github.com/favicon.ico", icon: githubIcon },
  {
    label: "YouTube",
    url: "https://www.youtube.com/favicon.ico",
    icon: youtubeIcon,
  },
] as const;
interface IPProbe {
  label: string;
  value: string;
  error: string;
  details: IPDetails | null;
  detailsState: "idle" | "checking" | "ready" | "unavailable";
}
const ips = ref<IPProbe[]>(
  sources.map((source) => ({
    label: source.label,
    value: "",
    error: "",
    details: null,
    detailsState: "idle",
  })),
);
const primaryIP = computed(() => {
  const available = ips.value.filter((item) => item.value);
  return available.find((item) => !item.value.includes(":")) ?? available[0];
});
const secondaryIPv6 = computed(() => {
  if (!primaryIP.value || primaryIP.value.value.includes(":")) return;
  const available = ips.value.filter((item) => item.value.includes(":"));
  return available.find((item) => item.label === "IPv6") ?? available[0];
});
const access = ref<
  {
    label: string;
    icon: string;
    latency: number | null;
    tone: "checking" | "good" | "mid" | "bad" | "offline";
    round: number;
  }[]
>(
  targets.map(({ label, icon }) => ({
    label,
    icon,
    latency: null,
    tone: "checking",
    round: 0,
  })),
);
const refreshingIPs = ref(false);
const refreshingAccess = ref(false);
const checkupOpen = ref(false);
const ipControllers = new Set<AbortController>();
const accessControllers = new Set<AbortController>();
let ipTimer: number | undefined;
let accessTimer: number | undefined;
let ipGeneration = 0;
let accessGeneration = 0;
let hasStartedProbe = false;
let cancelled = false;

function abortControllerSet(pool: Set<AbortController>) {
  pool.forEach((controller) => controller.abort());
  pool.clear();
}

async function timedFetch(
  url: string,
  options: RequestInit = {},
  pool: Set<AbortController> = ipControllers,
) {
  const controller = new AbortController();
  pool.add(controller);
  const timeout = window.setTimeout(() => controller.abort(), 6000);
  try {
    const response = await fetch(url, {
      ...options,
      cache: "no-store",
      signal: controller.signal,
    });
    const body = options.mode === "no-cors" ? "" : await response.text();
    return { ok: response.ok, body };
  } finally {
    clearTimeout(timeout);
    pool.delete(controller);
  }
}
const lookupIPDetails = createIPDetailsLookup(async (url) => {
  const response = await timedFetch(url);
  if (!response.ok) throw Error("GeoIP request failed");
  return JSON.parse(response.body);
});
async function enrichIP(item: IPProbe) {
  const value = item.value;
  try {
    const details = await lookupIPDetails(value);
    if (cancelled || item.value !== value) return;
    if (details) item.details = details;
    item.detailsState = item.details ? "ready" : "unavailable";
  } catch {
    if (!cancelled && item.value === value)
      item.detailsState = item.details ? "ready" : "unavailable";
  }
}
function ipTitle(item: IPProbe) {
  if (!item.value) return item.error || translate("检查中…");
  const detail =
    item.details?.description ||
    (item.detailsState === "checking"
      ? translate("正在查询归属地")
      : translate("归属地暂不可用"));
  return translate("{0}\n{1}\n点击复制 IP", item.value, detail);
}
async function refreshIPs(preempt = false) {
  if (cancelled || (refreshingIPs.value && !preempt)) return;
  hasStartedProbe = true;
  clearTimeout(ipTimer);
  if (preempt) abortControllerSet(ipControllers);
  const generation = ++ipGeneration;
  refreshingIPs.value = true;
  await Promise.all(
    sources.map(async (source, index) => {
      const item = ips.value[index]!;
      try {
        const response = await timedFetch(source.url, {}, ipControllers);
        if (!response.ok) throw Error("request failed");
        const value = normalizeIP(String(source.parse(response.body)));
        if (!value) throw Error("invalid response");
        if (cancelled || generation !== ipGeneration) return;
        if (item.value !== value) item.details = null;
        item.value = value;
        item.error = "";
        if (!item.details) item.detailsState = "checking";
        void enrichIP(item);
      } catch (error: any) {
        if (cancelled || generation !== ipGeneration) return;
        item.value = "";
        item.error =
          error?.name === "AbortError"
            ? translate("请求超时")
            : translate("获取失败");
        item.details = null;
        item.detailsState = "idle";
      }
    }),
  );
  if (cancelled || generation !== ipGeneration) return;
  refreshingIPs.value = false;
  ipTimer = window.setTimeout(() => void refreshIPs(), 60000);
}
async function refreshAccess(preempt = false) {
  if (cancelled || (refreshingAccess.value && !preempt)) return;
  hasStartedProbe = true;
  clearTimeout(accessTimer);
  if (preempt) abortControllerSet(accessControllers);
  const generation = ++accessGeneration;
  refreshingAccess.value = true;
  await Promise.all(
    targets.map(async ({ url }, index) => {
      const item = access.value[index]!;
      const startedAt = performance.now();
      let latency: number | null = null;
      try {
        await timedFetch(url, { mode: "no-cors" }, accessControllers);
        latency = Math.max(1, Math.round(performance.now() - startedAt));
      } catch {
        // A rejected or timed-out probe has no latency.
      }
      if (cancelled || generation !== accessGeneration) return;
      item.latency = latency;
      item.tone =
        latency === null
          ? "offline"
          : latency < 100
            ? "good"
            : latency <= 300
              ? "mid"
              : "bad";
      item.round++;
    }),
  );
  if (cancelled || generation !== accessGeneration) return;
  refreshingAccess.value = false;
  accessTimer = window.setTimeout(() => void refreshAccess(), 60000);
}
function formatLatency(value: number) {
  return `${Math.round(value)} ms`;
}
async function copyIP(item: { label: string; value: string }) {
  if (!item.value) return;
  try {
    await writeClipboardText(item.value);
    emit("message", translate("{0} 已复制", item.label), "success");
  } catch (error: any) {
    emit("message", translate("IP 复制失败: {0}", error.message), "error");
  }
}
watch(
  () => [props.isRunning, props.vpnConnected, props.proxyMode] as const,
  (next, prev) => {
    if (cancelled || !hasStartedProbe) return;
    const prevMode = prev?.[2] ?? "";
    const nextMode = next[2] ?? "";
    const runningChanged = next[0] !== prev?.[0] || next[1] !== prev?.[1];
    const modeChanged =
      prevMode !== "" && nextMode !== "" && prevMode !== nextMode;
    if (!runningChanged && !modeChanged) return;
    ipGeneration++;
    accessGeneration++;
    abortControllerSet(ipControllers);
    abortControllerSet(accessControllers);
    refreshingIPs.value = false;
    refreshingAccess.value = false;
    clearTimeout(ipTimer);
    clearTimeout(accessTimer);
    ipTimer = window.setTimeout(() => void refreshIPs(true), 650);
    accessTimer = window.setTimeout(() => void refreshAccess(true), 650);
  },
);

onMounted(() => {
  const initialDelay = hasNativeMobileShell() ? 2600 : 1200;
  ipTimer = window.setTimeout(() => void refreshIPs(), initialDelay);
  accessTimer = window.setTimeout(() => void refreshAccess(), initialDelay);
});
onBeforeUnmount(() => {
  cancelled = true;
  ipGeneration++;
  accessGeneration++;
  clearTimeout(ipTimer);
  clearTimeout(accessTimer);
  abortControllerSet(ipControllers);
  abortControllerSet(accessControllers);
});
</script>

<template>
  <article
    v-spotlight
    class="ip-card aw-card aw-cream-card aw-textured flex min-w-0 flex-col rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-4 shadow-[var(--shadow-card)]"
  >
    <CardTexture variant="topographic" />
    <header
      class="aw-cream-card-heading mb-3 flex items-center justify-between gap-3"
    >
      <h2 class="flex items-center gap-2 font-semibold">
        <Globe2 :size="16" class="text-[var(--text-secondary)]" />{{
          translate("IP 地址")
        }}
        <CreamSticker kind="paw" class="aw-ip-title-paw" />
      </h2>
      <div class="flex shrink-0 items-center gap-1.5">
        <button
          type="button"
          class="focus-ring inline-flex items-center gap-1 rounded-full border border-[var(--border-default)] bg-[var(--bg-inset)] px-2.5 py-1 text-xs font-medium text-[var(--text-secondary)] transition hover:bg-[var(--table-row-hover)] hover:text-[var(--text-primary)]"
          :aria-label="translate('打开网络防漏体检')"
          :title="translate('网络防漏体检')"
          @click="checkupOpen = true"
        >
          <ShieldCheck :size="13" aria-hidden="true" />
          <span>{{ translate("体检") }}</span>
        </button>
        <button
          class="focus-ring rounded-[var(--radius-md)] p-1 text-[var(--text-secondary)] disabled:opacity-50"
          :disabled="refreshingIPs"
          :aria-label="translate('刷新 IP 地址')"
          :title="translate('从当前浏览器探测，每分钟刷新。')"
          @click="() => refreshIPs()"
        >
          <RefreshCw
            :size="15"
            :class="refreshingIPs && 'motion-safe:animate-spin'"
          />
        </button>
      </div>
    </header>
    <button
      type="button"
      class="ip-hero focus-ring flex min-h-24 flex-1 flex-col items-center justify-center gap-1 rounded-[var(--radius-md)] bg-[var(--bg-inset)] px-3 py-3 text-center enabled:hover:bg-[var(--table-row-hover)]"
      :disabled="!primaryIP"
      :title="primaryIP ? ipTitle(primaryIP) : undefined"
      :aria-label="
        primaryIP ? translate('复制出口 IP {0}', primaryIP.value) : undefined
      "
      @click="primaryIP && copyIP(primaryIP)"
    >
      <span
        v-if="primaryIP"
        class="flex w-full items-center justify-center gap-2"
      >
        <span
          class="ip-value min-w-0 break-all font-bold tabular-nums"
          :class="{ 'ip-value-v6': primaryIP.value.includes(':') }"
          >{{ primaryIP.value }}</span
        >
      </span>
      <span v-else class="text-sm font-semibold text-[var(--text-secondary)]">
        {{
          refreshingIPs || ips.some((item) => !item.error)
            ? translate("检查中…")
            : translate("未获取到出口 IP")
        }}
      </span>
      <span
        class="flex min-h-4 max-w-full items-center justify-center gap-1.5 text-xs text-[var(--text-tertiary)]"
      >
        <FlagText
          v-if="primaryIP?.details?.flag"
          :text="primaryIP.details.flag"
          :title="primaryIP.details.country"
          class="shrink-0 text-base"
          aria-hidden="true"
        />
        <span class="truncate">{{
          primaryIP
            ? primaryIP.details?.summary ||
              (primaryIP.detailsState === "checking"
                ? translate("查询归属地…")
                : translate("归属地暂不可用"))
            : ""
        }}</span>
      </span>
      <CreamSticker kind="puppy" class="aw-ip-puppy" />
    </button>
    <button
      v-if="secondaryIPv6"
      type="button"
      class="focus-ring mt-2 flex min-h-8 min-w-0 items-center justify-center gap-2 rounded-[var(--radius-md)] bg-[var(--bg-inset)] px-2.5 py-1.5 text-center text-sm hover:bg-[var(--table-row-hover)]"
      :title="ipTitle(secondaryIPv6)"
      :aria-label="translate('复制出口 IP {0}', secondaryIPv6.value)"
      @click="copyIP(secondaryIPv6)"
    >
      <span class="shrink-0 text-xs text-[var(--text-secondary)]">IPv6</span>
      <span class="min-w-0 break-all font-semibold tabular-nums">{{
        secondaryIPv6.value
      }}</span>
    </button>
    <div class="aw-ip-sources mt-2 flex flex-wrap gap-1.5">
      <button
        v-for="item in ips"
        :key="item.label"
        type="button"
        class="aw-ip-source focus-ring inline-flex min-h-6 items-center gap-1 rounded-full bg-[var(--bg-inset)] px-2 py-0.5 text-xs text-[var(--text-secondary)] enabled:hover:bg-[var(--table-row-hover)]"
        :data-reading="item.value ? 'ready' : item.error ? 'error' : 'idle'"
        :disabled="!item.value"
        :title="ipTitle(item)"
        :aria-label="
          item.value
            ? translate('复制 {0}：{1}', item.label, item.value)
            : `${item.label}：${ipTitle(item)}`
        "
        @click="copyIP(item)"
      >
        <component
          :is="
            item.value ? CircleCheck : item.error ? CircleAlert : CircleDashed
          "
          :size="12"
          aria-hidden="true"
          :class="
            item.value
              ? 'text-[var(--color-success)]'
              : item.error
                ? 'text-[var(--color-warning)]'
                : 'text-[var(--text-tertiary)]'
          "
        />
        <CreamSticker kind="paw" class="aw-ip-source-paw" />
        {{ item.label }}
      </button>
    </div>
    <p
      class="aw-probe-caption mt-3 text-xs leading-5 text-[var(--text-tertiary)]"
    >
      {{ translate("从当前浏览器探测，每分钟刷新。") }}
    </p>
    <ControlNetworkCheckupModal
      :open="checkupOpen"
      @close="checkupOpen = false"
    />
  </article>
  <section
    v-spotlight
    class="aw-access-card aw-cream-card aw-textured flex min-w-0 flex-col rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
  >
    <CardTexture variant="topology" />
    <div
      class="aw-cream-card-heading mb-4 flex items-center justify-between gap-3"
    >
      <h2 class="flex items-center gap-2 font-semibold">
        <Wifi :size="16" class="text-[var(--text-secondary)]" />{{
          translate("访问检查")
        }}
        <img
          :src="jerryWithCheese"
          class="aw-access-mascot"
          alt=""
          draggable="false"
        />
      </h2>
      <button
        class="focus-ring rounded-[var(--radius-md)] p-1 text-[var(--text-secondary)] disabled:opacity-50"
        :disabled="refreshingAccess"
        :aria-label="translate('刷新访问检查')"
        :title="translate('从当前浏览器探测，每分钟刷新。')"
        @click="() => refreshAccess()"
      >
        <RefreshCw
          :size="15"
          :class="refreshingAccess && 'motion-safe:animate-spin'"
        />
      </button>
    </div>
    <div
      class="aw-probe-list grid flex-1 grid-rows-4 gap-1.5"
      aria-live="polite"
    >
      <div
        v-for="item in access"
        :key="item.label"
        class="aw-probe-row aw-access-row grid min-h-8 items-center gap-2 rounded-[var(--radius-md)] bg-[var(--bg-base)] px-2.5 text-xs"
      >
        <span
          class="flex min-w-0 items-center gap-2 text-[var(--text-secondary)]"
        >
          <span
            class="flex h-[18px] w-[18px] shrink-0 items-center justify-center rounded-md bg-white"
            aria-hidden="true"
          >
            <img :src="item.icon" alt="" class="h-3.5 w-3.5 object-contain" />
          </span>
          <span class="truncate" :title="item.label">{{ item.label }}</span>
        </span>
        <ControlAccessRace
          :key="item.round"
          :tone="item.tone"
          :latency="item.latency"
        />
        <span
          class="aw-probe-latency min-w-[7ch] whitespace-nowrap text-right tabular-nums transition-colors duration-200"
          :data-latency="item.latency === null ? undefined : item.tone"
          :class="
            item.latency !== null
              ? 'text-[var(--color-success)]'
              : item.tone === 'offline'
                ? 'text-[var(--color-warning)]'
                : 'text-[var(--text-tertiary)]'
          "
        >
          <AnimatedMetric
            v-if="item.latency !== null"
            :value="item.latency"
            :format="formatLatency"
          />
          <template v-else>{{
            item.tone === "offline"
              ? translate("连接失败")
              : translate("检查中…")
          }}</template>
        </span>
      </div>
    </div>
    <p
      class="aw-probe-caption mt-3 text-xs leading-5 text-[var(--text-tertiary)]"
    >
      {{ translate("从当前浏览器探测，每分钟刷新。") }}
    </p>
  </section>
</template>

<style scoped>
.ip-card {
  container-type: inline-size;
}

.aw-access-card {
  --access-art-scale: 0.8;
}

.aw-access-row {
  grid-template-columns: minmax(0, 6rem) minmax(92px, 1fr) max-content;
}

.aw-access-mascot {
  flex: none;
  inline-size: 34px;
  block-size: 34px;
  object-fit: contain;
  transform: scale(var(--access-art-scale));
}

.ip-value {
  font-size: clamp(1.125rem, 9cqi, 1.75rem);
  line-height: 1.15;
}

.ip-value-v6 {
  font-size: clamp(0.95rem, 6.5cqi, 1.35rem);
}
</style>
