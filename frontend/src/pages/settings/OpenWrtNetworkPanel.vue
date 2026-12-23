<script setup lang="ts">
import { translate } from "@/services/i18n";
import {
  computed,
  nextTick,
  onBeforeUnmount,
  onMounted,
  ref,
  useId,
  watch,
} from "vue";
import { RefreshCw, Route, ShieldCheck, Wrench } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import { api } from "@/services/api";
import type {
  GeneralSettings,
  RuntimeNetworkStatus,
  RuntimeStatus,
} from "@/services/types";

const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error"];
}>();
type NetworkSetting =
  | "dnsmasq_takeover_enabled"
  | "real_ip_ping_bypass_enabled"
  | "device_protection_enabled";
const network = ref<{
  settings: GeneralSettings;
  inbound: string;
  proxy: string;
} | null>(null);
const coreStatus = ref<RuntimeStatus | null>(null);
const takeover = ref<RuntimeNetworkStatus | null>(null);
const refreshing = ref(false);
const saving = ref(false);
const readError = ref("");
const confirmation = ref<HTMLDialogElement | null>(null);
const confirmationID = useId();
const protectionChange = ref<{ enabled: boolean; title: string } | null>(null);
let disposed = false;
let runtimeRevision = 0;
let refreshQueued = false;

const coreLabels: Record<RuntimeStatus, string> = {
  no_config: translate("无配置"),
  stopped: translate("已停止"),
  starting: translate("启动中"),
  running: translate("运行中"),
  stopping: translate("停止中"),
  error: translate("异常"),
};
const inboundLabels: Record<string, string> = {
  mixed: "Mixed",
  tun: "TUN",
  tun_mixed: "TUN + Mixed",
};
const proxyLabels: Record<string, string> = {
  rule: translate("规则"),
  global: translate("全局"),
  direct: translate("直连"),
};
const protectionLabels = {
  disabled: translate("未开启"),
  protected: translate("常驻规则已核验"),
  blocked: translate("外网阻断规则已核验"),
  error: translate("核验异常"),
};
const settings = computed(() => network.value?.settings);
const scope = computed(() => settings.value?.device_protection_scope);
const protectionStatus = computed(
  () => settings.value?.device_protection_status,
);
const coreTransitioning = computed(
  () => coreStatus.value === "starting" || coreStatus.value === "stopping",
);
const coreBusy = computed(
  () =>
    coreStatus.value === "running" ||
    coreTransitioning.value ||
    protectionStatus.value === "protected",
);
const protectionModeConfigured = computed(
  () =>
    network.value?.proxy === "rule" &&
    (network.value.inbound === "tun" || network.value.inbound === "tun_mixed"),
);
const canEdit = computed(
  () =>
    !!network.value &&
    coreStatus.value !== null &&
    !coreBusy.value &&
    !refreshing.value &&
    !saving.value,
);
const verificationLabel = computed(() => {
  if (coreTransitioning.value) return translate("等待核心操作完成");
  if (refreshing.value || saving.value) return translate("正在核验…");
  if (
    protectionStatus.value === "disabled" &&
    !settings.value?.device_protection_supported
  )
    return translate("环境不支持");
  return protectionStatus.value
    ? protectionLabels[protectionStatus.value]
    : translate("未核验");
});
const switchRows = [
  {
    key: "dnsmasq_takeover_enabled",
    label: translate("接管 dnsmasq"),
    description: translate(
      "只在 TUN 入站且启用 DNS 管理时接管；停止核心会还原 dnsmasq，常驻设备防护不随之解除。",
    ),
  },
  {
    key: "real_ip_ping_bypass_enabled",
    label: translate("真实 IP Ping 直连"),
    description: translate(
      "在 TUN 下绕过真实 IP 的 IPv4/IPv6 Ping；设备规则优先，FakeIP 除外。",
    ),
  },
] as const;
const takeoverRows = [
  { key: "tun", label: "TUN" },
  { key: "dnsmasq", label: "dnsmasq" },
] as const;

async function readNetwork() {
  const revision = runtimeRevision;
  try {
    const [settings, inbound, proxy] = await Promise.all([
      api.getGeneralSettings(),
      api.getInboundMode(),
      api.getProxyMode(),
    ]);
    if (disposed) return null;
    const [runtime, observed] = await Promise.all([
      api.getRuntime(),
      api.getRuntimeNetwork().catch(() => null),
    ]);
    if (disposed) return null;
    // A newer realtime event beats a REST snapshot. The REST endpoint also
    // does not report the intermediate starting/stopping states.
    if (
      revision === runtimeRevision &&
      (!coreTransitioning.value || !connected.value)
    ) {
      coreStatus.value = runtime.status;
      takeover.value = observed;
    }
    network.value = { settings, inbound: inbound.mode, proxy: proxy.mode };
    readError.value = "";
    return settings;
  } catch (cause) {
    if (!disposed) {
      network.value = null;
      takeover.value = null;
      if (revision === runtimeRevision && !coreTransitioning.value)
        coreStatus.value = null;
      const detail = cause instanceof Error ? `：${cause.message}` : "";
      readError.value = translate(
        "无法读取 OpenWrt 网络状态，请刷新重试{0}",
        detail,
      );
    }
    return null;
  }
}

async function refresh() {
  if (disposed) return;
  if (refreshing.value || saving.value) {
    refreshQueued = true;
    return;
  }
  refreshing.value = true;
  try {
    do {
      refreshQueued = false;
      await readNetwork();
    } while (refreshQueued && !disposed);
  } finally {
    refreshing.value = false;
  }
}

function canSetProtection(enable: boolean) {
  return (
    canEdit.value &&
    (!enable ||
      (settings.value?.device_protection_supported === true &&
        protectionModeConfigured.value))
  );
}

async function save(key: NetworkSetting, enabled: boolean, label: string) {
  if (!canEdit.value) return;
  saving.value = true;
  try {
    await api.setGeneralSettings({
      [key]: enabled,
      ...(key === "device_protection_enabled"
        ? { confirm_device_protection: true }
        : {}),
    });
    if (disposed) return;
    const confirmed = await readNetwork();
    if (disposed) return;
    if (!confirmed) {
      emit(
        "notify",
        translate("{0}已提交，但无法核实结果，请刷新状态。", label),
        "error",
      );
      return;
    }
    if (confirmed[key] !== enabled) {
      emit(
        "notify",
        translate("{0}回读结果与提交值不一致，请检查当前状态。", label),
        "error",
      );
    } else if (key === "device_protection_enabled") {
      const status = confirmed.device_protection_status;
      if (
        enabled
          ? status === "protected" || status === "blocked"
          : status === "disabled"
      ) {
        emit("notify", `${label}：${protectionLabels[status]}`);
      } else if (!confirmed.device_protection_error) {
        emit(
          "notify",
          translate("{0}已提交，但防火墙状态未通过核验。", label),
          "error",
        );
      }
    } else {
      emit("notify", translate("{0}设置已保存", label));
    }
  } catch (cause) {
    if (!disposed) {
      const detail =
        cause instanceof Error ? cause.message : translate("请求失败");
      emit("notify", translate("{0}失败：{1}", label, detail), "error");
      await readNetwork();
    }
  } finally {
    saving.value = false;
    if (refreshQueued) void refresh();
  }
}

function changeSwitch(event: Event, row: (typeof switchRows)[number]) {
  const input = event.currentTarget as HTMLInputElement;
  const enabled = input.checked;
  input.checked = settings.value?.[row.key] ?? false;
  void save(row.key, enabled, row.label);
}

async function askProtection(enabled: boolean) {
  if (
    !canSetProtection(enabled) ||
    !confirmation.value ||
    confirmation.value.open
  )
    return;
  const configured = settings.value?.device_protection_enabled;
  const title = enabled
    ? configured
      ? translate("重新应用常驻防泄漏")
      : translate("开启常驻防泄漏")
    : configured
      ? translate("关闭常驻防泄漏")
      : translate("解除残留保护");
  protectionChange.value = { enabled, title };
  await nextTick();
  if (!confirmation.value || confirmation.value.open) return;
  confirmation.value.returnValue = "";
  confirmation.value.showModal();
}

function confirmProtection(event: Event) {
  const dialog = event.currentTarget as HTMLDialogElement;
  const confirmed = dialog.returnValue === "apply";
  dialog.returnValue = "";
  const change = protectionChange.value;
  protectionChange.value = null;
  if (!confirmed || !change) return;
  if (!canSetProtection(change.enabled)) {
    emit("notify", translate("网络状态已变化，请重新确认后再试。"), "error");
    return;
  }
  void save("device_protection_enabled", change.enabled, change.title);
}

const { connected } = useRealtimeSocket((event) => {
  if (event.type !== "core.status" && event.type !== "runtime.status") return;
  const status = (event.data as { status?: RuntimeStatus } | null)?.status;
  if (!status || !(status in coreLabels) || status === coreStatus.value) return;
  runtimeRevision++;
  coreStatus.value = status;
  takeover.value = null;
  if (!coreTransitioning.value) void refresh();
});

watch(connected, (value) => {
  // Recheck after reconnection, when a lifecycle change may have been missed.
  if (value) void refresh();
  else takeover.value = null;
});
onMounted(refresh);
onBeforeUnmount(() => {
  disposed = true;
});
</script>

<template>
  <div class="space-y-4">
    <div class="flex flex-wrap items-start justify-between gap-3">
      <div>
        <h2 class="font-semibold">{{ translate("OpenWrt 网络与防火墙") }}</h2>
        <p class="mt-1 text-xs text-[var(--text-secondary)]">
          {{
            translate(
              "管理 Ackwrap 的透明代理与设备防护。防火墙区域、端口放行等系统规则仍在 LuCI 管理。",
            )
          }}
        </p>
      </div>
      <Button
        size="sm"
        :loading="refreshing"
        :disabled="saving"
        @click="refresh"
      >
        <RefreshCw :size="14" />{{ translate("刷新网络状态") }}
      </Button>
    </div>
    <div role="alert">
      <p
        v-if="readError"
        class="break-words rounded-[var(--radius-lg)] bg-[var(--color-error-bg)] p-3 text-sm text-[var(--color-error)]"
      >
        {{ readError }}
      </p>
    </div>

    <div class="grid items-start gap-4 lg:grid-cols-2">
      <section
        class="space-y-4 rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
      >
        <div>
          <h3 class="flex items-center gap-2 font-semibold">
            <Route
              :size="18"
              aria-hidden="true"
              class="text-[var(--color-primary)]"
            />
            {{ translate("TUN 与 DNS 接管") }}
          </h3>
          <p class="mt-2 text-xs leading-5 text-[var(--text-secondary)]">
            {{
              translate(
                "Mixed 只提供 HTTP/SOCKS 代理，不接管 LAN。TUN 自动重定向规则由核心按活动配置管理。",
              )
            }}
          </p>
        </div>
        <dl
          class="grid grid-cols-3 gap-2 rounded-[var(--radius-lg)] bg-[var(--bg-base)] p-3 text-xs"
        >
          <div>
            <dt class="text-[var(--text-secondary)]">
              {{ translate("配置的入站") }}
            </dt>
            <dd class="mt-1 font-medium">
              {{ inboundLabels[network?.inbound || ""] || translate("未读取") }}
            </dd>
          </div>
          <div>
            <dt class="text-[var(--text-secondary)]">
              {{ translate("配置的代理模式") }}
            </dt>
            <dd class="mt-1 font-medium">
              {{ proxyLabels[network?.proxy || ""] || translate("未读取") }}
            </dd>
          </div>
          <div>
            <dt class="text-[var(--text-secondary)]">
              {{ translate("核心状态") }}
            </dt>
            <dd class="mt-1 font-medium">
              {{ coreStatus ? coreLabels[coreStatus] : translate("未核验") }}
            </dd>
          </div>
        </dl>
        <div role="status">
          <dl class="grid gap-2 text-xs sm:grid-cols-2">
            <div v-for="{ key, label } in takeoverRows" :key="key">
              <dt class="font-medium">
                {{ label }} {{ translate("本机核验") }}
              </dt>
              <dd
                :class="
                  takeover?.[key].status === 'error'
                    ? 'text-[var(--color-error)]'
                    : 'text-[var(--text-secondary)]'
                "
              >
                {{
                  takeover?.[key].message || translate("未核验，可刷新网络状态")
                }}
              </dd>
            </div>
          </dl>
        </div>
        <p class="text-xs text-[var(--text-tertiary)]">
          {{
            translate(
              "核验仅覆盖本机的 TUN 接口、重定向规则及 dnsmasq 转发设置；LAN 实际转发仍需从客户端验证。",
            )
          }}
          <RouterLink
            to="/control"
            class="focus-ring whitespace-nowrap text-[var(--color-primary)] underline"
            >{{ translate("去控制面板") }}</RouterLink
          >
        </p>
        <label
          v-for="row in switchRows"
          :key="row.key"
          :for="`${confirmationID}-${row.key}`"
          class="flex min-h-12 items-center justify-between gap-4 rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] px-3 py-2"
        >
          <span>
            <span
              :id="`${confirmationID}-${row.key}-label`"
              class="block text-sm font-medium"
            >
              {{ row.label }}
              <span
                class="ml-1 text-xs font-normal text-[var(--text-secondary)]"
              >
                {{
                  settings
                    ? settings[row.key]
                      ? translate("已配置开启")
                      : translate("已配置关闭")
                    : translate("未读取")
                }}
              </span>
            </span>
            <span
              :id="`${confirmationID}-${row.key}-description`"
              class="mt-1 block text-xs leading-5 text-[var(--text-secondary)]"
            >
              {{ row.description }}
              <template
                v-if="
                  row.key === 'dnsmasq_takeover_enabled' &&
                  settings &&
                  !settings.dnsmasq_takeover_supported
                "
              >
                {{ translate("当前环境不支持 dnsmasq 接管。") }}
              </template>
            </span>
          </span>
          <input
            v-if="settings"
            :id="`${confirmationID}-${row.key}`"
            type="checkbox"
            class="aw-switch focus-ring shrink-0"
            :checked="settings[row.key]"
            :disabled="
              !canEdit ||
              (row.key === 'dnsmasq_takeover_enabled' &&
                !settings.dnsmasq_takeover_supported)
            "
            :aria-labelledby="`${confirmationID}-${row.key}-label`"
            :aria-describedby="`${confirmationID}-${row.key}-description`"
            @change="changeSwitch($event, row)"
          />
        </label>
        <p
          v-if="coreStatus === 'error'"
          class="text-xs text-[var(--color-warning)]"
        >
          {{
            translate(
              "核心异常不代表网络资源已清理；若无法正常停止，请查看下方网络恢复说明。",
            )
          }}
        </p>
        <p v-else-if="coreBusy" class="text-xs text-[var(--text-secondary)]">
          {{ translate("请先停止核心，再修改接管或防火墙设置。") }}
        </p>
      </section>

      <section
        class="space-y-4 rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
      >
        <div>
          <h3 class="flex items-center gap-2 font-semibold">
            <ShieldCheck
              :size="18"
              aria-hidden="true"
              class="text-[var(--color-primary)]"
            />
            {{ translate("设备常驻防泄漏") }}
          </h3>
          <p class="mt-2 text-xs leading-5 text-[var(--text-secondary)]">
            {{
              translate(
                "核心停止后，独立的 fw4 规则仍阻断受保护设备外网，保留局域网和已配置的 IP/CIDR 接口直连例外。",
              )
            }}
          </p>
        </div>
        <div
          class="space-y-1 rounded-[var(--radius-lg)] bg-[var(--bg-base)] p-3 text-sm"
        >
          <p>
            {{ translate("防泄漏设置：")
            }}{{
              settings
                ? settings.device_protection_enabled
                  ? translate("已开启")
                  : translate("已关闭")
                : translate("未读取")
            }}
          </p>
          <p role="status">
            {{ translate("后端核验：") }}{{ verificationLabel }}
            <span
              v-if="settings?.device_protection_count"
              class="text-xs text-[var(--text-secondary)]"
            >
              {{ translate("· 已记录") }} {{ settings.device_protection_count }}
              {{ translate("个 MAC / 地址范围") }}
            </span>
          </p>
          <p
            v-if="scope"
            class="text-xs leading-5 text-[var(--text-secondary)]"
          >
            IPv4 × {{ scope.ipv4 }} · IPv6 × {{ scope.ipv6 }} · MAC ×
            {{ scope.mac }}
          </p>
          <p
            v-if="scope?.ipv4 && !scope.ipv6 && !scope.mac"
            role="alert"
            class="text-xs leading-5 text-[var(--color-warning)]"
          >
            {{
              translate(
                "当前只保护已登记的 IPv4。请在路由规则中编辑设备，查找并补充 IPv6 或绑定 MAC，再确认应用。",
              )
            }}
          </p>
          <p
            v-if="settings?.device_protection_error"
            role="alert"
            class="break-words text-xs text-[var(--color-error)]"
          >
            {{ settings.device_protection_error }}
          </p>
        </div>
        <p class="text-xs leading-5 text-[var(--text-secondary)]">
          {{
            translate(
              "开启前请关闭软硬件流量卸载，并启用至少一条已绑定固定节点的设备规则。MAC 绑定必须开启此保护。",
            )
          }}
        </p>
        <p
          v-if="settings && !settings.device_protection_supported"
          class="text-xs text-[var(--color-warning)]"
        >
          {{ translate("当前环境缺少 OpenWrt/fw4 防护集成，无法开启。") }}
        </p>
        <p
          v-else-if="settings && !protectionModeConfigured"
          class="text-xs text-[var(--color-warning)]"
        >
          {{ translate("开启需要选择规则模式与 TUN（或 TUN + Mixed）。") }}
        </p>
        <p
          v-if="protectionStatus === 'protected'"
          class="text-xs text-[var(--text-secondary)]"
        >
          {{ translate("核验的是防火墙规则，不是设备流量是否经过代理。") }}
        </p>
        <div class="flex flex-wrap gap-2">
          <Button
            :variant="
              settings?.device_protection_enabled ? 'danger' : 'primary'
            "
            :disabled="!canSetProtection(!settings?.device_protection_enabled)"
            :loading="saving"
            @click="askProtection(!settings?.device_protection_enabled)"
          >
            {{
              settings?.device_protection_enabled
                ? translate("关闭常驻防泄漏")
                : translate("开启常驻防泄漏")
            }}
          </Button>
          <Button
            v-if="protectionStatus === 'error'"
            :disabled="!canSetProtection(!!settings?.device_protection_enabled)"
            @click="askProtection(!!settings?.device_protection_enabled)"
          >
            {{
              settings?.device_protection_enabled
                ? translate("重新应用防护")
                : translate("解除残留保护")
            }}
          </Button>
        </div>
        <div class="flex flex-wrap gap-x-3 gap-y-2 text-xs">
          <RouterLink
            to="/rules"
            class="focus-ring text-[var(--color-primary)] underline"
            >{{ translate("管理设备规则") }}</RouterLink
          >
          <RouterLink
            to="/settings#bypass"
            aria-current-value="false"
            class="focus-ring text-[var(--color-primary)] underline"
            >{{ translate("查看流量排除") }}</RouterLink
          >
        </div>
      </section>
    </div>

    <section
      class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
    >
      <h3 class="flex items-center gap-2 font-semibold">
        <Wrench
          :size="18"
          aria-hidden="true"
          class="text-[var(--color-primary)]"
        />
        {{ translate("网络恢复") }}
      </h3>
      <p class="mt-2 text-xs leading-5 text-[var(--text-secondary)]">
        {{
          translate(
            "DNS 或策略路由残留时，从局域网管理入口打开「LuCI → 服务 → Ackwrap → 网络修复」。 强制修复保留常驻防泄漏；强制重置还会解除常驻阻断，设备可能恢复直连。 两者都保留节点、订阅和设备规则，修复后服务保持停止。",
          )
        }}
      </p>
    </section>

    <dialog
      ref="confirmation"
      class="protection-confirm m-auto max-h-[calc(100dvh-2rem)] overflow-y-auto rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-elevated)] p-5 text-[var(--text-primary)] shadow-[var(--shadow-xl)]"
      :aria-labelledby="`${confirmationID}-title`"
      :aria-describedby="`${confirmationID}-description`"
      @close="confirmProtection"
    >
      <h1 :id="`${confirmationID}-title`" class="font-semibold">
        {{ protectionChange?.title }}
      </h1>
      <p
        :id="`${confirmationID}-description`"
        class="mt-2 text-sm leading-6 text-[var(--text-secondary)]"
      >
        {{
          protectionChange?.enabled
            ? translate(
                "这会立即对受保护设备应用外网阻断规则。请确认仍可从局域网管理路由器。",
              )
            : translate(
                "解除常驻阻断后，设备可能恢复外网直连。若仍有启用的 MAC 规则，须先停用这些规则或恢复防护，核心才能启动。",
              )
        }}
      </p>
      <p
        v-if="protectionChange && !canSetProtection(protectionChange.enabled)"
        role="status"
        class="mt-2 text-xs text-[var(--color-warning)]"
      >
        {{ translate("当前网络状态不允许提交，请等待核验完成或取消后重试。") }}
      </p>
      <form method="dialog" class="mt-4 flex flex-wrap justify-end gap-2">
        <Button type="submit" value="cancel" autofocus>{{
          translate("取消")
        }}</Button>
        <Button
          type="submit"
          value="apply"
          :variant="protectionChange?.enabled ? 'primary' : 'danger'"
          :disabled="
            !protectionChange || !canSetProtection(protectionChange.enabled)
          "
          >{{ translate("确认") }}{{ protectionChange?.title }}</Button
        >
      </form>
    </dialog>
  </div>
</template>

<style scoped>
.protection-confirm {
  inline-size: min(28rem, calc(100% - 2rem));
}
.protection-confirm:modal {
  overscroll-behavior: contain;
}
.protection-confirm::backdrop {
  overflow: hidden;
  overscroll-behavior: contain;
  background: var(--bg-overlay);
}
</style>
