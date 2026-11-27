<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onBeforeUnmount, ref, watch } from "vue";
import { Activity, Gauge } from "lucide-vue-next";
import {
  getClashClient,
  type ConnectionsSnapshot,
  type ProxyMap,
} from "@/services/clash";
import { formatBytes, formatSpeed } from "@/utils/traffic";
import AnimatedMetric from "@/components/ui/AnimatedMetric.vue";
import MetricSparkline from "@/components/ui/MetricSparkline.vue";
import { vSpotlight } from "@/directives/spotlight";
import CardTexture from "@/components/ui/CardTexture.vue";
import CreamSticker from "@/components/ui/CreamSticker.vue";
import { appendTrafficSample } from "@/utils/metricMotion";

const props = defineProps<{
  isRunning: boolean;
  proxyPort: number;
  snapshot: ConnectionsSnapshot | null;
  proxies: ProxyMap | null;
  error: string;
}>();
const totals = computed(() => props.snapshot);
const proxyGroups = computed(() =>
  props.proxies
    ? Object.values(props.proxies).filter((item) => Array.isArray(item.all))
        .length
    : null,
);
const upload = ref(0);
const download = ref(0);
const trafficReady = ref(false);
const trafficError = ref("");
const uploadTrend = ref<number[]>([]);
const downloadTrend = ref<number[]>([]);
const client = getClashClient();
let generation = 0;
const speed = (value: number) => formatSpeed(Math.round(value));
const rates = computed(() => [
  {
    label: translate("上传"),
    value: trafficReady.value ? upload.value : null,
    trend: uploadTrend.value,
    total: totals.value?.uploadTotal,
  },
  {
    label: translate("下载"),
    value: trafficReady.value ? download.value : null,
    trend: downloadTrend.value,
    total: totals.value?.downloadTotal,
  },
]);
const items = computed(() => [
  {
    label: translate("活动连接"),
    value: totals.value?.connections.length ?? null,
    feedback: true,
  },
  {
    label: translate("内存占用"),
    value: totals.value?.memory ?? null,
    format: formatBytes,
  },
  { label: translate("策略组"), value: proxyGroups.value },
  { label: translate("代理端口"), value: props.proxyPort || null },
]);
const status = computed(() =>
  !props.isRunning
    ? translate("核心未运行")
    : trafficError.value ||
      (props.error
        ? translate("统计不可用")
        : !trafficReady.value || !totals.value
          ? translate("正在连接")
          : translate("实时更新")),
);

function stop() {
  generation++;
  client.disconnectTraffic();
}
function start() {
  stop();
  upload.value = 0;
  download.value = 0;
  trafficReady.value = false;
  trafficError.value = "";
  uploadTrend.value = [];
  downloadTrend.value = [];
  if (!props.isRunning) return;
  const run = generation;
  client.connectTraffic(
    (value) => {
      if (run !== generation) return;
      upload.value = value.up;
      download.value = value.down;
      uploadTrend.value = appendTrafficSample(uploadTrend.value, value.up);
      downloadTrend.value = appendTrafficSample(
        downloadTrend.value,
        value.down,
      );
      trafficReady.value = true;
      trafficError.value = "";
    },
    () => {
      if (run !== generation) return;
      trafficReady.value = false;
      trafficError.value = translate("实时流量断开");
      uploadTrend.value = [];
      downloadTrend.value = [];
    },
  );
}
watch(() => props.isRunning, start, { immediate: true });
onBeforeUnmount(stop);
</script>

<template>
  <article
    v-spotlight
    class="runtime-card aw-card aw-cream-card aw-textured flex min-w-0 flex-col rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-4 shadow-[var(--shadow-card)]"
  >
    <CardTexture variant="dots" />
    <header
      class="aw-cream-card-heading aw-stats-heading mb-3 flex flex-wrap items-center justify-between gap-2"
    >
      <h2 class="flex items-center gap-2 text-sm font-semibold">
        <Gauge :size="15" />{{ translate("运行统计") }}
      </h2>
      <span
        role="status"
        class="text-xs"
        :title="error || trafficError"
        :class="
          status === translate('实时更新')
            ? 'sr-only'
            : 'flex items-center gap-1 text-[var(--color-warning)]'
        "
      >
        <Activity :size="12" />{{ status }}
      </span>
      <CreamSticker kind="waving-cat" class="aw-stats-cat" />
    </header>
    <dl class="grid flex-1 grid-cols-2 gap-2">
      <div
        v-for="(item, index) in rates"
        :key="item.label"
        class="rate-tile relative flex min-h-[6.5rem] min-w-0 flex-col items-start overflow-hidden rounded-[var(--radius-md)] bg-[var(--bg-inset)] px-3 pt-2.5 pb-9"
        :class="{ 'rate-upload': index === 0 }"
        :title="
          item.total == null
            ? undefined
            : translate('{0}总量：{1}', item.label, formatBytes(item.total))
        "
      >
        <dt class="text-xs text-[var(--text-tertiary)]">{{ item.label }}</dt>
        <dd
          class="aw-rate-value z-10 max-w-full text-lg leading-tight font-bold tabular-nums"
        >
          <AnimatedMetric :value="item.value" :format="speed" v-slot="{ text }">
            {{ text.split(" ")[0]
            }}<span
              v-if="text.includes(' ')"
              class="aw-rate-unit text-sm font-semibold text-[var(--text-secondary)]"
              >&#32;{{ text.split(" ")[1] }}</span
            >
          </AnimatedMetric>
        </dd>
        <MetricSparkline :samples="item.trend" />
        <CreamSticker v-if="index === 0" kind="bird" class="aw-rate-bird" />
      </div>
    </dl>
    <dl class="runtime-counts mt-2 grid grid-cols-2 gap-2">
      <div
        v-for="item in items"
        :key="item.label"
        class="aw-runtime-counter flex min-h-14 min-w-0 flex-col items-center justify-center gap-0.5 rounded-[var(--radius-md)] bg-[var(--bg-inset)] px-1 py-2 text-center"
      >
        <CreamSticker kind="cat-badge" class="aw-counter-outline" />
        <dt class="text-[11px] text-[var(--text-tertiary)]">
          {{ item.label }}
        </dt>
        <dd
          class="max-w-full wrap-break-word text-sm leading-tight font-bold tabular-nums"
        >
          <AnimatedMetric
            :value="item.value"
            :format="item.format"
            :animate="false"
            :feedback="!!item.feedback"
          />
        </dd>
      </div>
    </dl>
  </article>
</template>

<style scoped>
.runtime-card {
  container-type: inline-size;
}

.rate-tile {
  --rate-color: light-dark(#1b6bb8, #55adff);
}

.rate-upload {
  --rate-color: light-dark(#b65c1a, #ff9c52);
}

@container (min-width: 13.25rem) {
  .runtime-counts {
    grid-template-columns: repeat(4, minmax(0, 1fr));
  }
}
</style>
