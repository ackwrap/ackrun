<script setup lang="ts">
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { translate } from "@/services/i18n";
import { computed, onMounted, ref, watch } from "vue";
import { useRoute } from "vue-router";
import { api } from "@/services/api";
import Button from "@/components/ui/Button.vue";
import PageHeader from "@/components/layout/PageHeader.vue";
import Toast from "@/components/ui/Toast.vue";
import LanguageSettingsPanel from "./settings/LanguageSettingsPanel.vue";
import ConnectivityResourcesPanel from "./settings/ConnectivityResourcesPanel.vue";
import GeoIPProvidersPanel from "./settings/GeoIPProvidersPanel.vue";
import CoreAndGeoSettingsPanel from "./settings/CoreAndGeoSettingsPanel.vue";
import OpenWrtNetworkPanel from "./settings/OpenWrtNetworkPanel.vue";
import TrafficBypassPanel from "./settings/TrafficBypassPanel.vue";
import AppUpdatePanel from "./settings/AppUpdatePanel.vue";
import ExperimentalSettingsPanel from "./settings/ExperimentalSettingsPanel.vue";
import MCPPanel from "./settings/MCPPanel.vue";
import {
  Clock3,
  FlaskConical,
  Plug,
  RefreshCw,
  Settings,
  ShieldCheck,
  ShieldOff,
} from "lucide-vue-next";
const settingsLinks = [
  { id: "general", label: translate("常规设置"), icon: Settings },
  { id: "network", label: translate("网络与防火墙"), icon: ShieldCheck },
  { id: "bypass", label: translate("流量排除"), icon: ShieldOff },
  { id: "experimental", label: translate("实验性功能"), icon: FlaskConical },
  { id: "update", label: translate("检查更新"), icon: RefreshCw },
  { id: "mcp", label: "MCP", icon: Plug },
] as const;
const message = ref(""),
  messageType = ref<"success" | "error" | "info">("success");
const route = useRoute();
const settingsNav = ref<HTMLElement | null>(null);
const activeTab = computed(
  () =>
    settingsLinks.find(({ id }) => route.hash === `#${id}`)?.id ?? "general",
);
watch(
  [settingsNav, activeTab],
  ([nav]) => {
    if (!nav || nav.scrollWidth <= nav.clientWidth) return;
    nav.querySelector('[aria-current="location"]')?.scrollIntoView({
      block: "nearest",
      inline: "nearest",
    });
  },
  { flush: "post" },
);
const ntpReady = ref(false),
  ntpSaving = ref(false),
  ntpError = ref(""),
  ntpEnabled = ref(true),
  ntpServer = ref("time.apple.com"),
  ntpServerPort = ref(123),
  ntpInterval = ref("30m"),
  ntpDetour = ref("direct");
function notify(v: string, t: "success" | "error" | "info" = "success") {
  message.value = v;
  messageType.value = t;
}
onMounted(loadNTP);
function loadNTP() {
  ntpError.value = "";
  void api
    .getNTPSettings()
    .then((d) => {
      ntpEnabled.value = d.enabled !== false;
      ntpServer.value = d.server || "time.apple.com";
      ntpServerPort.value = d.server_port || 123;
      ntpInterval.value = d.interval || "30m";
      ntpDetour.value = d.detour || "direct";
      ntpReady.value = true;
    })
    .catch((e) => {
      ntpError.value = translate("加载失败: {0}", e.message);
    });
}
async function saveNTP() {
  if (!ntpReady.value || ntpSaving.value) return;
  ntpSaving.value = true;
  try {
    await api.setNTPSettings({
      enabled: ntpEnabled.value,
      server: ntpServer.value,
      server_port: ntpServerPort.value,
      interval: ntpInterval.value,
      detour: ntpDetour.value,
    });
    notify(translate("NTP 设置已保存，将自动应用"));
  } catch (e: any) {
    notify(translate("保存失败: {0}", e.message), "error");
  } finally {
    ntpSaving.value = false;
  }
}
const input =
    "aw-input w-full outline-none focus:border-[var(--color-primary)]",
  panel =
    "rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]";
</script>
<template>
  <Toast :message="message" :type="messageType" @dismiss="message = ''" />
  <div class="space-y-4">
    <PageHeader :title="translate('设置')" />
    <nav
      ref="settingsNav"
      class="aw-settings-tabs aw-scroll-rail -mx-1 flex flex-nowrap gap-1.5 overflow-x-auto px-1 pb-2 sm:mx-0 sm:flex-wrap sm:overflow-visible sm:px-0"
      :aria-label="translate('设置分类')"
    >
      <RouterLink
        v-for="link in settingsLinks"
        :key="link.id"
        :to="`/settings#${link.id}`"
        custom
        v-slot="{ href, navigate }"
      >
        <a
          :href="href"
          :aria-current="activeTab === link.id ? 'location' : undefined"
          class="aw-settings-link focus-ring flex shrink-0 items-center gap-2 whitespace-nowrap rounded-full border border-transparent px-4 py-2.5 text-sm font-medium text-[var(--text-secondary)] hover:bg-[var(--bg-sidebar-hover)]"
          @click="navigate"
        >
          <component :is="link.icon" :size="16" aria-hidden="true" />
          {{ link.label }}
        </a>
      </RouterLink>
      <GlassSelection :active="activeTab" />
    </nav>

    <div
      v-if="activeTab === 'general'"
      class="grid grid-cols-1 items-stretch gap-4 lg:grid-cols-2"
    >
      <LanguageSettingsPanel class="lg:col-span-2" />

      <ConnectivityResourcesPanel @notify="notify" />

      <GeoIPProvidersPanel @notify="notify" />

      <section :class="panel" class="flex h-full flex-col">
        <div class="mb-4 flex items-center justify-between gap-3">
          <div class="flex items-center gap-2">
            <Clock3 :size="18" class="text-[var(--color-primary)]" />
            <h2 class="font-semibold">
              {{ translate("NTP 时间同步") }}
              <span class="text-xs text-[var(--color-primary)]">sing-box</span>
            </h2>
          </div>
          <label class="flex shrink-0 items-center gap-2 text-xs">
            {{ translate("启用") }}
            <input
              v-model="ntpEnabled"
              type="checkbox"
              :disabled="!ntpReady || ntpSaving"
            />
          </label>
        </div>
        <div class="flex flex-1 flex-col gap-4">
          <p class="text-xs text-[var(--text-secondary)]">
            {{
              translate(
                "保持 sing-box 内部时间准确，Reality、VLESS-XTLS 和 TLS 校验场景建议开启。",
              )
            }}
          </p>
          <div
            v-if="ntpError"
            role="alert"
            class="text-sm text-[var(--color-error)]"
          >
            {{ ntpError }}
            <Button size="sm" @click="loadNTP">{{
              translate("重新读取")
            }}</Button>
          </div>
          <fieldset
            v-if="ntpReady && ntpEnabled"
            :disabled="ntpSaving"
            class="grid gap-3 sm:grid-cols-2"
          >
            <label class="text-xs"
              >{{ translate("NTP 服务器")
              }}<input v-model="ntpServer" :class="input" /></label
            ><label class="text-xs"
              >{{ translate("端口")
              }}<input
                v-model.number="ntpServerPort"
                type="number"
                :class="input" /></label
            ><label class="text-xs"
              >{{ translate("同步间隔")
              }}<input v-model="ntpInterval" :class="input" /></label
            ><label class="text-xs"
              >{{ translate("出站策略")
              }}<select v-model="ntpDetour" :class="input">
                <option value="direct">{{ translate("direct - 直连") }}</option>
                <option value="proxy">{{ translate("proxy - 代理") }}</option>
              </select></label
            >
          </fieldset>
          <div
            v-if="ntpReady && ntpEnabled"
            class="rounded-[var(--radius-md)] bg-[var(--color-primary-bg)] p-2 text-xs text-[var(--color-primary)]"
          >
            {{ translate("默认每 30 分钟同步一次；支持 30m、1h。") }}
          </div>
          <Button
            class="mt-auto self-start"
            size="sm"
            :disabled="!ntpReady || ntpSaving"
            :loading="ntpSaving"
            @click="saveNTP"
            >{{ translate("保存 NTP 设置") }}</Button
          >
        </div>
      </section>

      <CoreAndGeoSettingsPanel @notify="notify" />
    </div>

    <OpenWrtNetworkPanel v-else-if="activeTab === 'network'" @notify="notify" />

    <TrafficBypassPanel v-else-if="activeTab === 'bypass'" @notify="notify" />

    <ExperimentalSettingsPanel
      v-else-if="activeTab === 'experimental'"
      @notify="notify"
    />

    <MCPPanel v-else-if="activeTab === 'mcp'" @notify="notify" />
    <AppUpdatePanel v-else @notify="notify" />
  </div>
</template>
