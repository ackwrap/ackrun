<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, nextTick, onMounted, onUnmounted, ref } from "vue";
import { Play, RefreshCw, Square } from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import Button from "@/components/ui/Button.vue";
import StatusBadge from "@/components/ui/StatusBadge.vue";
import { ApiRequestError } from "@/services/api";
import { advancedApi } from "@/services/advancedApi";
import type { AckTierStatus } from "@/services/advancedTypes";
import {
  deleteAckTierEnrollment,
  getAckTierPreferences,
  restartAckTier,
} from "@/services/acktierWorkbench";
import { getAckTierTrustedNodeStatus } from "@/services/acktierTrustedNode";
import { errorMessage } from "./advanced/advancedUi";
import AckTierWorkbench from "./acktier/AckTierWorkbench.vue";

type Action = "refresh" | "start" | "stop" | "restart" | "deleteEnrollment";

const status = ref<AckTierStatus>();
const pending = ref<Action | null>(null);
const requestError = ref("");
const statusError = ref("");
const startDialog = ref<HTMLDialogElement>();
const startDialogOpen = ref(false);
const statusRegion = ref<HTMLDivElement>();
const serverURL = ref("");
const authKey = ref("");
const keylessRequest = computed(() => !authKey.value.trim());
const ownerTrustInput = ref<HTMLInputElement>();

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
  if (pending.value === "stop" || pending.value === "deleteEnrollment")
    return { status: "pending", label: translate("停止中") } as const;
  if (status.value?.awaiting_authorization)
    return { status: "pending", label: translate("等待所有者授权") } as const;
  const current = status.value && badges[status.value.status];
  if (current) return current;
  return pending.value
    ? ({ status: "pending", label: translate("正在查询状态") } as const)
    : ({ status: "stopped", label: translate("状态未知") } as const);
});
const canStart = computed(
  () =>
    status.value?.status === "stopped" ||
    (status.value?.status === "error" && !status.value.interface_name),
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
  () => requestError.value || statusError.value || status.value?.error || "",
);

async function confirmStatus() {
  try {
    status.value = await advancedApi.getAckTierStatus();
    statusError.value = "";
  } catch (cause) {
    status.value = undefined;
    statusError.value = errorMessage(cause);
  }
}

async function runAction(
  action: "start" | "stop",
  request: () => Promise<AckTierStatus | undefined>,
) {
  if (pending.value) return;
  pending.value = action;
  requestError.value = "";
  try {
    const next = await request();
    if (!next) return;
    status.value = next;
    statusError.value = "";
    if (action === "start") startDialog.value?.close();
    void nextTick(() => statusRegion.value?.focus());
  } catch (cause) {
    if (
      action === "start" &&
      cause instanceof ApiRequestError &&
      cause.code === "ACKTIER_AWAITING_OWNER"
    ) {
      startDialog.value?.close();
      void nextTick(() => statusRegion.value?.focus());
    } else {
      requestError.value = errorMessage(cause);
    }
    await confirmStatus();
  } finally {
    pending.value = null;
  }
}

async function refreshStatus(manual: boolean) {
  if (pending.value) return;
  pending.value = "refresh";
  if (manual) requestError.value = "";
  try {
    await confirmStatus();
  } finally {
    pending.value = null;
  }
}

function refresh() {
  return refreshStatus(true);
}

function openStartDialog() {
  const dialog = startDialog.value;
  if (!dialog || dialog.open || pending.value || !canStart.value) return;
  requestError.value = "";
  dialog.showModal();
  startDialogOpen.value = true;
}

async function startWithSavedSettings() {
  if (pending.value || !canStart.value) return;
  let needsConfiguration = false;
  await runAction("start", async () => {
    // A saved P2P identity takes precedence over a previous center URL,
    // matching the desktop Start action.
    if (status.value?.p2p_saved) {
      await advancedApi.p2pResume();
      return advancedApi.getAckTierStatus();
    }
    const [preferences, trustedNode] = await Promise.all([
      getAckTierPreferences(),
      getAckTierTrustedNodeStatus().catch(() => undefined),
    ]);
    const pendingServer = status.value?.awaiting_authorization
      ? serverURL.value.trim()
      : "";
    const pairedServer = trustedNode?.paired
      ? trustedNode.serverUrl?.trim()
      : "";
    serverURL.value =
      pairedServer || pendingServer || preferences.server_url.trim();
    if (!serverURL.value) {
      needsConfiguration = true;
      return;
    }
    return advancedApi.startAckTier({ server_url: serverURL.value });
  });
  if (needsConfiguration) openStartDialog();
}

function clearStartDialog() {
  startDialogOpen.value = false;
  authKey.value = "";
  if (ownerTrustInput.value) ownerTrustInput.value.value = "";
}

function start() {
  if (!startDialog.value?.open || !canStart.value) return;
  return runAction("start", async () => {
    const trustFile = ownerTrustInput.value?.files?.[0];
    if (trustFile && (!trustFile.size || trustFile.size > 64 * 1024)) {
      throw new Error(translate("所有者信任文件不能为空或超过 64 KiB。"));
    }
    return advancedApi.startAckTier({
      server_url: serverURL.value.trim(),
      auth_key: authKey.value.trim() || undefined,
      enrollment_trust: trustFile ? await trustFile.text() : undefined,
    });
  });
}

function stop() {
  if (!canStop.value) return;
  return runAction("stop", advancedApi.stopAckTier);
}

async function restartFromWorkbench() {
  if (pending.value || !status.value)
    throw new Error(translate("请等待当前操作完成。"));
  pending.value = "restart";
  requestError.value = "";
  try {
    const next = (await restartAckTier()) as AckTierStatus;
    status.value = next;
    return { ok: true };
  } catch (cause) {
    await confirmStatus();
    throw cause;
  } finally {
    pending.value = null;
  }
}

async function deleteEnrollment() {
  if (pending.value || !status.value)
    throw new Error(translate("请等待当前操作完成。"));
  pending.value = "deleteEnrollment";
  requestError.value = "";
  try {
    const hadActiveP2P = Boolean(status.value?.decentralized?.enabled);
    const hadSavedP2P = hadActiveP2P || Boolean(status.value?.p2p_saved);
    if (hadActiveP2P) {
      await advancedApi.stopAckTier();
    }
    if (hadSavedP2P) {
      await advancedApi.p2pDeleteEnrollment();
    }
    const result = await deleteAckTierEnrollment();
    await confirmStatus();
    serverURL.value = "";
    return result;
  } catch (cause) {
    await confirmStatus();
    throw cause;
  } finally {
    pending.value = null;
  }
}

let statusTimer: ReturnType<typeof setInterval> | undefined;
function pollStatus() {
  if (
    !document.hidden &&
    !startDialogOpen.value &&
    status.value?.status !== "unsupported"
  ) {
    void refreshStatus(false);
  }
}
onMounted(() => {
  void refresh();
  statusTimer = setInterval(pollStatus, 10_000);
  document.addEventListener("visibilitychange", pollStatus);
});
onUnmounted(() => {
  clearInterval(statusTimer);
  document.removeEventListener("visibilitychange", pollStatus);
});
</script>

<template>
  <div class="space-y-4">
    <PageHeader :title="translate('异地组网')" />

    <AckTierWorkbench
      :status="status"
      :delete-enrollment="
        status && status.status !== 'unsupported' ? deleteEnrollment : undefined
      "
      :restart-enrollment="
        status && status.status !== 'unsupported'
          ? restartFromWorkbench
          : undefined
      "
      :on-status-change="refresh"
    >
      <template #toolbar>
        <section
          aria-labelledby="acktier-local-title"
          class="flex w-full min-w-0 flex-wrap items-center justify-between gap-x-3 gap-y-1.5 sm:w-auto sm:justify-end"
        >
          <div class="flex min-w-0 flex-wrap items-center gap-x-2.5 gap-y-1">
            <h2 id="acktier-local-title" class="sr-only">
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
              v-if="
                modeLabel ||
                status?.interface_name ||
                status?.ipv4 ||
                status?.ipv6
              "
              class="flex min-w-0 flex-wrap items-center gap-x-2.5 gap-y-1 text-xs text-[var(--text-secondary)]"
            >
              <div v-if="modeLabel">
                <dt class="sr-only">{{ translate("组网模式") }}</dt>
                <dd>{{ modeLabel }}</dd>
              </div>
              <div v-if="status?.interface_name" class="min-w-0">
                <dt class="sr-only">{{ translate("网卡名称") }}</dt>
                <dd class="break-all font-mono">{{ status.interface_name }}</dd>
              </div>
              <div v-if="status?.ipv4" class="min-w-0">
                <dt class="sr-only">{{ translate("组网 IPv4 地址") }}</dt>
                <dd class="break-all font-mono">{{ status.ipv4 }}</dd>
              </div>
              <div v-if="status?.ipv6" class="min-w-0">
                <dt class="sr-only">{{ translate("组网 IPv6 地址") }}</dt>
                <dd class="break-all font-mono">{{ status.ipv6 }}</dd>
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
              :disabled="pending !== null"
              :loading="pending === 'start'"
              @click="startWithSavedSettings"
            >
              <template #icon><Play :size="13" aria-hidden="true" /></template>
              {{
                status?.p2p_saved
                  ? translate("启动已保存的 P2P 网络")
                  : translate("启动组网")
              }}
            </Button>
          </div>
        </section>
      </template>

      <template #banner>
        <p
          v-if="status?.awaiting_authorization"
          class="border-t border-[var(--border-divider)] px-1 pt-2 text-xs text-[var(--text-secondary)]"
        >
          {{ translate("授权发布后请重试启动组网。") }}
        </p>
        <div
          v-if="feedback && !startDialogOpen"
          class="flex flex-wrap items-center gap-2 border-t border-[var(--border-divider)] px-1 pt-2"
        >
          <p role="alert" class="break-words text-xs text-[var(--color-error)]">
            {{ feedback }}
          </p>
          <Button
            v-if="canStart"
            size="sm"
            aria-haspopup="dialog"
            :disabled="pending !== null"
            @click="openStartDialog"
          >
            {{ translate("启动组网参数") }}
          </Button>
        </div>
      </template>
    </AckTierWorkbench>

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
              {{
                keylessRequest
                  ? translate(
                      "无码申请需导入所有者提供的公开信任 JSON；已导入则不用重复选择。",
                    )
                  : translate(
                      "使用普通入网码时可导入所有者提供的公开信任 JSON；托管入网码已包含信任信息。",
                    )
              }}
            </p>
            <input
              id="acktier-owner-trust"
              ref="ownerTrustInput"
              class="mt-1 w-full text-sm"
              type="file"
              accept=".json,application/json"
              aria-describedby="acktier-owner-trust-hint"
            />
          </div>
        </fieldset>
        <p
          role="alert"
          class="break-words text-sm text-[var(--color-error)] empty:hidden"
        >
          {{ feedback }}
        </p>
        <div class="flex flex-wrap justify-end gap-2">
          <Button :disabled="pending !== null" @click="startDialog?.close()">{{
            translate("取消")
          }}</Button>
          <Button
            v-if="!status"
            type="button"
            :loading="pending === 'refresh'"
            @click="refresh"
            >{{ translate("刷新本机状态") }}</Button
          >
          <Button
            type="submit"
            variant="primary"
            :disabled="!canStart"
            :loading="pending === 'start'"
          >
            {{
              pending === "start"
                ? translate(keylessRequest ? "提交中…" : "启动中…")
                : translate(keylessRequest ? "提交入网申请" : "启动组网")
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
