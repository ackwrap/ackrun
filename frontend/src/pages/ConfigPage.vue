<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onMounted, ref } from "vue";
import {
  CheckCircle2,
  ChevronDown,
  Play,
  Save,
  XCircle,
} from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import JsonPreview from "@/components/JsonPreview.vue";
import Button from "@/components/ui/Button.vue";
import Modal from "@/components/ui/Modal.vue";
import Toast from "@/components/ui/Toast.vue";
import { api } from "@/services/api";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import { writeClipboardText } from "@/utils/clipboard";
import type { ConfigGenerateRequest } from "@/services/types";
const isNativeMobile = hasNativeMobileShell();
const request = ref<ConfigGenerateRequest | null>(null);
const generated = ref<any>(null),
  activeConfigName = ref(""),
  generating = ref(false),
  applying = ref(false),
  applyDialog = ref(false),
  applyFileName = ref("config.json"),
  showFullPreview = ref(false),
  expandedModules = ref<Record<string, boolean>>({}),
  message = ref(""),
  messageType = ref<"success" | "error">("error");
const config = computed(() => generated.value?.config);
const moduleItems = computed(() => {
  const c = config.value,
    r = c?.route || {};
  return [
    {
      key: "log",
      name: translate("日志"),
      count: c?.log ? 1 : 0,
      detail: c?.log?.level ? `level=${c.log.level}` : translate("未生成"),
      data: c?.log,
      accent: "border-blue-400/50 bg-blue-500/5",
      badge: "bg-blue-500/10 text-blue-300",
    },
    {
      key: "inbounds",
      name: translate("入站"),
      count: c?.inbounds?.length || 0,
      detail: translate("来自运行模式与本地监听设置"),
      data: c?.inbounds,
      accent: "border-cyan-400/50 bg-cyan-500/5",
      badge: "bg-cyan-500/10 text-cyan-300",
    },
    {
      key: "outbounds",
      name: translate("出站/策略组"),
      count: c?.outbounds?.length || 0,
      detail: translate("来自节点、节点组、策略组"),
      data: c?.outbounds,
      accent: "border-emerald-400/50 bg-emerald-500/5",
      badge: "bg-emerald-500/10 text-emerald-300",
    },
    {
      key: "endpoints",
      name: translate("端点"),
      count: c?.endpoints?.length || 0,
      detail: translate("WireGuard 等 endpoint 类型节点"),
      data: c?.endpoints,
      accent: "border-teal-400/50 bg-teal-500/5",
      badge: "bg-teal-500/10 text-teal-300",
    },
    {
      key: "route.rules",
      name: translate("路由规则"),
      count: r.rules?.length || 0,
      detail: translate("来自规则管理和策略组绑定"),
      data: r.rules,
      accent: "border-amber-400/50 bg-amber-500/5",
      badge: "bg-amber-500/10 text-amber-300",
    },
    {
      key: "route.rule_set",
      name: translate("规则集"),
      count: r.rule_set?.length || 0,
      detail: translate("来自 Geo/规则订阅自动生成"),
      data: r.rule_set,
      accent: "border-orange-400/50 bg-orange-500/5",
      badge: "bg-orange-500/10 text-orange-300",
    },
    {
      key: "dns",
      name: "DNS",
      count: c?.dns?.servers?.length || 0,
      detail: c?.dns
        ? translate("{0} 条 DNS 规则", c.dns.rules?.length || 0)
        : translate("未启用"),
      data: c?.dns,
      accent: "border-violet-400/50 bg-violet-500/5",
      badge: "bg-violet-500/10 text-violet-300",
    },
    {
      key: "ntp",
      name: "NTP",
      count: c?.ntp ? 1 : 0,
      detail: c?.ntp?.server || translate("未启用"),
      data: c?.ntp,
      accent: "border-pink-400/50 bg-pink-500/5",
      badge: "bg-pink-500/10 text-pink-300",
    },
    {
      key: "experimental",
      name: translate("实验功能"),
      count: c?.experimental ? Object.keys(c.experimental).length : 0,
      detail: "Clash API / Cache File",
      data: c?.experimental,
      accent: "border-slate-400/50 bg-slate-500/5",
      badge: "bg-slate-500/10 text-slate-300",
    },
  ];
});
function showMessage(v: string, t: "success" | "error" = "error") {
  message.value = v;
  messageType.value = t;
}
async function loadActiveConfigName() {
  try {
    const status = await api.getConfigStatus(false);
    activeConfigName.value = status.file_name || "";
  } catch (e: any) {
    showMessage(translate("读取当前配置文件名失败: {0}", e.message));
  }
}

async function generate() {
  const currentRequest = request.value;
  if (!currentRequest) return showMessage(translate("配置生成参数尚未加载"));
  try {
    generating.value = true;
    const result = await api.generateConfig(currentRequest);
    generated.value = result;
    showMessage(
      result.valid
        ? translate("完整配置已生成并校验通过")
        : translate("配置校验失败: {0}", result.error),
      result.valid ? "success" : "error",
    );
  } catch (e: any) {
    showMessage(translate("生成失败: {0}", e.message));
  } finally {
    generating.value = false;
  }
}
function openApplyDialog() {
  applyFileName.value = activeConfigName.value || "config.json";
  applyDialog.value = true;
}
async function apply() {
  if (applying.value) return;
  if (!generated.value?.valid)
    return showMessage(translate("请先生成并校验通过配置"));
  if (!applyFileName.value.trim())
    return showMessage(translate("请输入配置文件名"));
  try {
    applying.value = true;
    await api.applyConfig({
      file_name: applyFileName.value.trim(),
    });
    applyDialog.value = false;
    await loadActiveConfigName();
    showMessage(
      translate("配置已保存，请到控制面板点击「重载配置」应用"),
      "success",
    );
  } catch (e: any) {
    showMessage(translate("保存失败: {0}", e.message));
  } finally {
    applying.value = false;
  }
}
function toggleRow(index: number) {
  const row = moduleItems.value.slice(
      Math.floor(index / 2) * 2,
      Math.floor(index / 2) * 2 + 2,
    ),
    next = !row.every((i) => expandedModules.value[i.key]);
  row.forEach((i) => (expandedModules.value[i.key] = next));
}
async function copy(value: any, label: string) {
  try {
    await writeClipboardText(JSON.stringify(value, null, 2));
    showMessage(translate("{0} 已复制", label), "success");
  } catch (e: any) {
    showMessage(translate("复制失败: {0}", e.message || "浏览器不支持剪贴板"));
  }
}
onMounted(async () => {
  const [requestResult] = await Promise.allSettled([
    api.getConfigGenerateRequest(),
    loadActiveConfigName(),
  ]);
  if (requestResult.status === "rejected") {
    showMessage(
      translate(
        "加载配置生成参数失败: {0}",
        requestResult.reason?.message || "请求失败",
      ),
    );
    return;
  }
  request.value = requestResult.value;
  await generate();
});
</script>
<template>
  <div class="space-y-4">
    <PageHeader :title="translate('配置生成')">
      <template #actions>
        <Button
          variant="primary"
          size="lg"
          :loading="generating"
          :disabled="!request"
          @click="generate"
        >
          <Play :size="15" />{{ translate("生成完整配置") }}
        </Button>
        <Button
          variant="primary"
          size="lg"
          :disabled="!generated?.valid || applying"
          @click="openApplyDialog"
        >
          <Save :size="15" />{{ translate("保存当前生成结果") }}
        </Button>
      </template>
    </PageHeader>
    <Toast :message="message" :type="messageType" @dismiss="message = ''" />
    <section
      class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5"
    >
      <h3 class="text-sm font-semibold">{{ translate("生成参数") }}</h3>
      <p class="mt-1 text-xs text-[var(--text-tertiary)]">
        {{ translate("生成时由内嵌核心校验候选配置，不会修改活动配置。") }}
      </p>
      <div v-if="request" class="mt-4 grid gap-3 sm:grid-cols-2">
        <label
          ><span class="text-xs">{{ translate("默认出站") }}</span
          ><select
            v-model="request.default_outbound"
            class="aw-input mt-1 w-full"
          >
            <option value="proxy">{{ translate("proxy（策略）") }}</option>
            <option value="direct">{{ translate("direct（直连）") }}</option>
          </select></label
        ><label
          ><span class="text-xs">{{ translate("日志级别") }}</span
          ><select v-model="request.log_level" class="aw-input mt-1 w-full">
            <option
              v-for="l in [
                'trace',
                'debug',
                'info',
                'warn',
                'error',
                'fatal',
                'panic',
              ]"
              :key="l"
            >
              {{ l }}
            </option>
          </select></label
        ><label
          ><span class="text-xs">{{ translate("Mixed 监听地址") }}</span
          ><input
            v-model="request.inbound_listen"
            class="aw-input mt-1 w-full" /></label
        ><label
          ><span class="text-xs">{{ translate("Mixed 监听端口") }}</span
          ><input
            v-model.number="request.inbound_port"
            type="number"
            class="aw-input mt-1 w-full" /></label
        ><label
          ><span class="text-xs">{{ translate("TUN IPv4 地址") }}</span
          ><input
            v-model="request.tun_ipv4_address"
            class="aw-input mt-1 w-full"
            placeholder="172.31.255.1/30"
          /><small class="mt-1 block text-[var(--text-tertiary)]">{{
            translate("使用 CIDR，需避开 LAN、Docker 和 VPN 已占用网段。")
          }}</small></label
        ><label
          ><span class="text-xs">{{ translate("TUN IPv6 地址") }}</span
          ><input
            v-model="request.tun_ipv6_address"
            class="aw-input mt-1 w-full"
            placeholder="fdfe:dcba:9875::1/126"
          /><small class="mt-1 block text-[var(--text-tertiary)]">{{
            translate("使用 IPv6 CIDR；修改后需重新生成、保存并重载配置。")
          }}</small></label
        >
      </div>
      <p v-else class="mt-4 text-xs text-[var(--text-tertiary)]">
        {{ translate("正在从后端加载配置生成参数...") }}
      </p>
    </section>
    <section
      class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)]"
    >
      <div
        class="flex justify-between border-b px-5 py-4"
        :class="
          isNativeMobile
            ? 'flex-col gap-3 md:flex-row md:items-center'
            : 'items-center'
        "
      >
        <div>
          <h3 class="text-sm font-semibold">
            {{ translate("模块化配置预览") }}
          </h3>
          <p class="mt-1 text-xs text-[var(--text-tertiary)]">
            {{
              translate(
                "每块对应最终 sing-box JSON 的一个顶层字段；生成结果会写入临时文件，由内嵌核心校验。",
              )
            }}
          </p>
        </div>
        <div
          v-if="generated"
          class="flex gap-2"
          :class="
            isNativeMobile &&
            'flex-wrap items-center justify-between text-sm whitespace-nowrap md:shrink-0'
          "
        >
          <span
            :class="generated.valid ? 'text-emerald-300' : 'text-red-300'"
            class="inline-flex items-center gap-1"
          >
            <CheckCircle2 v-if="generated.valid" :size="14" />
            <XCircle v-else :size="14" />{{
              generated.valid ? translate("校验通过") : translate("校验失败")
            }} </span
          ><button
            v-if="generated.valid"
            :class="
              isNativeMobile
                ? 'aw-action-button aw-action-neutral'
                : 'rounded border px-3 text-xs'
            "
            @click="showFullPreview = true"
          >
            {{ translate("预览最终配置文件") }}
          </button>
        </div>
      </div>
      <div class="p-5">
        <div
          v-if="generated?.error"
          class="mb-4 rounded bg-red-500/10 p-3 text-red-300"
        >
          {{ generated.error }}
        </div>
        <div v-if="config" class="grid gap-4 xl:grid-cols-2">
          <div
            v-for="(item, index) in moduleItems"
            :key="item.key"
            class="overflow-hidden rounded-[var(--radius-xl)] border p-4"
            :class="item.accent"
          >
            <button
              class="flex w-full items-start justify-between gap-3 text-left"
              @click="toggleRow(index)"
            >
              <span
                ><b>{{ item.name }}</b
                ><small class="mt-1 block text-[var(--text-tertiary)]">{{
                  item.detail
                }}</small></span
              ><span class="flex shrink-0 items-center gap-2"
                ><button
                  v-if="expandedModules[item.key]"
                  @click.stop="
                    copy({ [item.key]: item.data ?? null }, item.key)
                  "
                >
                  {{ translate("复制") }}</button
                ><span
                  class="inline-flex h-6 min-w-6 items-center justify-center rounded-full px-1.5 text-xs leading-none tabular-nums"
                  :class="item.badge"
                  >{{ item.count }}</span
                >
                <ChevronDown
                  :size="16"
                  :class="{ 'rotate-180': expandedModules[item.key] }"
                />
              </span>
            </button>
            <JsonPreview
              v-if="expandedModules[item.key]"
              class="mt-3"
              :data="{ [item.key]: item.data ?? null }"
              max-height="320px"
            />
          </div>
        </div>
        <div v-else class="flex h-64 items-center justify-center">
          {{ generating ? translate("生成中...") : translate("暂无配置预览") }}
        </div>
      </div>
    </section>
    <Modal
      :open="applyDialog"
      :title="translate('保存为活动配置')"
      size="sm"
      :closable="!applying"
      @close="applyDialog = false"
    >
      <label class="text-sm">
        {{ translate("配置文件名") }}
        <input
          v-model.trim="applyFileName"
          class="aw-input mt-1 w-full"
          maxlength="128"
          :placeholder="translate('例如：home.json')"
          autofocus
          @keyup.enter="apply"
        />
      </label>
      <p class="mt-3 text-xs leading-5 text-[var(--text-tertiary)]">
        {{
          translate(
            "未填写扩展名时自动补充 .json。保存不会更改已应用的配置。请在控制面板点击「重载配置」；若核心已停止，配置将在下次启动时生效。",
          )
        }}
      </p>
      <template #footer>
        <Button :disabled="applying" @click="applyDialog = false">{{
          translate("取消")
        }}</Button>
        <Button variant="primary" :loading="applying" @click="apply">{{
          translate("保存")
        }}</Button>
      </template>
    </Modal>
    <div
      v-if="showFullPreview && config"
      class="aw-modal-backdrop"
      @click="showFullPreview = false"
    >
      <div class="aw-modal-panel max-h-[90vh] w-full max-w-6xl p-5" @click.stop>
        <div class="mb-4 flex justify-between">
          <div>
            <h3>{{ translate("最终配置文件") }}</h3>
            <p class="text-xs">
              {{ translate("这是将写入 sing-box 的完整 JSON 配置。") }}
            </p>
          </div>
          <div>
            <button class="mr-2" @click="copy(config, translate('完整配置'))">
              {{ translate("复制") }}</button
            ><button class="aw-modal-close" @click="showFullPreview = false">
              ✕
            </button>
          </div>
        </div>
        <JsonPreview :data="config" max-height="72vh" />
      </div>
    </div>
  </div>
</template>
