<script setup lang="ts">
import { displayLocale, translate } from "@/services/i18n";
import { computed, onBeforeUnmount, onMounted, ref } from "vue";
import { api } from "@/services/api";
import type { ControlSummary } from "@/services/types";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import { formatBytes } from "@/utils/traffic";
import { subscriptionExpiry } from "@/utils/subscriptionExpiry";
import CardTexture from "@/components/ui/CardTexture.vue";
import CreamSticker from "@/components/ui/CreamSticker.vue";

const summary = ref<ControlSummary | null>(null);
const error = ref("");
const refreshInterval = 60_000;
let request: AbortController | undefined;
let timer: ReturnType<typeof setTimeout> | undefined;
let disposed = false;

async function refresh() {
  if (request || disposed || document.hidden) return;
  clearTimeout(timer);
  const current = new AbortController();
  request = current;
  try {
    const result = await api.getControlSummary(current.signal);
    if (current.signal.aborted) return;
    summary.value = result;
    error.value = "";
  } catch (cause: any) {
    if (!current.signal.aborted)
      error.value = cause.message || translate("概览加载失败");
  } finally {
    if (request === current) {
      request = undefined;
      if (!document.hidden) timer = setTimeout(refresh, refreshInterval);
    }
  }
}

function stopPolling() {
  clearTimeout(timer);
  request?.abort();
  request = undefined;
}

function handleVisibilityChange() {
  if (document.hidden) stopPolling();
  else void refresh();
}

const usage = computed(() => summary.value?.monthly_traffic);
const usedBytes = computed(() =>
  usage.value ? usage.value.upload_bytes + usage.value.download_bytes : null,
);
const quotaBytes = computed(() =>
  summary.value?.traffic_reported_count &&
  summary.value.subscription_total_bytes > 0
    ? summary.value.subscription_total_bytes
    : null,
);
const ratio = computed(() =>
  usedBytes.value !== null && quotaBytes.value && quotaBytes.value > 0
    ? Math.min(1, Math.max(0, usedBytes.value / quotaBytes.value))
    : null,
);
const expiry = computed(() => summary.value?.next_expiry);
const expiryDetails = computed(() =>
  expiry.value ? subscriptionExpiry(expiry.value.expire_at) : null,
);
const expiryDate = computed(() =>
  expiryDetails.value
    ? expiryDetails.value.date.toLocaleDateString(displayLocale.value, {
        year: "numeric",
        month: "2-digit",
        day: "2-digit",
      })
    : translate("暂无到期信息"),
);
const remainingDays = computed(() => expiryDetails.value?.remainingDays ?? 0);
const trackingTitle = computed(() => {
  const since = usage.value?.tracking_since;
  return since
    ? translate(
        "自 {0} 开始记录核心上传与下载，每 30 分钟累计；未记录的历史流量不补算。跨月首个采样间隔不计入。",
        new Date(since * 1000).toLocaleString(displayLocale.value),
      )
    : translate("后台按月累计核心上传与下载流量");
});

useRealtimeSocket((event) => {
  if (
    event.type === "subscription.sync" ||
    event.type === "subscription.sync_all"
  )
    void refresh();
});
onMounted(() => {
  document.addEventListener("visibilitychange", handleVisibilityChange);
  void refresh();
});
onBeforeUnmount(() => {
  disposed = true;
  document.removeEventListener("visibilitychange", handleVisibilityChange);
  stopPolling();
});
defineExpose({ refresh });
</script>

<template>
  <div class="aw-textured aw-usage-summary min-w-0 space-y-2">
    <CardTexture variant="mesh" />
    <div
      class="aw-usage-grid grid grid-cols-[minmax(0,2fr)_minmax(0,1fr)] gap-2"
    >
      <div class="min-w-0" :title="trackingTitle">
        <h2 class="text-xs leading-4 text-[var(--text-secondary)]">
          {{ translate("本月已用流量") }}
        </h2>
        <div
          class="aw-usage-value aw-usage-amount mt-1 flex flex-wrap items-baseline gap-x-1 text-xl leading-tight font-bold tabular-nums"
        >
          <span>{{ usedBytes === null ? "--" : formatBytes(usedBytes) }}</span>
          <span
            v-if="quotaBytes !== null"
            class="aw-usage-quota text-base font-semibold text-[var(--text-tertiary)]"
            :title="
              translate(
                '订阅上报总额度（{0} / {1} 个订阅）',
                summary?.traffic_reported_count,
                summary?.subscription_count,
              )
            "
            >/ {{ formatBytes(quotaBytes) }}</span
          >
        </div>
      </div>
      <div
        class="aw-usage-expiry min-w-0"
        :title="
          expiry
            ? translate(
                '{0} · {1} · 剩余 {2} 天',
                expiry.name,
                expiryDate,
                remainingDays,
              )
            : expiryDate
        "
      >
        <h2 class="text-xs leading-4 text-[var(--text-secondary)]">
          {{ translate("最近到期订阅") }}
        </h2>
        <div
          class="aw-usage-value aw-usage-expiry-value mt-1 truncate text-sm font-semibold"
          :data-expiry="!!expiry"
          :class="
            expiry && remainingDays <= 7 ? 'text-[var(--color-warning)]' : ''
          "
        >
          <span class="truncate">{{
            summary
              ? expiry
                ? translate("{0} 天 · {1}", remainingDays, expiry.name)
                : summary.expired_subscription_count
                  ? translate("已到期")
                  : translate("暂无")
              : "--"
          }}</span>
        </div>
      </div>
    </div>
    <div
      class="usage-track h-1.5 rounded-full bg-[var(--bg-inset)]"
      :role="ratio === null ? undefined : 'meter'"
      :aria-hidden="ratio === null ? true : undefined"
      :aria-label="
        ratio === null
          ? undefined
          : translate('本机已用流量相对订阅上报额度，仅供参考')
      "
      :aria-valuemin="ratio === null ? undefined : 0"
      :aria-valuemax="ratio === null ? undefined : 100"
      :aria-valuenow="ratio === null ? undefined : Math.round(ratio * 100)"
    >
      <div
        v-if="ratio !== null && ratio > 0"
        class="usage-fill h-full rounded-full"
        :style="{ width: `${ratio * 100}%` }"
      />
    </div>
    <CreamSticker kind="squirrel" class="aw-usage-sticker" />
    <p class="text-xs text-[var(--text-tertiary)]">
      {{
        quotaBytes === null && summary
          ? translate("暂无订阅上报额度。")
          : translate("本机统计，订阅额度仅供参考。")
      }}
    </p>
    <p
      v-if="summary?.traffic_error"
      role="status"
      class="text-xs text-[var(--color-warning)]"
    >
      {{ summary.traffic_error }}{{ translate("，显示已记录用量") }}
    </p>
    <p v-if="error" role="alert" class="px-2 text-xs text-[var(--color-error)]">
      {{ error
      }}<button type="button" class="ml-2 underline" @click="refresh">
        {{ translate("重试") }}
      </button>
    </p>
  </div>
</template>

<style scoped>
.usage-track:has(.usage-fill) {
  background: color-mix(in srgb, var(--color-warning) 25%, var(--bg-inset));
}

.usage-fill {
  background: linear-gradient(
    90deg,
    var(--color-primary),
    var(--color-warning)
  );
  box-shadow: 0 0 8px color-mix(in srgb, var(--color-warning) 55%, transparent);
}
</style>
