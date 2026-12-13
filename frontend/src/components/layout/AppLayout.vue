<script setup lang="ts">
import { translate } from "@/services/i18n";
import {
  computed,
  nextTick,
  onBeforeUnmount,
  onMounted,
  ref,
  watch,
} from "vue";
import {
  Check,
  ChevronDown,
  Clock3,
  Cpu,
  LayoutDashboard,
  ListChecks,
  Menu,
  Moon,
  MoreHorizontal,
  Network,
  Power,
  Settings,
  Sun,
} from "lucide-vue-next";
import { useRoute } from "vue-router";
import Sidebar from "./Sidebar.vue";
import PageSkeleton from "./PageSkeleton.vue";
import ErrorBoundary from "./ErrorBoundary.vue";
import CreamSticker from "@/components/ui/CreamSticker.vue";
import Toast from "@/components/ui/Toast.vue";
import { useRealtimeSocket } from "@/composables/useRealtimeSocket";
import {
  notifyNativeAppReady,
  registerNativeBackHandler,
  syncNativeShellTheme,
  useNativeMobileVpn,
} from "@/services/mobileBridge";
import type { RuntimeResponse, RuntimeStatus } from "@/services/types";

const themes = [
  { id: "dark", label: "夜间", icon: Moon, scheme: "dark", color: "#101113" },
  { id: "light", label: "白天", icon: Sun, scheme: "light", color: "#F7F1E4" },
] as const;
const collapsed = ref(false);
const mobileOpen = ref(false);
let navigationTrigger: HTMLButtonElement | null = null;
const pageScroll = ref<HTMLElement | null>(null);
const savedTheme = localStorage.getItem("ackwrap.theme");
const theme = ref(themes.find((item) => item.id === savedTheme)?.id ?? "dark");
const currentTheme = computed(
  () => themes.find((item) => item.id === theme.value) ?? themes[0],
);
const themePicker = ref<HTMLElement>();
const themeTrigger = ref<HTMLButtonElement>();
const themeOpen = ref(false);

function dismissThemeMenu(event: Event) {
  if (themeOpen.value && !themePicker.value?.contains(event.target as Node)) {
    themeOpen.value = false;
  }
}

function closeThemeMenu() {
  themeOpen.value = false;
  themeTrigger.value?.focus({ preventScroll: true });
}

const route = useRoute();
const pageTitle = computed(() => translate(String(route.meta.title ?? "")));
const activePath = computed(() =>
  route.path === "/control" ? "/" : route.path,
);
const mobileTabs = [
  { label: translate("控制面板"), icon: LayoutDashboard, path: "/" },
  { label: translate("节点"), icon: Network, path: "/nodes" },
  { label: translate("规则"), icon: ListChecks, path: "/rules" },
  { label: translate("设置"), icon: Settings, path: "/settings" },
] as const;
const moreTabActive = computed(
  () => !mobileTabs.some((tab) => tab.path === activePath.value),
);
const reconcileError = ref("");
const nativeVpn = useNativeMobileVpn((message) => {
  reconcileError.value = message;
});
if (nativeVpn.isNative) {
  document.documentElement.classList.add("aw-native-mobile");
}
let unregisterNativeBack: (() => void) | null = null;
const uptimeSeconds = ref<number | null>(null);
const uptimeSyncedAt = ref(0);
const coreUptimeSeconds = ref<number | null>(null);
const coreUptimeSyncedAt = ref(0);
const coreStatus = ref<RuntimeStatus | null>(null);
const now = ref(performance.now());
let clockTimer: ReturnType<typeof setInterval> | undefined;
const wideViewport = window.matchMedia("(min-width: 1024px)");

function openNavigation(event: MouseEvent) {
  navigationTrigger = event.currentTarget as HTMLButtonElement;
  mobileOpen.value = true;
}

function closeNavigation() {
  mobileOpen.value = false;
}

watch(
  () => route.path,
  () => {
    closeNavigation();
    pageScroll.value?.scrollTo(0, 0);
  },
);
watch(
  mobileOpen,
  (open) => {
    if (open) document.getElementById("close-workspace-navigation")?.focus();
    else navigationTrigger?.focus();
  },
  { flush: "post" },
);

function formatDuration(baseSeconds: number | null, syncedAt: number) {
  if (baseSeconds === null) return "--:--:--";
  const seconds = Math.max(
    0,
    baseSeconds + Math.floor((now.value - syncedAt) / 1000),
  );
  const days = Math.floor(seconds / 86400);
  const hours = Math.floor((seconds % 86400) / 3600);
  const minutes = Math.floor((seconds % 3600) / 60);
  const remainder = seconds % 60;
  const clock = [hours, minutes, remainder]
    .map((value) => String(value).padStart(2, "0"))
    .join(":");
  return days > 0 ? translate("{0}天 {1}", days, clock) : clock;
}

const runtimeDuration = computed(() =>
  formatDuration(uptimeSeconds.value, uptimeSyncedAt.value),
);
const coreRuntimeDuration = computed(() =>
  coreStatus.value && coreStatus.value !== "running"
    ? translate("未运行")
    : formatDuration(coreUptimeSeconds.value, coreUptimeSyncedAt.value),
);

watch(
  currentTheme,
  (value) => {
    document.documentElement.dataset.theme = value.id;
    localStorage.setItem("ackwrap.theme", value.id);
    const meta = document.querySelector<HTMLMetaElement>(
      'meta[name="theme-color"]',
    );
    if (meta) meta.content = value.color;
    syncNativeShellTheme(value.scheme);
  },
  { immediate: true },
);
const { connected } = useRealtimeSocket((event) => {
  if (event.type === "runtime.status") {
    const data = event.data as RuntimeResponse;
    coreStatus.value = data.status;
    if (typeof data.uptime_seconds === "number") {
      now.value = performance.now();
      uptimeSeconds.value = data.uptime_seconds;
      uptimeSyncedAt.value = now.value;
    }
    if (typeof data.core_uptime_seconds === "number") {
      now.value = performance.now();
      coreUptimeSeconds.value = data.core_uptime_seconds;
      coreUptimeSyncedAt.value = now.value;
    } else if (data.status !== "running") {
      coreUptimeSeconds.value = null;
    }
    return;
  }
  if (event.type !== "config.reconcile") return;
  const data = event.data as { status?: string; error?: string };
  if (data.status === "failed")
    reconcileError.value = data.error || translate("配置自动应用失败");
});

onMounted(() => {
  document.addEventListener("pointerdown", dismissThemeMenu);
  document.addEventListener("focusin", dismissThemeMenu);
  wideViewport.addEventListener("change", closeNavigation);
  clockTimer = setInterval(() => {
    now.value = performance.now();
  }, 1000);
  unregisterNativeBack = registerNativeBackHandler(() => {
    if (themeOpen.value) {
      closeThemeMenu();
      return true;
    }
    if (mobileOpen.value) {
      closeNavigation();
      return true;
    }
    const modalSelector =
      'dialog[open], [role="alertdialog"][aria-modal="true"], [role="dialog"][aria-modal="true"]';
    const focused =
      document.activeElement instanceof Element ? document.activeElement : null;
    // showModal() puts the dialog above ordinary overlays even if a disabled
    // submit button just lost focus and the overlay is later in DOM order.
    const nativeDialogs =
      document.querySelectorAll<HTMLDialogElement>("dialog[open]");
    const topmost =
      focused?.closest<HTMLDialogElement>("dialog[open]") ??
      Array.from(nativeDialogs).pop() ??
      focused?.closest<HTMLElement>(modalSelector) ??
      Array.from(document.querySelectorAll<HTMLElement>(modalSelector)).pop();
    if (!topmost) return false;
    if (topmost instanceof HTMLDialogElement) {
      // Synthetic Escape cannot trigger the browser's native dialog action.
      if (typeof topmost.requestClose === "function") topmost.requestClose();
      else if (topmost.dispatchEvent(new Event("cancel", { cancelable: true })))
        topmost.close();
      return true;
    }
    topmost.dispatchEvent(
      new KeyboardEvent("keydown", {
        key: "Escape",
        bubbles: true,
        cancelable: true,
      }),
    );
    return true;
  });
  void nextTick(() => {
    window.setTimeout(() => notifyNativeAppReady(), 0);
  });
});

onBeforeUnmount(() => {
  document.removeEventListener("pointerdown", dismissThemeMenu);
  document.removeEventListener("focusin", dismissThemeMenu);
  wideViewport.removeEventListener("change", closeNavigation);
  if (clockTimer) clearInterval(clockTimer);
  unregisterNativeBack?.();
  unregisterNativeBack = null;
});
</script>
<template>
  <div
    class="aw-app flex h-dvh bg-[var(--bg-base)] text-[var(--text-primary)]"
    @keydown.esc="closeNavigation"
  >
    <Toast
      :message="reconcileError"
      type="error"
      @dismiss="reconcileError = ''"
    />
    <div
      v-if="mobileOpen"
      class="fixed inset-0 z-40 bg-[var(--bg-overlay)] backdrop-blur-sm lg:hidden"
      aria-hidden="true"
      @click="closeNavigation"
    />
    <Sidebar
      :collapsed="collapsed"
      :mobile-open="mobileOpen"
      @toggle="collapsed = !collapsed"
      @close="closeNavigation"
    />
    <main
      id="main-content"
      class="flex min-w-0 flex-1 flex-col overflow-hidden"
      :inert="mobileOpen"
    >
      <header
        class="aw-topbar flex h-[62px] shrink-0 items-center justify-between border-b border-[var(--border-light)] bg-[var(--header-bg)] px-5 backdrop-blur-xl"
      >
        <button
          type="button"
          class="focus-ring flex h-10 w-10 shrink-0 items-center justify-center rounded-full border border-[var(--border-default)] bg-[var(--button-secondary-bg)] lg:hidden"
          :aria-label="translate('打开导航')"
          aria-controls="workspace-navigation"
          :aria-expanded="mobileOpen"
          @click="openNavigation"
        >
          <Menu :size="18" aria-hidden="true" />
        </button>
        <div class="aw-cream-heading" aria-hidden="true">{{ pageTitle }}</div>
        <div class="aw-cream-banner" aria-hidden="true">
          <CreamSticker kind="sky" class="aw-cream-banner-sky" />
          <CreamSticker kind="sleeping-cat" class="aw-cream-banner-cat" />
        </div>
        <div
          class="aw-header-info ml-auto flex items-center gap-2 text-sm sm:gap-3"
        >
          <div
            class="aw-header-pill hidden h-9 items-center gap-2 rounded-full border border-[var(--border-default)] bg-[var(--button-secondary-bg)] px-3 sm:inline-flex"
            :title="translate('AckWrap 后端运行时间')"
          >
            <Clock3 :size="15" class="text-[var(--text-secondary)]" />
            <span
              class="hidden text-xs text-[var(--text-secondary)] md:inline"
              >{{ translate("运行时间") }}</span
            >
            <span class="font-mono text-xs tabular-nums">{{
              runtimeDuration
            }}</span>
          </div>
          <div
            class="aw-header-pill hidden h-9 items-center gap-2 rounded-full border border-[var(--border-default)] bg-[var(--button-secondary-bg)] px-3 sm:inline-flex"
            :title="translate('sing-box 核心运行时间')"
          >
            <Cpu :size="15" class="text-[var(--text-secondary)]" />
            <span
              class="hidden text-xs text-[var(--text-secondary)] lg:inline"
              >{{ translate("核心运行时间") }}</span
            >
            <span class="font-mono text-xs tabular-nums">{{
              coreRuntimeDuration
            }}</span>
          </div>
          <div
            ref="themePicker"
            class="shrink-0"
            @keydown.esc="themeOpen && closeThemeMenu()"
          >
            <button
              ref="themeTrigger"
              type="button"
              class="aw-theme-picker inline-flex h-9 cursor-pointer items-center gap-1 align-middle text-xs outline-none hover:text-[var(--color-primary)] focus-visible:text-[var(--color-primary)] aria-expanded:text-[var(--color-primary)]"
              :aria-label="
                translate('主题') + ' · ' + translate(currentTheme.label)
              "
              :aria-expanded="themeOpen"
              aria-controls="theme-options"
              @click="themeOpen = !themeOpen"
            >
              <component
                :is="currentTheme.icon"
                :size="15"
                aria-hidden="true"
              />
              <span class="hidden max-w-24 truncate lg:inline">{{
                translate(currentTheme.label)
              }}</span>
              <ChevronDown
                :size="12"
                :class="{ 'rotate-180': themeOpen }"
                aria-hidden="true"
              />
            </button>
            <div
              v-if="themeOpen"
              id="theme-options"
              role="group"
              :aria-label="translate('主题')"
              class="absolute right-0 top-full z-20 mt-2 flex max-h-[60dvh] w-36 flex-col gap-1 overflow-y-auto rounded-[var(--radius-lg)] bg-[var(--bg-elevated)] p-1.5 shadow-[var(--shadow-card)]"
            >
              <button
                v-for="item in themes"
                :key="item.id"
                type="button"
                class="flex min-h-11 cursor-pointer items-center gap-2.5 rounded-[var(--radius-md)] px-3 text-sm lg:min-h-9"
                :class="
                  theme === item.id
                    ? 'bg-[var(--color-primary-bg)] text-[var(--color-primary)]'
                    : 'text-[var(--text-primary)] hover:bg-[var(--bg-hover)]'
                "
                :aria-pressed="theme === item.id"
                @click="
                  theme = item.id;
                  closeThemeMenu();
                "
              >
                <component :is="item.icon" :size="16" aria-hidden="true" />
                {{ translate(item.label) }}
                <Check
                  v-if="theme === item.id"
                  class="ml-auto"
                  :size="16"
                  aria-hidden="true"
                />
              </button>
            </div>
          </div>
          <div id="control-header-actions" class="aw-header-actions" />
          <button
            v-if="nativeVpn.isNative"
            type="button"
            class="aw-header-connection aw-mobile-vpn-toggle focus-ring inline-flex items-center gap-1.5"
            :data-connected="nativeVpn.state.connected"
            :data-connecting="nativeVpn.state.connecting"
            :disabled="!nativeVpn.state.ready || nativeVpn.state.connecting"
            :aria-pressed="nativeVpn.state.connected"
            :title="
              nativeVpn.state.connected
                ? translate('点击断开 VPN')
                : translate('点击连接 VPN')
            "
            @click="nativeVpn.toggle()"
          >
            <span
              v-if="nativeVpn.state.connected || nativeVpn.state.connecting"
              class="h-2 w-2 rounded-full"
              :class="
                nativeVpn.state.connected
                  ? 'bg-emerald-400 animate-status-pulse'
                  : 'bg-amber-400 animate-pulse'
              "
            />
            <Power v-else :size="13" aria-hidden="true" />
            {{
              nativeVpn.state.connecting
                ? translate("连接中")
                : nativeVpn.state.connected
                  ? translate("VPN 已连接")
                  : translate("连接 VPN")
            }}
          </button>
          <span
            v-else
            class="aw-header-connection inline-flex items-center gap-2"
            :data-connected="connected"
            ><span
              class="h-2 w-2 rounded-full"
              :class="
                connected
                  ? 'bg-emerald-400 animate-status-pulse'
                  : 'bg-gray-500'
              "
            />{{ connected ? translate("已连接") : translate("连接中") }}</span
          >
        </div>
      </header>
      <div ref="pageScroll" class="min-h-0 flex-1 overflow-auto">
        <div
          class="aw-page-content min-h-full px-4 py-5 sm:px-6 lg:h-full lg:px-7"
        >
          <RouterView v-slot="{ Component }"
            ><ErrorBoundary
              ><Suspense
                ><component :is="Component" /><template #fallback
                  ><PageSkeleton /></template></Suspense></ErrorBoundary
          ></RouterView>
        </div>
      </div>
      <nav
        class="aw-mobile-tabbar grid shrink-0 grid-cols-5 gap-1 lg:hidden"
        :aria-label="translate('主导航')"
      >
        <RouterLink
          v-for="tab in mobileTabs"
          :key="tab.path"
          :to="tab.path"
          class="aw-mobile-tab focus-ring flex min-h-12 flex-col items-center justify-center gap-0.5 rounded-[var(--radius-lg)] px-1 py-1 text-[11px] leading-tight"
          :data-active="activePath === tab.path"
          :aria-current="activePath === tab.path ? 'page' : undefined"
        >
          <component :is="tab.icon" :size="18" aria-hidden="true" />
          <span class="max-w-full truncate">{{ tab.label }}</span>
        </RouterLink>
        <button
          type="button"
          class="aw-mobile-tab focus-ring flex min-h-12 flex-col items-center justify-center gap-0.5 rounded-[var(--radius-lg)] px-1 py-1 text-[11px] leading-tight"
          :data-active="mobileOpen || moreTabActive"
          aria-controls="workspace-navigation"
          :aria-expanded="mobileOpen"
          @click="openNavigation"
        >
          <MoreHorizontal :size="18" aria-hidden="true" />
          <span class="max-w-full truncate">{{ translate("更多") }}</span>
        </button>
      </nav>
    </main>
  </div>
</template>
