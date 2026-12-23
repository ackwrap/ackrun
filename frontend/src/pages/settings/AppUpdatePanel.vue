<script setup lang="ts">
import { displayLocale, translate } from "@/services/i18n";
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import {
  CheckCircle2,
  Download,
  ExternalLink,
  RefreshCw,
  Rocket,
} from "lucide-vue-next";
import { api } from "@/services/api";
import {
  appUpdating as installing,
  installSnapshot,
  observeInstall,
} from "./appUpdateTask";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import type { AppUpdateInstallStatus, AppUpdateStatus } from "@/services/types";
import Button from "@/components/ui/Button.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";

const props = withDefaults(
  defineProps<{ compact?: boolean; disabled?: boolean }>(),
  {
    compact: false,
    disabled: false,
  },
);
const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();

const acceleration = ref("ghproxy");
const customMirror = ref("");
const status = ref<AppUpdateStatus | null>(null);
const checking = ref(false);
const checked = ref(false);
const loaded = ref(false);
const saving = ref(false);
const settingsError = ref("");
const saved = ref("");
const draft = computed(() =>
  JSON.stringify([acceleration.value, customMirror.value]),
);
const dirty = computed(() => loaded.value && saved.value !== draft.value);
const preferencesBlocked = computed(
  () => !props.compact && (!loaded.value || saving.value || dirty.value),
);
const confirmOpen = ref(false);
const checkError = ref("");
let disposed = false;
const delayed = ref(false);
let delayTimer: number | undefined;

const panel =
  "rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]";
const input =
  "aw-input w-full outline-none focus:border-[var(--color-primary)]";

const statusTone = computed(() => {
  if (checkError.value || status.value?.update_error) return "error";
  if (!status.value) return "neutral";
  if (installing.value || status.value.updating) return "warning";
  return checked.value && status.value.update_available ? "warning" : "neutral";
});

const statusLabel = computed(() => {
  if (checking.value) return translate("正在检查");
  if (checkError.value) return translate("检查失败");
  if (status.value?.update_error) return translate("安装失败");
  if (!status.value) return translate("尚未检查");
  if (installing.value || status.value.updating) return translate("正在安装");
  if (!checked.value) return translate("尚未检查");
  if (!status.value.update_available) return translate("检查完成");
  return status.value.can_install
    ? translate("发现新版本")
    : translate("不可在线安装");
});
const busy = computed(() => installing.value || !!status.value?.updating);
const isMobileTarget = computed(
  () =>
    hasNativeMobileShell() ||
    status.value?.platform === "android" ||
    status.value?.platform === "ios",
);
const updateSubtitle = computed(() => {
  if (isMobileTarget.value)
    return translate("客户端、后端和内嵌 sing-box 随同一个移动端安装包更新。");
  if (
    status.value?.package_type === "openwrt" ||
    status.value?.asset_name?.endsWith(".ipk")
  )
    return translate("WebUI、后端和内嵌 sing-box 随同一个 OpenWrt IPK 更新。");
  if (
    status.value?.package_type === "desktop" ||
    status.value?.platform === "windows" ||
    status.value?.platform === "darwin" ||
    /\.(deb|rpm)$/.test(status.value?.asset_name ?? "")
  )
    return translate("面板、后台服务和内嵌 sing-box 随桌面安装包一起更新。");
  return translate("检查并更新所连接服务的版本。");
});
watch(
  busy,
  (value) => {
    window.clearTimeout(delayTimer);
    delayed.value = false;
    if (value)
      delayTimer = window.setTimeout(() => {
        delayed.value = true;
      }, 90000);
  },
  { immediate: true },
);

function formatPublishedAt(value?: string) {
  if (!value) return "--";
  return new Date(value).toLocaleString(displayLocale.value, {
    hourCycle: "h23",
  });
}

async function loadSettings() {
  settingsError.value = "";
  try {
    const settings = await api.getUpdateSettings();
    acceleration.value = settings.acceleration || "";
    customMirror.value = settings.custom_mirror_url || "";
    saved.value = draft.value;
    loaded.value = true;
  } catch (cause: any) {
    settingsError.value = translate("加载更新设置失败: {0}", cause.message);
    emit("notify", settingsError.value, "error");
  }
}

async function saveSettings() {
  if (!loaded.value || saving.value || busy.value) return;
  saving.value = true;
  try {
    await api.setUpdateSettings({
      acceleration: acceleration.value,
      custom_mirror_url: customMirror.value,
    });
    saved.value = draft.value;
    emit("notify", translate("更新代理设置已保存"), "success");
  } catch (cause: any) {
    emit("notify", translate("保存失败: {0}", cause.message), "error");
  } finally {
    saving.value = false;
  }
}

async function checkUpdate() {
  if (checking.value || busy.value || props.disabled) return;
  checking.value = true;
  checkError.value = "";
  try {
    const value = await api.checkAppUpdate();
    if (disposed) return;
    status.value = value;
    checked.value = true;
    if (value.updating) observeInstall(value, isMobileTarget.value);
  } catch (cause: any) {
    if (disposed) return;
    checked.value = true;
    checkError.value = cause.message;
    emit("notify", translate("检查更新失败: {0}", cause.message), "error");
  } finally {
    checking.value = false;
  }
}

function installUpdate() {
  if (
    preferencesBlocked.value ||
    busy.value ||
    props.disabled ||
    checkError.value ||
    !status.value?.update_available ||
    !status.value.can_install
  )
    return;
  confirmOpen.value = false;
  checkError.value = "";
  if (status.value) {
    status.value = {
      ...status.value,
      message: translate("正在准备更新"),
      update_error: undefined,
      install_log: undefined,
    };
  }
  observeInstall(status.value, isMobileTarget.value, true);
}

watch(installSnapshot, (value) => {
  if (!value) return;
  applyInstallStatus(value);
  if (value.update_error && !value.updating) {
    checked.value = false;
    if (status.value) status.value.can_install = false;
    emit("notify", translate("安装更新失败: {0}", value.update_error), "error");
  }
});

function applyInstallStatus(current: AppUpdateInstallStatus) {
  if (status.value) {
    status.value = {
      ...status.value,
      current_version: current.current_version,
      message: current.message,
      updating: current.updating,
      update_error: current.update_error,
      install_log: current.install_log,
    };
    return;
  }
  status.value = {
    ...current,
    latest_version: "",
    update_available: false,
    can_install: false,
    platform: current.platform ?? "",
    architecture: current.architecture ?? "",
  };
}

onMounted(async () => {
  if (!props.compact) void loadSettings();
  if (installing.value && installSnapshot.value) {
    applyInstallStatus(installSnapshot.value);
    return;
  }
  try {
    const value = await api.getAppUpdateInstallStatus();
    if (disposed) return;
    applyInstallStatus(value);
    if (value.updating && status.value) {
      observeInstall(status.value, isMobileTarget.value);
      return;
    }
  } catch {
    // A manual update check will surface API errors.
  }
  if (props.compact && !disposed) await checkUpdate();
});
onUnmounted(() => {
  disposed = true;
  window.clearTimeout(delayTimer);
});
</script>

<template>
  <div :class="compact ? '' : 'grid gap-4 lg:grid-cols-2'">
    <section :class="panel" class="relative overflow-hidden">
      <div
        class="pointer-events-none absolute -right-16 -top-20 h-56 w-56 rounded-full bg-[var(--color-primary-bg)] blur-3xl"
      />
      <div class="relative">
        <div class="flex flex-wrap items-start justify-between gap-4">
          <div class="flex items-center gap-3">
            <div
              class="flex h-11 w-11 items-center justify-center rounded-[var(--radius-lg)] bg-[var(--color-primary-bg)] text-[var(--color-primary)]"
            >
              <Rocket :size="22" />
            </div>
            <div>
              <h2 class="text-base font-semibold">
                {{ translate("Ackwrap 更新") }}
              </h2>
              <p class="mt-1 text-xs text-[var(--text-secondary)]">
                {{ updateSubtitle }}
              </p>
            </div>
          </div>
          <span
            role="status"
            class="rounded-full px-3 py-1 text-xs font-medium"
            :class="{
              'bg-[var(--color-warning-bg)] text-[var(--color-warning)]':
                statusTone === 'warning',
              'bg-[var(--color-error-bg)] text-[var(--color-error)]':
                statusTone === 'error',
              'bg-[var(--bg-sidebar-hover)] text-[var(--text-secondary)]':
                statusTone === 'neutral',
            }"
          >
            {{ statusLabel }}
          </span>
        </div>

        <div class="mt-6 grid gap-3 sm:grid-cols-2">
          <div
            class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-page)] p-4"
          >
            <p class="text-xs text-[var(--text-tertiary)]">
              {{ translate("当前版本") }}
            </p>
            <p class="mt-2 font-mono text-xl font-semibold">
              v{{ status?.current_version || "--" }}
            </p>
            <p class="mt-1 text-xs text-[var(--text-secondary)]">
              {{
                status?.platform && status.architecture
                  ? `${status.platform} / ${status.architecture}`
                  : translate("等待检查")
              }}
            </p>
          </div>
          <div
            class="rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-page)] p-4"
          >
            <p class="text-xs text-[var(--text-tertiary)]">
              {{ translate("最新版本") }}
            </p>
            <p
              class="mt-2 font-mono text-xl font-semibold text-[var(--color-primary)]"
            >
              v{{ status?.latest_version || "--" }}
            </p>
            <p class="mt-1 text-xs text-[var(--text-secondary)]">
              {{ formatPublishedAt(status?.published_at) }}
            </p>
          </div>
        </div>

        <div
          v-if="
            checkError || status?.update_error || delayed || status?.message
          "
          class="mt-4 rounded-[var(--radius-md)] p-3 text-xs"
          :class="
            checkError || status?.update_error
              ? 'bg-[var(--color-error-bg)] text-[var(--color-error)]'
              : 'bg-[var(--color-primary-bg)] text-[var(--color-primary)]'
          "
        >
          {{
            checkError ||
            status?.update_error ||
            (delayed
              ? translate(
                  "安装时间较长，正在等待服务返回结果。确认新版本启动后，页面会自动刷新。",
                )
              : status?.message)
          }}
        </div>

        <div
          v-if="status?.install_log"
          class="mt-4 overflow-hidden rounded-[var(--radius-md)] border border-[var(--border-default)] bg-[var(--bg-page)]"
        >
          <div
            class="border-b border-[var(--border-default)] px-3 py-2 text-xs font-medium text-[var(--text-secondary)]"
          >
            {{ translate("安装日志") }}
          </div>
          <pre
            class="max-h-52 overflow-auto whitespace-pre-wrap break-all p-3 font-mono text-xs leading-5 text-[var(--text-secondary)]"
            >{{ status.install_log }}</pre>
        </div>

        <div class="mt-5 flex flex-wrap items-center gap-2">
          <Button
            :loading="checking"
            :disabled="disabled || busy"
            @click="checkUpdate"
          >
            <template #icon><RefreshCw :size="14" /></template>
            {{ checked ? translate("重新检查") : translate("检查更新") }}
          </Button>
          <Button
            v-if="!checkError && status?.update_available && !status?.updating"
            variant="primary"
            :disabled="
              disabled ||
              checking ||
              busy ||
              !status.can_install ||
              preferencesBlocked
            "
            :loading="installing"
            @click="confirmOpen = true"
          >
            <template #icon><Download :size="14" /></template>
            {{ translate("更新到 v") }}{{ status.latest_version }}
          </Button>
          <a
            v-if="status?.release_url"
            :href="status.release_url"
            target="_blank"
            rel="noreferrer"
            class="focus-ring inline-flex h-8 items-center gap-1.5 rounded-[var(--radius-lg)] px-3 text-xs text-[var(--text-secondary)] hover:bg-[var(--bg-sidebar-hover)]"
          >
            <ExternalLink :size="14" />{{ translate("查看发布说明") }}
          </a>
        </div>
      </div>
    </section>

    <section v-if="!compact" :class="panel" class="flex flex-col">
      <div class="mb-4 flex items-center gap-2">
        <Download :size="18" class="text-[var(--color-primary)]" />
        <h2 class="font-semibold">{{ translate("更新设置") }}</h2>
      </div>
      <div class="flex flex-1 flex-col gap-4">
        <label class="block text-sm">
          {{ translate("下载加速") }}
          <select
            v-model="acceleration"
            :disabled="!loaded || saving || busy"
            :class="input"
          >
            <option value="">{{ translate("不使用镜像") }}</option>
            <option value="ghproxy">https://gh-proxy.com/</option>
            <option value="ghproxy_vip">https://ghproxy.vip/</option>
            <option value="ghfast">https://ghfast.top/</option>
            <option value="custom">{{ translate("自定义镜像") }}</option>
          </select>
        </label>
        <label v-if="acceleration === 'custom'" class="block text-sm">
          {{ translate("自定义镜像 URL") }}
          <input
            v-model="customMirror"
            :disabled="!loaded || saving || busy"
            :class="input"
          />
        </label>
        <div
          class="rounded-[var(--radius-md)] bg-[var(--color-success-bg)] p-3 text-xs text-[var(--color-success)]"
        >
          <div class="flex gap-2">
            <CheckCircle2 :size="15" class="mt-0.5 shrink-0" />
            <span>
              {{
                translate(
                  "版本和校验值来自 GitHub 官方。镜像仅用于下载安装包。内核运行时，官方请求可使用当前代理。",
                )
              }}
            </span>
          </div>
        </div>
        <div
          v-if="settingsError"
          role="alert"
          class="text-sm text-[var(--color-error)]"
        >
          {{ settingsError }}
          <Button size="sm" @click="loadSettings">{{
            translate("重新读取")
          }}</Button>
        </div>
        <p v-if="dirty" class="text-xs">
          {{ translate("请先保存下载设置，再安装更新。") }}
        </p>
        <Button
          class="mt-auto self-start"
          size="sm"
          :disabled="!loaded || saving || busy"
          :loading="saving"
          @click="saveSettings"
        >
          {{ translate("保存更新设置") }}
        </Button>
      </div>
    </section>
  </div>

  <ConfirmDialog
    :open="confirmOpen"
    :title="translate('安装 Ackwrap 更新')"
    :message="
      isMobileTarget
        ? translate(
            '将下载并校验 Ackwrap v{0} 签名安装包，完成后自动调起系统安装器确认更新。',
            status?.latest_version || '',
          )
        : translate(
            '将下载并安装 Ackwrap v{0}。管理服务会短暂重启；如果核心当前正在运行，更新后会尝试恢复。',
            status?.latest_version || '',
          )
    "
    :confirm-text="translate('开始更新')"
    :above-modal="compact"
    @confirm="installUpdate"
    @cancel="confirmOpen = false"
  />
</template>
