<script setup lang="ts">
import { computed, ref, watch } from "vue";
import { ShieldAlert, RefreshCw } from "lucide-vue-next";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import { api } from "@/services/api";
import { translate } from "@/services/i18n";
import type { ConfigReconcileState } from "@/services/types";

const props = defineProps<{
  connected: boolean;
  event?: ConfigReconcileState;
}>();
const state = ref<ConfigReconcileState>();
const reviewing = ref("");
const busy = ref(false);
const requestError = ref(false);
let sequence = 0;
let refreshing = false;

function update(next: ConfigReconcileState) {
  if (!next?.status) return;
  if (
    next.status === "succeeded" &&
    next.proxy_mode &&
    state.value?.status !== "succeeded"
  ) {
    window.dispatchEvent(
      new CustomEvent("ackwrap:proxy-mode", { detail: next.proxy_mode }),
    );
  }
  sequence++;
  if (reviewing.value !== next.revision) reviewing.value = "";
  state.value = next;
  requestError.value = false;
}
async function refresh(force = false) {
  if (!force && (refreshing || busy.value)) return;
  refreshing = true;
  const id = ++sequence;
  try {
    const next = await api.getConfigReconcile();
    if (sequence === id) update(next);
  } catch {
    /* Older services may not support status queries. */
  } finally {
    refreshing = false;
  }
}
watch(
  () => props.connected,
  (connected, _, onCleanup) => {
    void refresh();
    if (connected) return;
    const timer = window.setInterval(() => void refresh(), 5000);
    onCleanup(() => window.clearInterval(timer));
  },
  { immediate: true },
);
watch(
  () => props.event,
  (next) => {
    if (next) {
      update(next);
      if (next.status === "started" && !props.connected) void refresh();
    }
  },
);

const pending = computed(() => state.value?.status === "confirmation_required");
const message = computed(() => {
  const diff = state.value?.changes;
  if (!diff) return "";
  return [
    state.value?.proxy_mode &&
      translate(
        "即将切换代理模式至 {0}。",
        translate(
          { rule: "规则", global: "全局", direct: "直连" }[
            state.value.proxy_mode
          ],
        ),
      ),
    diff.recovery &&
      translate(
        "已应用快照丢失或损坏。确认后将使用所选文件恢复，原设备策略无法完整核对。",
      ),
    diff.order &&
      translate(
        "专用设备规则优先级将改变，匹配多个来源的设备可能更换出口或直连白名单。",
      ),
    diff.replacement &&
      translate("另一项操作已改变生效配置，请重新核对本次替换。"),
    diff.unmanaged &&
      translate("当前配置没有可核对的受管记录，应用将替换现有配置。"),
    diff.added && translate("新增 {0} 个设备来源。", diff.added),
    diff.removed &&
      translate(
        "移除 {0} 个设备来源，这些来源将失去原有的固定出口和对应保护。",
        diff.removed,
      ),
    diff.exits && translate("{0} 个设备来源将更换固定出口。", diff.exits),
    diff.allow_lists &&
      translate("{0} 个设备来源的直连白名单将改变。", diff.allow_lists),
    diff.protection && translate("防泄漏使用的 FakeIP 地址池将改变。"),
    translate("确认后应用本次全部变更，核心已停止时将在下次启动生效。"),
  ]
    .filter(Boolean)
    .join(" ");
});

async function resolve(revision = "") {
  if (busy.value) return;
  busy.value = true;
  reviewing.value = "";
  const id = ++sequence;
  try {
    const next = await api.resolveConfig(revision);
    if (sequence === id || state.value?.status === "started") update(next);
  } catch {
    await refresh(true);
    requestError.value = true;
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <div
    v-if="pending || state?.status === 'failed'"
    class="mx-3 mt-2 flex items-center gap-2 rounded-xl bg-[var(--bg-surface)] px-3 py-2 text-xs text-[var(--text-primary)] shadow-sm sm:mx-6"
    role="status"
  >
    <ShieldAlert class="shrink-0 text-[var(--color-warning)]" :size="16" />
    <span class="flex-1">{{
      requestError
        ? translate("提交未完成，请核对最新配置后重试")
        : pending
          ? translate("配置变更待确认，尚未应用")
          : state?.error === "missing_nodes"
            ? translate("缺少可用节点，请添加或启用节点后重试")
            : translate("配置未能自动应用，请检查规则、节点和 DNS")
    }}</span>
    <button
      type="button"
      class="focus-ring inline-flex shrink-0 items-center gap-1 font-medium text-[var(--color-primary)]"
      :disabled="busy"
      @click="pending ? (reviewing = state?.revision || '') : resolve()"
    >
      <RefreshCw v-if="!pending" :size="13" />
      {{ pending ? translate("查看变更") : translate("重试") }}
    </button>
  </div>
  <ConfirmDialog
    :open="!!reviewing && reviewing === state?.revision"
    :title="translate('确认应用配置变更')"
    :message="message"
    :confirm-text="translate('确认应用')"
    :cancel-text="translate('稍后处理')"
    danger
    above-modal
    @cancel="reviewing = ''"
    @confirm="resolve(reviewing)"
  />
</template>
