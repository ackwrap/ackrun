<script setup lang="ts">
import CreamSticker from "@/components/ui/CreamSticker.vue";
import {
  computed,
  inject,
  onBeforeUnmount,
  onMounted,
  ref,
  type Ref,
} from "vue";
import {
  ChevronDown,
  LockKeyhole,
  MoreHorizontal,
  Play,
  Power,
  RefreshCw,
  RotateCcw,
  Square,
} from "lucide-vue-next";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import { api } from "@/services/api";
import type {
  ConfigStatus,
  RuntimeResponse,
  RuntimeStatus,
  WSEvent,
} from "@/services/types";
import Button from "@/components/ui/Button.vue";
import PageHeader from "@/components/layout/PageHeader.vue";
import Toast from "@/components/ui/Toast.vue";
import ControlRuntimeStats from "./control/ControlRuntimeStats.vue";
import ControlUpdateDialog from "./control/ControlUpdateDialog.vue";
import ControlNetworkProbes from "./control/ControlNetworkProbes.vue";
import ControlRestartSchedule from "./ControlRestartSchedule.vue";
import ControlMixedProxyDialog from "./control/ControlMixedProxyDialog.vue";
import ControlNodePanelDialog from "./control/ControlNodePanelDialog.vue";
import { useAdaptiveActions } from "@/composables/useAdaptiveActions";
import { useControlActivity } from "@/composables/useControlActivity";
import ControlActivityCards from "./control/ControlActivityCards.vue";
import ControlUsageSummary from "./control/ControlUsageSummary.vue";
import { vSpotlight } from "@/directives/spotlight";

const runtime = ref<RuntimeResponse | null>(null);
const configStatus = ref<ConfigStatus | null>(null);
const usageSummary = ref<InstanceType<typeof ControlUsageSummary> | null>(null);
const inboundMode = ref("");
const proxyMode = ref("");
const loading = ref(false);
const loadError = ref("");
const runtimeAction = ref("");
const modeChanging = ref(false);
const appUpdating = ref(false);
const mixedSaving = ref(false);
const panelSaving = ref(false);
const headerRow = ref<HTMLElement | null>(null);
const statusGroup = ref<HTMLElement | null>(null);
const actionsRow = ref<HTMLElement | null>(null);
const light = inject<Readonly<Ref<boolean>>>("ackwrap-light-theme", ref(false));
const { actionsCollapsed, actionsOpen, chooseAction } = useAdaptiveActions(
  headerRow,
  statusGroup,
  actionsRow,
  "control-actions",
  light,
);
const message = ref("");
const messageType = ref<"success" | "error" | "info">("success");
let cancelled = false;

const labels: Record<RuntimeStatus, string> = {
  running: "运行中",
  starting: "启动中",
  stopping: "停止中",
  stopped: "已停止",
  error: "异常",
  no_config: "无配置",
};
const isRunning = computed(() => runtime.value?.status === "running");
const activity = useControlActivity(isRunning);
const noConfig = computed(
  () =>
    runtime.value?.status === "no_config" ||
    configStatus.value?.has_config === false,
);
const busy = computed(
  () =>
    loading.value ||
    !!runtimeAction.value ||
    modeChanging.value ||
    appUpdating.value ||
    mixedSaving.value ||
    panelSaving.value ||
    ["starting", "stopping"].includes(runtime.value?.status || ""),
);
const configReady = computed(
  () => !!runtime.value && configStatus.value?.has_config === true,
);
const coreCommands = computed(() => [
  isRunning.value
    ? {
        key: "stop",
        label: "停止核心",
        icon: Square,
        run: api.stopCore,
        disabled: busy.value,
      }
    : {
        key: "start",
        label: "启动核心",
        icon: Play,
        run: api.startCore,
        disabled: busy.value || !configReady.value,
      },
  {
    key: "restart",
    label: "重启核心",
    icon: RotateCcw,
    run: api.restartCore,
    disabled: busy.value || !isRunning.value,
  },
  {
    key: "reload",
    label: "重载配置",
    icon: RefreshCw,
    run: api.reloadConfig,
    disabled: busy.value || !configReady.value,
  },
]);
const modeGroups = [
  {
    key: "proxy",
    label: "代理模式",
    options: [
      ["rule", "规则"],
      ["global", "全局"],
      ["direct", "直连"],
    ],
  },
  {
    key: "inbound",
    label: "入站模式",
    options: [
      ["tun_mixed", "TUN + Mixed"],
      ["tun", "TUN"],
      ["mixed", "Mixed"],
    ],
  },
] as const;

function notify(value: string, type: "success" | "error" | "info" = "success") {
  message.value = value;
  messageType.value = type;
}
async function refresh() {
  if (loading.value) return;
  void usageSummary.value?.refresh();
  loading.value = true;
  loadError.value = "";
  try {
    const status = await api.getRuntime();
    if (cancelled) return;
    runtime.value = status;
    const results = await Promise.allSettled([
      api.getConfigStatus(false).then((value) => {
        if (!cancelled) configStatus.value = value;
      }),
      api.getInboundMode().then((value) => {
        if (!cancelled) inboundMode.value = value.mode;
      }),
      api.getProxyMode().then((value) => {
        if (!cancelled) proxyMode.value = value.mode;
      }),
    ]);
    if (cancelled) return;
    const names = ["配置状态", "入站模式", "代理模式"];
    loadError.value = results
      .map((result, index) =>
        result.status === "rejected"
          ? `${names[index]}: ${result.reason?.message || "请求失败"}`
          : "",
      )
      .filter(Boolean)
      .join("；");
  } catch (error: any) {
    if (!cancelled) loadError.value = `运行状态加载失败: ${error.message}`;
  } finally {
    loading.value = false;
  }
}
async function action(fn: () => Promise<unknown>, label: string) {
  if (busy.value) return;
  runtimeAction.value = label;
  try {
    await fn();
    notify(`${label}成功`);
  } catch (error: any) {
    notify(`${label}失败: ${error.message}`, "error");
  } finally {
    await refresh();
    runtimeAction.value = "";
  }
}
async function changeMode(
  kind: "inbound" | "proxy",
  mode: string,
  event: Event,
) {
  const currentMode = kind === "inbound" ? inboundMode : proxyMode;
  const fieldset = (event.currentTarget as HTMLInputElement).closest(
    "fieldset",
  );
  // The native radio group changes before the request. Keep it on the last
  // confirmed choice until the server accepts the new mode.
  fieldset
    ?.querySelectorAll<HTMLInputElement>('input[type="radio"]')
    .forEach((input) => {
      input.checked = input.value === currentMode.value;
    });
  if (isRunning.value || busy.value || !configReady.value) return;
  modeChanging.value = true;
  try {
    if (kind === "inbound") {
      await api.setInboundMode(mode);
    } else {
      await api.setProxyMode(mode);
    }
    currentMode.value = mode;
    notify("模式已保存，下次启动核心时使用");
  } catch (error: any) {
    notify(`切换模式失败: ${error.message}`, "error");
    await refresh();
  } finally {
    modeChanging.value = false;
  }
}
useRealtimeSocket((event: WSEvent) => {
  const data: any = event.data;
  if (event.type === "runtime.status" || event.type === "core.status") {
    runtime.value = { ...runtime.value, ...data } as RuntimeResponse;
    if (data.status === "error" && data.error)
      notify(`核心异常: ${data.error}`, "error");
  } else if (event.type === "config.status") {
    configStatus.value = data;
  } else if (event.type === "core.restart_schedule") {
    if (data.status === "succeeded") notify("核心定时重启完成");
    else if (data.status === "failed")
      notify(`核心定时重启失败: ${data.error || "未知错误"}`, "error");
  }
});
onMounted(refresh);
onBeforeUnmount(() => {
  cancelled = true;
});
</script>

<template>
  <div class="aw-dashboard space-y-4">
    <Toast :message="message" :type="messageType" @dismiss="message = ''" />
    <PageHeader v-if="!light" title="控制面板">
      <template #actions
        ><Button :disabled="busy" :loading="loading" @click="refresh"
          ><RefreshCw :size="14" />刷新</Button
        ></template
      >
    </PageHeader>
    <template v-else>
      <h1 class="sr-only">控制面板</h1>
      <Teleport to="#control-header-actions">
        <Button
          class="aw-dashboard-refresh w-8 !px-0"
          :disabled="busy"
          :loading="loading"
          aria-label="刷新控制面板"
          title="刷新控制面板"
          @click="refresh"
          ><RefreshCw :size="14" aria-hidden="true"
        /></Button>
      </Teleport>
    </template>
    <div
      v-if="loadError"
      role="alert"
      class="rounded-[var(--radius-lg)] bg-[var(--color-error-bg)] p-3 text-sm text-[var(--color-error)]"
    >
      {{ loadError }}
    </div>

    <section
      v-spotlight
      class="aw-core-card aw-textured rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
      :data-actions-open="actionsOpen"
    >
      <CreamSticker kind="bear" class="aw-core-mascot" />
      <div
        ref="headerRow"
        class="aw-core-header relative flex flex-wrap items-center justify-between gap-2 sm:gap-4"
      >
        <div
          ref="statusGroup"
          class="aw-core-status flex min-w-0 flex-wrap items-center gap-2 sm:gap-3"
        >
          <Power :size="20" class="aw-core-power text-[var(--color-primary)]" />
          <h2 class="font-semibold">
            {{ light ? "sing-box" : "内嵌 sing-box" }}
          </h2>
          <span
            role="status"
            :data-running="isRunning"
            class="text-sm"
            :class="
              isRunning
                ? 'text-[var(--color-success)]'
                : 'text-[var(--text-secondary)]'
            "
            >{{
              runtime
                ? labels[runtime.status] || runtime.status
                : loading
                  ? "读取中"
                  : "状态未知"
            }}</span
          >
          <span
            v-if="runtime?.version"
            class="text-xs text-[var(--text-tertiary)]"
            >{{ runtime.version }}</span
          >
          <ControlRestartSchedule @notify="notify" />
        </div>
        <div
          class="aw-core-action-cluster flex flex-wrap items-center justify-end gap-2"
        >
          <template v-if="light">
            <Button
              v-for="command in coreCommands.filter(
                (item) => item.key !== 'stop',
              )"
              :key="command.key"
              class="aw-core-command"
              :variant="command.key === 'start' ? 'primary' : 'secondary'"
              :disabled="command.disabled"
              :loading="runtimeAction === command.label"
              @click="action(command.run, command.label)"
              ><component :is="command.icon" :size="14" aria-hidden="true" />{{
                command.label
              }}</Button
            >
          </template>
          <Button
            v-if="actionsCollapsed"
            class="aw-core-command w-8 shrink-0 !px-0"
            :aria-expanded="actionsOpen"
            aria-controls="control-actions"
            :aria-label="
              light ? '更多核心操作' : actionsOpen ? '收起操作' : '展开操作'
            "
            :title="
              light ? '更多核心操作' : actionsOpen ? '收起操作' : '展开操作'
            "
            @click="actionsOpen = !actionsOpen"
          >
            <ChevronDown
              v-if="actionsOpen && !light"
              :size="16"
              aria-hidden="true"
            />
            <MoreHorizontal v-else :size="16" aria-hidden="true" />
          </Button>
          <div
            ref="actionsRow"
            id="control-actions"
            class="aw-core-overflow gap-2 [&>button]:shrink-0"
            :class="
              actionsCollapsed
                ? actionsOpen
                  ? 'absolute right-0 top-full z-20 mt-2 flex w-max max-w-full flex-col items-stretch rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-elevated)] p-2 shadow-[var(--shadow-card)] [&>button]:justify-start'
                  : 'invisible pointer-events-none absolute inset-x-0 top-0 flex h-0 w-full flex-wrap overflow-hidden'
                : 'flex flex-nowrap'
            "
            :inert="actionsCollapsed && !actionsOpen"
            :aria-hidden="actionsCollapsed && !actionsOpen ? true : undefined"
            role="group"
            aria-label="核心操作"
            @click="chooseAction"
          >
            <Button
              v-for="command in coreCommands.filter(
                (item) => !light || item.key === 'stop',
              )"
              :key="command.key"
              :data-stop="command.key === 'stop'"
              :variant="command.key === 'start' ? 'primary' : 'secondary'"
              :disabled="command.disabled"
              :loading="runtimeAction === command.label"
              @click="action(command.run, command.label)"
              ><component :is="command.icon" :size="14" aria-hidden="true" />{{
                command.label
              }}</Button
            >
            <ControlUpdateDialog
              :disabled="busy && !appUpdating"
              @notify="notify"
              @busy="appUpdating = $event"
            />
            <ControlMixedProxyDialog
              :proxy-port="runtime?.proxy_port || 0"
              :inbound-mode="inboundMode"
              :disabled="(busy && !mixedSaving) || !runtime || !inboundMode"
              @message="notify"
              @busy="mixedSaving = $event"
            />
            <ControlNodePanelDialog
              :is-running="isRunning"
              :disabled="busy && !panelSaving"
              @notify="notify"
              @busy="panelSaving = $event"
            />
          </div>
        </div>
      </div>
      <div
        v-if="noConfig"
        class="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-[var(--radius-lg)] bg-[var(--color-warning-bg)] p-3 text-sm text-[var(--color-warning)]"
      >
        <span>当前没有配置文件，请生成配置后启动。</span>
        <Button
          :disabled="busy"
          @click="action(api.generateDefaultConfig, '生成默认配置')"
          >生成默认配置</Button
        >
      </div>
      <div
        class="aw-core-controls mt-5 grid gap-4 border-t border-[var(--border-light)] pt-4 lg:grid-cols-3"
      >
        <ControlUsageSummary ref="usageSummary" />
        <fieldset
          v-for="group in modeGroups"
          :key="group.key"
          class="aw-mode-field relative min-w-0"
          :data-mode="group.key"
          :disabled="
            busy ||
            isRunning ||
            !configReady ||
            !(group.key === 'proxy' ? proxyMode : inboundMode)
          "
        >
          <legend class="h-4 text-xs leading-4 text-[var(--text-secondary)]">
            {{ group.label }}
          </legend>
          <CreamSticker
            :kind="group.key === 'proxy' ? 'waving-cat' : 'puppy'"
            class="aw-mode-sticker"
          />
          <span
            v-if="light && isRunning"
            class="absolute end-0 -top-4 text-[var(--text-tertiary)]"
            title="停止核心后可修改模式"
          >
            <LockKeyhole :size="12" aria-hidden="true" />
            <span class="sr-only">停止核心后可修改模式</span>
          </span>
          <div
            class="aw-control-modes aw-segmented mt-2 grid h-11 grid-cols-3 gap-1 rounded-[var(--radius-lg)] bg-[var(--bg-base)] p-1"
          >
            <label
              v-for="[value, label] in group.options"
              :key="value"
              class="aw-control-mode relative flex h-8 items-center justify-center rounded-[var(--radius-md)] text-xs has-[:disabled]:cursor-not-allowed has-[:disabled]:opacity-50 has-[:focus-visible]:outline has-[:focus-visible]:outline-[var(--color-primary)]"
              :class="
                (group.key === 'proxy' ? proxyMode : inboundMode) === value
                  ? 'bg-[var(--button-primary-bg)] text-[var(--button-primary-text)]'
                  : 'text-[var(--text-secondary)]'
              "
            >
              <input
                type="radio"
                :name="group.key"
                :value="value"
                class="sr-only"
                :checked="
                  (group.key === 'proxy' ? proxyMode : inboundMode) === value
                "
                @change="changeMode(group.key, value, $event)"
              />{{ label }}
            </label>
          </div>
        </fieldset>
      </div>
    </section>

    <div class="aw-dashboard-panels grid items-stretch gap-4 lg:grid-cols-3">
      <ControlNetworkProbes @message="notify" />
      <ControlRuntimeStats
        :is-running="isRunning"
        :proxy-port="runtime?.proxy_port || 0"
        :snapshot="activity.connections.value"
        :proxies="activity.proxies.value"
        :error="
          [activity.connectionError.value, activity.proxyError.value]
            .filter(Boolean)
            .join('；')
        "
      />
    </div>
    <ControlActivityCards
      :is-running="isRunning"
      :snapshot="activity.connections.value"
      :proxies="activity.proxies.value"
      :connection-error="activity.connectionError.value"
      :proxy-error="activity.proxyError.value"
      @refresh="activity.refresh"
      @notify="notify"
    />
  </div>
</template>
