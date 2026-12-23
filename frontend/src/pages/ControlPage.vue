<script setup lang="ts">
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { translate } from "@/services/i18n";
import CreamSticker from "@/components/ui/CreamSticker.vue";
import { computed, onBeforeUnmount, onMounted, onUnmounted, ref } from "vue";
import {
  Clock3,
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
import {
  connectNativeMobileVpn,
  disconnectNativeMobileVpn,
  getNativeMobileVpnSnapshot,
  useNativeMobileVpn,
} from "@/services/mobileBridge";
import type {
  ConfigStatus,
  RuntimeResponse,
  RuntimeStatus,
  WSEvent,
} from "@/services/types";
import Button from "@/components/ui/Button.vue";
import Toast from "@/components/ui/Toast.vue";
import ControlCorePuppy from "./control/ControlCorePuppy.vue";
import ControlRuntimeStats from "./control/ControlRuntimeStats.vue";
import ControlUpdateDialog from "./control/ControlUpdateDialog.vue";
import { appUpdating } from "./settings/appUpdateTask";
import ControlNetworkProbes from "./control/ControlNetworkProbes.vue";
import ControlRestartSchedule from "./ControlRestartSchedule.vue";
import ControlMixedProxyDialog from "./control/ControlMixedProxyDialog.vue";
import { useAdaptiveActions } from "@/composables/useAdaptiveActions";
import { useControlActivity } from "@/composables/useControlActivity";
import ControlActivityCards from "./control/ControlActivityCards.vue";
import ControlUsageSummary from "./control/ControlUsageSummary.vue";
import { vSpotlight } from "@/directives/spotlight";

const runtime = ref<RuntimeResponse | null>(null);
const configStatus = ref<ConfigStatus | null>(null);
const usageSummary = ref<InstanceType<typeof ControlUsageSummary> | null>(null);
const restartSchedule = ref<InstanceType<typeof ControlRestartSchedule> | null>(
  null,
);
const inboundMode = ref("");
const proxyMode = ref("");
const loading = ref(false);
const loadError = ref("");
type CoreAction = "start" | "stop" | "restart" | "reload" | "generate";
const runtimeAction = ref<{ key: CoreAction; label: string } | null>(null);
const modeChanging = ref(false);
const mixedSaving = ref(false);
const headerRow = ref<HTMLElement | null>(null);
const statusGroup = ref<HTMLElement | null>(null);
const actionsRow = ref<HTMLElement | null>(null);
const { actionsOpen, chooseAction } = useAdaptiveActions(
  headerRow,
  statusGroup,
  actionsRow,
  "control-actions",
  true,
);
const message = ref("");
const messageType = ref<"success" | "error" | "info">("success");
let cancelled = false;

const labels: Record<RuntimeStatus, string> = {
  running: translate("运行中"),
  starting: translate("启动中"),
  stopping: translate("停止中"),
  stopped: translate("已停止"),
  error: translate("异常"),
  no_config: translate("无配置"),
};
const isRunning = computed(() => runtime.value?.status === "running");
const stopping = computed(
  () =>
    runtimeAction.value?.key === "stop" || runtime.value?.status === "stopping",
);
const chaseProgressLabel = computed(() => {
  const pending = runtimeAction.value;
  if (stopping.value) return labels.stopping;
  if (pending && pending.key !== "generate") return pending.label;
  if (runtime.value?.status === "starting") return labels.starting;
  return loading.value && !runtime.value ? translate("读取中") : "";
});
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
    ["starting", "stopping"].includes(runtime.value?.status || ""),
);
const configReady = computed(
  () => !!runtime.value && configStatus.value?.has_config === true,
);
const nativeVpn = useNativeMobileVpn();
const isNativeMobile = nativeVpn.isNative;
const nativeVpnBusy = computed(
  () =>
    isNativeMobile && (!nativeVpn.state.ready || nativeVpn.state.connecting),
);
const mobileMixedHint = translate(
  "移动端系统 VPN 需要 TUN 或 TUN + Mixed 模式",
);

function isModeOptionDisabled(kind: "inbound" | "proxy", value: string) {
  return isNativeMobile && kind === "inbound" && value === "mixed";
}

async function startCoreWithNativeVpn() {
  if (isNativeMobile) {
    const vpn = getNativeMobileVpnSnapshot() ?? nativeVpn.state;
    if (!vpn?.connected) {
      await connectNativeMobileVpn();
      return;
    }
  }
  await api.startCore();
}

async function stopCoreWithNativeVpn() {
  if (isNativeMobile) {
    const vpn = getNativeMobileVpnSnapshot() ?? nativeVpn.state;
    if (vpn?.connected) {
      await disconnectNativeMobileVpn();
      return;
    }
  }
  await api.stopCore();
}

async function restartCoreWithNativeVpn() {
  if (isNativeMobile) {
    const vpn = getNativeMobileVpnSnapshot() ?? nativeVpn.state;
    if (!vpn?.connected) {
      await connectNativeMobileVpn();
      return;
    }
  }
  await api.restartCore();
}

const coreCommands = computed(
  () =>
    [
      isRunning.value
        ? {
            key: "stop" as const,
            label: translate("停止核心"),
            icon: Square,
            run: stopCoreWithNativeVpn,
            disabled: busy.value || nativeVpnBusy.value,
          }
        : {
            key: "start" as const,
            label: translate("启动核心"),
            icon: Play,
            run: startCoreWithNativeVpn,
            disabled:
              busy.value ||
              !runtime.value ||
              nativeVpnBusy.value ||
              (!isNativeMobile && !configReady.value),
          },
      {
        key: "restart",
        label: translate("重启核心"),
        icon: RotateCcw,
        run: restartCoreWithNativeVpn,
        disabled: busy.value || nativeVpnBusy.value || !isRunning.value,
      },
      {
        key: "reload",
        label: translate("重载配置"),
        icon: RefreshCw,
        run: api.reloadConfig,
        disabled: busy.value || !configReady.value,
      },
    ] as const,
);
const primaryCoreCommands = computed(() =>
  coreCommands.value.filter((item) => item.key !== "stop"),
);
const overflowCoreCommands = computed(() => [
  ...primaryCoreCommands.value,
  ...coreCommands.value.filter((item) => item.key === "stop"),
]);
const modeGroups = [
  {
    key: "proxy",
    label: translate("代理模式"),
    options: [
      ["rule", translate("规则")],
      ["global", translate("全局")],
      ["direct", translate("直连")],
    ],
  },
  {
    key: "inbound",
    label: translate("入站模式"),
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
    if (results[0].status === "rejected") configStatus.value = null;
    if (results[1].status === "rejected") inboundMode.value = "";
    if (results[2].status === "rejected") proxyMode.value = "";
    const names = [
      translate("配置状态"),
      translate("入站模式"),
      translate("代理模式"),
    ];
    loadError.value = results
      .map((result, index) =>
        result.status === "rejected"
          ? `${names[index]}: ${result.reason?.message || translate("请求失败")}`
          : "",
      )
      .filter(Boolean)
      .join("；");
  } catch (error: any) {
    if (!cancelled) {
      runtime.value = null;
      configStatus.value = null;
      inboundMode.value = "";
      proxyMode.value = "";
      loadError.value = translate("运行状态加载失败: {0}", error.message);
    }
  } finally {
    loading.value = false;
  }
}
async function action(
  key: CoreAction,
  fn: () => Promise<unknown>,
  label: string,
) {
  if (
    busy.value ||
    (key !== "generate" && !runtime.value) ||
    ((key === "start" || key === "stop" || key === "restart") &&
      nativeVpnBusy.value)
  )
    return;
  runtimeAction.value = { key, label };
  try {
    await fn();
    if (!cancelled) notify(translate("{0}成功", label));
  } catch (error: any) {
    if (!cancelled)
      notify(translate("{0}失败: {1}", label, error.message), "error");
  } finally {
    await refresh();
    runtimeAction.value = null;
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
  if (isModeOptionDisabled(kind, mode)) {
    notify(mobileMixedHint, "info");
    return;
  }
  if (isRunning.value || busy.value || !configReady.value) return;
  modeChanging.value = true;
  try {
    if (kind === "inbound") {
      await api.setInboundMode(mode);
    } else {
      await api.setProxyMode(mode);
    }
    currentMode.value = mode;
    notify(translate("模式已保存，下次启动核心时使用"));
  } catch (error: any) {
    notify(translate("切换模式失败: {0}", error.message), "error");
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
      notify(translate("核心异常: {0}", data.error), "error");
  } else if (event.type === "config.status") {
    configStatus.value = data;
  } else if (event.type === "core.restart_schedule") {
    if (data.status === "succeeded") notify(translate("核心定时重启完成"));
    else if (data.status === "failed")
      notify(
        translate("核心定时重启失败: {0}", data.error || "未知错误"),
        "error",
      );
  }
});
function appliedProxyMode(event: Event) {
  proxyMode.value = (event as CustomEvent<string>).detail;
}
onMounted(() =>
  window.addEventListener("ackwrap:proxy-mode", appliedProxyMode),
);
onUnmounted(() =>
  window.removeEventListener("ackwrap:proxy-mode", appliedProxyMode),
);
onMounted(refresh);
onBeforeUnmount(() => {
  cancelled = true;
});
</script>

<template>
  <div class="aw-dashboard space-y-4">
    <Toast :message="message" :type="messageType" @dismiss="message = ''" />
    <h1 class="sr-only">{{ translate("控制面板") }}</h1>
    <Teleport to="#control-header-actions">
      <Button
        class="aw-dashboard-refresh w-8 !px-0"
        :disabled="busy"
        :loading="loading"
        :aria-label="translate('刷新控制面板')"
        :title="translate('刷新控制面板')"
        @click="refresh"
      >
        <template #icon><RefreshCw :size="14" aria-hidden="true" /></template>
      </Button>
    </Teleport>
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
      <div
        ref="headerRow"
        class="aw-core-header relative grid items-center gap-2 sm:gap-4"
      >
        <div
          ref="statusGroup"
          class="aw-core-status flex min-w-0 flex-wrap items-center gap-2 sm:gap-3"
        >
          <Power :size="20" class="aw-core-power text-[var(--color-primary)]" />
          <h2 class="font-semibold">sing-box</h2>
          <span
            role="status"
            :data-running="isRunning && !stopping"
            class="text-sm"
            :class="
              isRunning && !stopping
                ? 'text-[var(--color-success)]'
                : 'text-[var(--text-secondary)]'
            "
            >{{
              stopping
                ? labels.stopping
                : runtime
                  ? labels[runtime.status] || runtime.status
                  : loading
                    ? translate("读取中")
                    : translate("状态未知")
            }}</span
          >
          <span
            v-if="runtime?.version"
            class="text-xs text-[var(--text-tertiary)]"
            >{{ runtime.version }}</span
          >
          <ControlRestartSchedule ref="restartSchedule" @notify="notify" />
        </div>
        <div
          class="aw-core-action-cluster relative flex flex-wrap items-center justify-end gap-2"
        >
          <Button
            v-for="command in primaryCoreCommands"
            :key="command.key"
            class="aw-core-command aw-core-inline-command"
            :variant="command.key === 'start' ? 'primary' : 'secondary'"
            :disabled="command.disabled"
            :loading="runtimeAction?.key === command.key"
            @click="action(command.key, command.run, command.label)"
          >
            <template #icon>
              <component :is="command.icon" :size="14" aria-hidden="true" />
            </template>
            {{ command.label }}
          </Button>
          <Button
            class="aw-core-command w-8 shrink-0 !px-0"
            :aria-expanded="actionsOpen"
            aria-controls="control-actions"
            :aria-label="translate('更多核心操作')"
            :title="translate('更多核心操作')"
            @click="actionsOpen = !actionsOpen"
          >
            <MoreHorizontal :size="16" aria-hidden="true" />
          </Button>
          <div
            ref="actionsRow"
            id="control-actions"
            class="aw-core-overflow gap-2 [&>button]:shrink-0"
            :class="
              actionsOpen
                ? 'absolute right-0 top-full z-20 mt-2 flex w-max flex-col items-stretch rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-elevated)] p-2 shadow-[var(--shadow-card)] [&>button]:justify-start'
                : 'hidden'
            "
            :inert="!actionsOpen"
            role="group"
            :aria-label="translate('核心操作')"
            @click="chooseAction"
          >
            <Button
              v-for="command in overflowCoreCommands"
              :key="`overflow-${command.key}`"
              :class="{ 'aw-core-overflow-primary': command.key !== 'stop' }"
              :data-primary="command.key === 'start' || undefined"
              :data-stop="command.key === 'stop' || undefined"
              variant="secondary"
              :disabled="command.disabled"
              :loading="runtimeAction?.key === command.key"
              @click="action(command.key, command.run, command.label)"
            >
              <template #icon>
                <component :is="command.icon" :size="14" aria-hidden="true" />
              </template>
              {{ command.label }}
            </Button>
            <Button
              class="aw-core-overflow-primary"
              variant="secondary"
              @click="restartSchedule?.show()"
            >
              <template #icon>
                <Clock3 :size="14" aria-hidden="true" />
              </template>
              {{ translate("定时重启") }}
            </Button>
            <ControlUpdateDialog
              :disabled="busy && !appUpdating"
              @notify="notify"
            />
            <ControlMixedProxyDialog
              :proxy-port="runtime?.proxy_port || 0"
              :inbound-mode="inboundMode"
              :disabled="(busy && !mixedSaving) || !runtime || !inboundMode"
              @message="notify"
              @busy="mixedSaving = $event"
            />
          </div>
        </div>
        <ControlCorePuppy :progress-label="chaseProgressLabel" />
      </div>
      <div
        v-if="noConfig"
        class="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-[var(--radius-lg)] bg-[var(--color-warning-bg)] p-3 text-sm text-[var(--color-warning)]"
      >
        <span>{{ translate("当前没有配置文件，请生成配置后启动。") }}</span>
        <Button
          :disabled="busy"
          @click="
            action(
              'generate',
              api.generateDefaultConfig,
              translate('生成默认配置'),
            )
          "
          >{{ translate("生成默认配置") }}</Button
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
            :key="group.key === 'proxy' ? proxyMode : inboundMode"
            :kind="group.key === 'proxy' ? 'waving-cat' : 'puppy'"
            :data-mode-ready="
              !!(group.key === 'proxy' ? proxyMode : inboundMode)
            "
            class="aw-mode-sticker"
          />
          <span
            v-if="isRunning"
            class="absolute end-0 -top-4 text-[var(--text-tertiary)]"
            :title="translate('停止核心后可修改模式')"
          >
            <LockKeyhole :size="12" aria-hidden="true" />
            <span class="sr-only">{{ translate("停止核心后可修改模式") }}</span>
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
              :title="
                isModeOptionDisabled(group.key, value)
                  ? mobileMixedHint
                  : undefined
              "
              @click="
                isModeOptionDisabled(group.key, value) &&
                !isRunning &&
                !busy &&
                notify(mobileMixedHint, 'info')
              "
            >
              <input
                type="radio"
                :name="group.key"
                :value="value"
                class="sr-only"
                :disabled="isModeOptionDisabled(group.key, value)"
                :checked="
                  (group.key === 'proxy' ? proxyMode : inboundMode) === value
                "
                @change="changeMode(group.key, value, $event)"
              />{{ label }}
            </label>
            <GlassSelection
              :active="group.key === 'proxy' ? proxyMode : inboundMode"
            />
          </div>
        </fieldset>
      </div>
    </section>

    <div class="aw-dashboard-panels grid items-stretch gap-4 lg:grid-cols-3">
      <ControlNetworkProbes
        :is-running="isRunning"
        :proxy-mode="proxyMode"
        :vpn-connected="isNativeMobile ? nativeVpn.state.connected : isRunning"
        @message="notify"
      />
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
      :proxy-rates="activity.proxyRates.value"
      :connection-error="activity.connectionError.value"
      :proxy-error="activity.proxyError.value"
      @refresh="activity.refresh"
      @notify="notify"
    />
  </div>
</template>
