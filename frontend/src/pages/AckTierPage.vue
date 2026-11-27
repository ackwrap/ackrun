<script setup lang="ts">
import { computed, onMounted, ref } from "vue";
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
const serverURL = ref("");
const authKey = ref("");
const ownerTrustFile = ref("");

const badges = {
  running: { status: "running", label: "运行中" },
  stopped: { status: "stopped", label: "已停止" },
  reconnecting: { status: "pending", label: "重连中" },
  error: { status: "error", label: "运行异常" },
  unsupported: { status: "stopped", label: "当前系统不支持" },
} as const;
const badge = computed(() => {
  if (pending.value === "start")
    return { status: "pending", label: "启动中" } as const;
  if (pending.value === "stop")
    return { status: "pending", label: "停止中" } as const;
  const current = status.value && badges[status.value.status];
  if (current) return current;
  return pending.value
    ? ({ status: "pending", label: "正在查询状态" } as const)
    : ({ status: "stopped", label: "状态未知" } as const);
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
  if (status.value?.mode === "shared") return "与 sing-box 共享 TUN";
  if (status.value?.mode === "standalone") return "AckTier 独立网卡";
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
    if (action === "start") authKey.value = "";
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

function start() {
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
    <PageHeader title="异地组网">
      <template #actions>
        <Button
          :disabled="pending !== null"
          :loading="pending === 'refresh'"
          @click="refresh"
        >
          <template #icon><RefreshCw :size="14" aria-hidden="true" /></template>
          刷新
        </Button>
      </template>
    </PageHeader>

    <Card class="max-w-3xl">
      <section>
        <div class="flex flex-wrap items-center justify-between gap-3">
          <h2 class="text-sm font-semibold">本机组网</h2>
          <div class="flex flex-wrap items-center gap-3">
            <div role="status">
              <StatusBadge :status="badge.status" :label="badge.label" />
            </div>
            <Button
              v-if="canStop"
              :disabled="pending !== null"
              :loading="pending === 'stop'"
              @click="stop"
            >
              <template #icon
                ><Square :size="13" aria-hidden="true"
              /></template>
              停止组网
            </Button>
          </div>
        </div>

        <p
          v-if="status?.status === 'unsupported'"
          class="mt-3 text-sm text-[var(--text-secondary)]"
        >
          可以在 Windows 或 macOS 上启动本机组网。
        </p>
        <dl
          v-if="modeLabel || status?.interface_name"
          class="mt-4 grid gap-3 text-sm sm:grid-cols-2"
        >
          <div v-if="modeLabel">
            <dt class="text-xs text-[var(--text-tertiary)]">组网模式</dt>
            <dd class="mt-1">{{ modeLabel }}</dd>
          </div>
          <div v-if="status?.interface_name">
            <dt class="text-xs text-[var(--text-tertiary)]">网卡名称</dt>
            <dd class="mt-1 break-all font-mono">
              {{ status.interface_name }}
            </dd>
          </div>
        </dl>
        <p
          role="alert"
          :class="feedback && 'mt-3'"
          class="break-words text-sm text-[var(--color-error)]"
        >
          {{ feedback }}
        </p>
      </section>

      <form
        v-if="canStart"
        class="mt-4 border-t border-[var(--border-light)] pt-4"
        autocomplete="off"
        @submit.prevent="start"
      >
        <fieldset :disabled="pending !== null" class="grid min-w-0 gap-4">
          <legend class="sr-only">启动组网参数</legend>
          <div>
            <label for="acktier-server-url" class="text-xs">组网服务地址</label>
            <input
              id="acktier-server-url"
              v-model="serverURL"
              class="aw-input mt-1 w-full"
              name="server_url"
              type="url"
              placeholder="https://mesh.example.com"
              required
            />
          </div>
          <div>
            <label for="acktier-auth-key" class="text-xs"
              >入网申请码（可选）</label
            >
            <input
              id="acktier-auth-key"
              v-model="authKey"
              class="aw-input mt-1 w-full"
              name="auth_key"
              type="password"
            />
          </div>
          <div>
            <label for="acktier-owner-trust" class="text-xs"
              >所有者信任文件（可选）</label
            >
            <p
              id="acktier-owner-trust-hint"
              class="mt-1 text-xs text-[var(--text-secondary)]"
            >
              填写 Ackrun 后端所在设备上的信任文件路径。
            </p>
            <input
              id="acktier-owner-trust"
              v-model="ownerTrustFile"
              class="aw-input mt-1 w-full"
              name="owner_trust_file"
              aria-describedby="acktier-owner-trust-hint"
            />
          </div>
          <div>
            <Button
              type="submit"
              variant="primary"
              :loading="pending === 'start'"
            >
              <template #icon><Play :size="14" aria-hidden="true" /></template>
              启动组网
            </Button>
          </div>
        </fieldset>
      </form>
    </Card>
    <AckTierCenterPanel />
  </div>
</template>
