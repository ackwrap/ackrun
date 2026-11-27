<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, nextTick, onMounted, ref } from "vue";
import { Play, RefreshCw, Square } from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import Button from "@/components/ui/Button.vue";
import Card from "@/components/ui/Card.vue";
import StatusBadge from "@/components/ui/StatusBadge.vue";
import { advancedApi } from "@/services/advancedApi";
import type { AckTierStatus } from "@/services/advancedTypes";
import { errorMessage } from "./advanced/advancedUi";
import AckTierCenterPanel from "./acktier/AckTierCenterPanel.vue";

type Action = "refresh" | "start" | "stop";

const status = ref<AckTierStatus>();
const pending = ref<Action | null>(null);
const requestError = ref("");
const startDialog = ref<HTMLDialogElement>();
const startDialogOpen = ref(false);
const statusRegion = ref<HTMLDivElement>();
const serverURL = ref("");
const authKey = ref("");
const ownerTrustFile = ref("");

const badges = {
  running: { status: "running", label: translate("运行中") },
  stopped: { status: "stopped", label: translate("已停止") },
  reconnecting: { status: "pending", label: translate("重连中") },
  error: { status: "error", label: translate("运行异常") },
  unsupported: { status: "stopped", label: translate("当前系统不支持") },
} as const;
const badge = computed(() => {
  if (pending.value === "start")
    return { status: "pending", label: translate("启动中") } as const;
  if (pending.value === "stop")
    return { status: "pending", label: translate("停止中") } as const;
  const current = status.value && badges[status.value.status];
  if (current) return current;
  return pending.value
    ? ({ status: "pending", label: translate("正在查询状态") } as const)
    : ({ status: "stopped", label: translate("状态未知") } as const);
});
const canStart = computed(
  () => status.value?.status === "stopped" || status.value?.status === "error",
);
const canStop = computed(
  () =>
    status.value !== undefined &&
    ["running", "reconnecting", "error"].includes(status.value.status),
);
const modeLabel = computed(() => {
  if (status.value?.mode === "shared") return translate("与 sing-box 共享 TUN");
  if (status.value?.mode === "standalone") return translate("AckTier 独立网卡");
  return "";
});
const feedback = computed(
  () => requestError.value || status.value?.error || "",
);

async function runAction(
  action: Action,
  request: () => Promise<AckTierStatus>,
) {
  if (pending.value) return;
  pending.value = action;
  requestError.value = "";
  try {
    status.value = await request();
    if (action === "start") startDialog.value?.close();
    if (action !== "refresh") void nextTick(() => statusRegion.value?.focus());
  } catch (cause) {
    requestError.value = errorMessage(cause);
    if (action !== "refresh") {
      const confirmed = await advancedApi
        .getAckTierStatus()
        .catch(() => undefined);
      if (confirmed) status.value = confirmed;
    }
  } finally {
    pending.value = null;
  }
}

function refresh() {
  return runAction("refresh", advancedApi.getAckTierStatus);
}

function openStartDialog() {
  const dialog = startDialog.value;
  if (!dialog || dialog.open || pending.value || !canStart.value) return;
  requestError.value = "";
  dialog.showModal();
  startDialogOpen.value = true;
}

function clearStartDialog() {
  startDialogOpen.value = false;
  authKey.value = "";
}

function start() {
  if (!startDialog.value?.open || !canStart.value) return;
  return runAction("start", () =>
    advancedApi.startAckTier({
      server_url: serverURL.value.trim(),
      auth_key: authKey.value.trim() || undefined,
      owner_trust_file: ownerTrustFile.value.trim() || undefined,
    }),
  );
}

function stop() {
  return runAction("stop", advancedApi.stopAckTier);
}

onMounted(refresh);
</script>

<template>
  <div class="space-y-4">
    <PageHeader :title="translate('异地组网')" />

    <Card padding="sm" class="min-w-0">
      <section aria-labelledby="acktier-local-title">
        <div
          class="flex flex-wrap items-center justify-between gap-x-5 gap-y-2"
        >
          <div class="flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1">
            <h2 id="acktier-local-title" class="text-sm font-semibold">
              {{ translate("本机组网") }}
            </h2>
            <div
              ref="statusRegion"
              role="status"
              tabindex="-1"
              class="focus-ring rounded-sm"
            >
              <StatusBadge :status="badge.status" :label="badge.label" />
            </div>
            <dl
              v-if="modeLabel || status?.interface_name"
              class="flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1 text-xs text-[var(--text-secondary)]"
            >
              <div v-if="modeLabel">
                <dt class="sr-only">{{ translate("组网模式") }}</dt>
                <dd>{{ modeLabel }}</dd>
              </div>
              <div v-if="status?.interface_name" class="min-w-0">
                <dt class="sr-only">{{ translate("网卡名称") }}</dt>
                <dd class="break-all font-mono">{{ status.interface_name }}</dd>
              </div>
            </dl>
            <p
              v-if="status?.status === 'unsupported'"
              class="text-xs text-[var(--text-secondary)]"
            >
              {{
                translate(
                  "可以在 OpenWrt、Linux、Windows 或 macOS 上启动本机组网。",
                )
              }}
            </p>
          </div>
          <div class="flex flex-wrap items-center gap-2">
            <Button
              size="sm"
              variant="ghost"
              :aria-label="translate('刷新本机状态')"
              :disabled="pending !== null"
              :loading="pending === 'refresh'"
              @click="refresh"
            >
              <template #icon
                ><RefreshCw :size="13" aria-hidden="true"
              /></template>
              {{ translate("刷新") }}
            </Button>
            <Button
              v-if="canStop"
              size="sm"
              :disabled="pending !== null"
              :loading="pending === 'stop'"
              @click="stop"
            >
              <template #icon
                ><Square :size="13" aria-hidden="true"
              /></template>
              {{ translate("停止组网") }}
            </Button>
            <Button
              v-if="canStart"
              size="sm"
              variant="primary"
              aria-haspopup="dialog"
              :disabled="pending !== null"
              @click="openStartDialog"
            >
              <template #icon><Play :size="13" aria-hidden="true" /></template>
              {{ translate("启动组网") }}
            </Button>
          </div>
        </div>
        <p
          role="alert"
          :class="feedback && !startDialogOpen && 'mt-2'"
          class="break-words text-sm text-[var(--color-error)]"
        >
          {{ startDialogOpen ? "" : feedback }}
        </p>
      </section>
    </Card>
    <AckTierCenterPanel />

    <dialog
      ref="startDialog"
      aria-labelledby="acktier-start-title"
      class="aw-dialog m-auto max-h-[calc(100dvh-2rem)] w-[calc(100%-2rem)] max-w-lg overflow-y-auto rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-elevated)] p-0 text-[var(--text-primary)] shadow-[var(--shadow-xl)]"
      @cancel="pending === 'start' && $event.preventDefault()"
      @close="clearStartDialog"
    >
      <header class="border-b border-[var(--border-light)] px-5 py-4">
        <h1 id="acktier-start-title" class="text-base font-semibold">
          {{ translate("启动本机组网") }}
        </h1>
      </header>
      <form
        class="space-y-4 px-5 py-4"
        autocomplete="off"
        @submit.prevent="start"
      >
        <fieldset :disabled="pending !== null" class="grid min-w-0 gap-4">
          <legend class="sr-only">{{ translate("启动组网参数") }}</legend>
          <div>
            <label for="acktier-server-url" class="text-xs">{{
              translate("组网服务地址")
            }}</label>
            <input
              id="acktier-server-url"
              v-model="serverURL"
              class="aw-input mt-1 w-full"
              name="server_url"
              type="url"
              placeholder="https://mesh.example.com"
              autofocus
              required
            />
          </div>
          <div>
            <label for="acktier-auth-key" class="text-xs">{{
              translate("入网申请码（可选）")
            }}</label>
            <input
              id="acktier-auth-key"
              v-model="authKey"
              class="aw-input mt-1 w-full"
              name="auth_key"
              type="password"
            />
          </div>
          <div>
            <label for="acktier-owner-trust" class="text-xs">{{
              translate("所有者信任文件（可选）")
            }}</label>
            <p
              id="acktier-owner-trust-hint"
              class="mt-1 text-xs text-[var(--text-secondary)]"
            >
              {{ translate("填写 Ackrun 后端所在设备上的信任文件路径。") }}
            </p>
            <input
              id="acktier-owner-trust"
              v-model="ownerTrustFile"
              class="aw-input mt-1 w-full"
              name="owner_trust_file"
              aria-describedby="acktier-owner-trust-hint"
            />
          </div>
        </fieldset>
        <p
          role="alert"
          class="break-words text-sm text-[var(--color-error)] empty:hidden"
        >
          {{ requestError }}
        </p>
        <div class="flex flex-wrap justify-end gap-2">
          <Button :disabled="pending !== null" @click="startDialog?.close()">{{
            translate("取消")
          }}</Button>
          <Button
            type="submit"
            variant="primary"
            :disabled="!canStart"
            :loading="pending === 'start'"
          >
            {{
              pending === "start" ? translate("启动中…") : translate("启动组网")
            }}
          </Button>
        </div>
      </form>
    </dialog>
  </div>
</template>

<style scoped>
dialog:modal {
  overscroll-behavior: contain;
}

dialog::backdrop {
  background: var(--bg-overlay);
  overflow: hidden;
  overscroll-behavior: contain;
}
</style>
