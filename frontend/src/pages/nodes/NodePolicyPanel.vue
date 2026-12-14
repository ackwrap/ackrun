<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from "vue";
import { useControlActivity } from "@/composables/useControlActivity";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import { api } from "@/services/api";
import { translate } from "@/services/i18n";
import { isProxyGroup } from "@/utils/controlActivity";
import ControlProxyWorkbench from "../control/ControlProxyWorkbench.vue";

const emit = defineEmits<{
  notify: [message: string, type: "success" | "error" | "info"];
}>();
const running = ref<boolean | null>(null);
const runtimeError = ref("");
const { proxies, proxyRates, proxyError, refresh } = useControlActivity(
  computed(() => running.value === true),
);
const groups = computed(() =>
  Object.values(proxies.value ?? {}).filter(isProxyGroup),
);
const error = computed(() => runtimeError.value || proxyError.value);
let revision = 0;
let timer: ReturnType<typeof setTimeout> | undefined;

const { connected } = useRealtimeSocket((event) => {
  if (event.type !== "runtime.status" && event.type !== "core.status") return;
  const status = (event.data as { status?: string } | null)?.status;
  if (!status) return;
  revision++;
  runtimeError.value = "";
  running.value = status === "running";
});

async function checkRuntime() {
  clearTimeout(timer);
  const request = ++revision;
  try {
    const runtime = await api.getRuntime();
    if (request !== revision) return;
    runtimeError.value = "";
    running.value = runtime.status === "running";
  } catch (err) {
    if (request !== revision) return;
    running.value = null;
    runtimeError.value = translate(
      "运行状态加载失败: {0}",
      (err as Error).message,
    );
  }
  if (!connected.value) timer = setTimeout(checkRuntime, 5000);
}

watch(connected, checkRuntime, { immediate: true });
onBeforeUnmount(() => {
  revision++;
  clearTimeout(timer);
});
</script>

<template>
  <div
    v-if="error || !running || !proxies"
    class="aw-card flex min-h-32 items-center justify-center gap-3 rounded-[var(--radius-xl)] bg-[var(--bg-surface)] p-4 text-sm text-[var(--text-secondary)]"
    :role="error ? 'alert' : 'status'"
  >
    {{
      error ||
      (running === false
        ? translate("核心未运行")
        : translate("正在读取策略组…"))
    }}
    <button
      v-if="error || running === false"
      type="button"
      class="aw-action-button focus-ring shrink-0"
      @click="running ? refresh() : checkRuntime()"
    >
      {{ translate("重试") }}
    </button>
  </div>
  <div v-if="running" v-show="!!proxies && !error">
    <ControlProxyWorkbench
      inline
      open
      is-running
      :groups="groups"
      :proxies="proxies"
      :proxy-rates="proxyRates"
      @refresh="refresh"
      @notify="(message, type) => emit('notify', message, type)"
    />
  </div>
</template>
