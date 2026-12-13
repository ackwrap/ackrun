<script setup lang="ts">
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { translate } from "@/services/i18n";
import { computed, nextTick, onMounted, ref, useId } from "vue";
import { Copy, Eye, EyeOff, Plug, RefreshCw, Sparkles } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import Card from "@/components/ui/Card.vue";
import {
  mcpApi,
  type MCPAccessMode,
  type MCPSettings,
  type MCPToolProfile,
} from "@/services/mcpApi";
import { writeClipboardText } from "@/utils/clipboard";

type ClientId = "generic" | "antigravity" | "claude" | "codex";

const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();

const uid = useId();
const tokenPlaceholder = "<MCP_TOKEN>";
const settings = ref<MCPSettings | null>(null);
const enabled = ref(false);
const accessMode = ref<MCPAccessMode>("read_only");
const toolProfile = ref<MCPToolProfile>("compact");
const activeClient = ref<ClientId>("generic");
const tabRefs = ref<Record<string, HTMLButtonElement | null>>({});
const loading = ref(true);
const saving = ref(false);
const issuedToken = ref("");
const visible = ref(false);
const endpoint = ref("");

const accessModes: Array<{
  value: MCPAccessMode;
  label: string;
  hint: string;
}> = [
  {
    value: "read_only",
    label: "只读排障",
    hint: "仅开放状态查询与一键诊断，拦截所有写操作",
  },
  {
    value: "control",
    label: "日常控制",
    hint: "允许开关核心、切节点与修改规则并自动应用，屏蔽删订阅与导出密钥",
  },
  {
    value: "full",
    label: "完整管理",
    hint: "开放全部 MCP 管理与导出工具",
  },
];

const toolProfiles: Array<{
  value: MCPToolProfile;
  label: string;
  hint: string;
}> = [
  {
    value: "compact",
    label: "精简高内聚（推荐）",
    hint: "收敛为 6～10 个聚合工具（含 ackrun_diagnose），节省约 85% 上下文开销",
  },
  {
    value: "full",
    label: "全量明细",
    hint: "暴露全部细粒度 REST 映射工具",
  },
];

const clientFormats: Array<{
  id: ClientId;
  label: string;
  path?: string;
}> = [
  { id: "generic", label: "通用 JSON" },
  {
    id: "antigravity",
    label: "Antigravity",
    path: "~/.gemini/antigravity/mcp_config.json",
  },
  {
    id: "claude",
    label: "Claude Code",
    path: "~/.claude.json",
  },
  {
    id: "codex",
    label: "Codex",
    path: "~/.codex/config.toml",
  },
];

const quickPrompts = [
  {
    label: "一键全面诊断",
    prompt:
      "调用 ackrun_diagnose 检查当前核心运行、TUN/DNS 防漏状态与最近报错，并给出排查结论。",
  },
  {
    label: "优选低延迟节点",
    prompt:
      "查看当前策略组与可用节点延迟，帮我把主要代理组切换到延迟最低的可用节点。",
  },
];

function escapeToml(value: string) {
  return value.replace(/\\/g, "\\\\").replace(/"/g, '\\"');
}

function formatClientConfig(client: ClientId, token: string) {
  const url = endpoint.value;
  switch (client) {
    case "antigravity":
      return JSON.stringify(
        {
          mcpServers: {
            ackrun: {
              serverUrl: url,
              headers: { Authorization: `Bearer ${token}` },
            },
          },
        },
        null,
        2,
      );
    case "claude":
      return JSON.stringify(
        {
          mcpServers: {
            ackrun: {
              type: "http",
              url,
              headers: { Authorization: `Bearer ${token}` },
            },
          },
        },
        null,
        2,
      );
    case "codex":
      return [
        "[mcp_servers.ackrun]",
        `url = "${escapeToml(url)}"`,
        `http_headers = { Authorization = "Bearer ${escapeToml(token)}" }`,
      ].join("\n");
    default:
      return JSON.stringify(
        {
          mcpServers: {
            ackrun: {
              url,
              headers: { Authorization: `Bearer ${token}` },
            },
          },
        },
        null,
        2,
      );
  }
}

function selectClient(id: ClientId) {
  activeClient.value = id;
  void nextTick(() => {
    tabRefs.value[id]?.scrollIntoView({
      block: "nearest",
      inline: "nearest",
    });
  });
}

function onTabKeydown(event: KeyboardEvent, index: number) {
  let nextIndex = -1;
  if (event.key === "ArrowRight") {
    nextIndex = (index + 1) % clientFormats.length;
  } else if (event.key === "ArrowLeft") {
    nextIndex = (index - 1 + clientFormats.length) % clientFormats.length;
  } else if (event.key === "Home") {
    nextIndex = 0;
  } else if (event.key === "End") {
    nextIndex = clientFormats.length - 1;
  }
  if (nextIndex < 0) return;
  event.preventDefault();
  const next = clientFormats[nextIndex];
  if (!next) return;
  selectClient(next.id);
  tabRefs.value[next.id]?.focus();
}

const currentSnippet = computed(() =>
  formatClientConfig(activeClient.value, issuedToken.value || tokenPlaceholder),
);

async function load() {
  loading.value = true;
  try {
    settings.value = await mcpApi.getSettings();
    enabled.value = settings.value.enabled;
    accessMode.value = settings.value.access_mode || "read_only";
    toolProfile.value = settings.value.tool_profile || "compact";
    endpoint.value = new URL(
      settings.value.endpoint_path,
      window.location.origin,
    ).href;
  } catch (error) {
    emit(
      "notify",
      translate("读取 MCP 配置失败：{0}", message(error)),
      "error",
    );
  } finally {
    loading.value = false;
  }
}

function message(error: unknown) {
  return error instanceof Error ? error.message : String(error);
}

async function save(rotate = false) {
  if (saving.value) return;
  saving.value = true;
  try {
    const result = await mcpApi.updateSettings({
      enabled: enabled.value,
      access_mode: accessMode.value,
      tool_profile: toolProfile.value,
      generate_token:
        rotate || (enabled.value && !settings.value?.token_configured),
    });
    if (result.token) {
      issuedToken.value = result.token;
      visible.value = false;
    }
    accessMode.value = result.access_mode || "read_only";
    toolProfile.value = result.tool_profile || "compact";
    settings.value = { ...result, token: undefined };
    emit("notify", translate("MCP 配置已保存"), "success");
  } catch (error) {
    emit("notify", translate("保存失败：{0}", message(error)), "error");
  } finally {
    saving.value = false;
  }
}

async function copy(value: string) {
  try {
    await writeClipboardText(value);
    emit("notify", translate("已复制"), "success");
  } catch {
    emit("notify", translate("复制失败，请手动复制"), "error");
  }
}

onMounted(load);
</script>

<template>
  <Card>
    <div class="flex flex-wrap items-center justify-between gap-3">
      <h2 class="flex items-center gap-2 font-semibold">
        <Plug :size="18" />Ackrun MCP
      </h2>
      <span v-if="settings" class="text-xs text-[var(--text-secondary)]">
        {{ settings.enabled ? translate("已启用") : translate("已关闭") }}
      </span>
    </div>
    <p v-if="loading" class="mt-4 text-sm text-[var(--text-secondary)]">
      {{ translate("正在读取配置…") }}
    </p>
    <Button v-else-if="!settings" class="mt-4" @click="load">{{
      translate("重新加载")
    }}</Button>
    <div v-else class="mt-4 space-y-5">
      <p class="text-sm text-[var(--text-secondary)]">
        {{
          translate(
            "通过 MCP 管理订阅、节点、分组、规则、DNS、配置和核心运行。",
          )
        }}
      </p>

      <p
        v-if="!settings.access_mode || !settings.tool_profile"
        class="text-xs text-[var(--text-secondary)]"
      >
        {{
          translate(
            "后端未返回完整策略。缺失项显示默认值，实际权限和工具范围请以服务端为准。",
          )
        }}
      </p>
      <div class="grid gap-4 md:grid-cols-2">
        <fieldset
          class="space-y-2 rounded-[var(--radius-md)] border border-[var(--border-default)] p-3"
        >
          <legend class="px-1 text-xs font-medium text-[var(--text-secondary)]">
            {{ translate("权限档位") }}
          </legend>
          <div
            v-for="item in accessModes"
            :key="item.value"
            class="flex items-start gap-2"
          >
            <input
              :id="`${uid}-mode-${item.value}`"
              v-model="accessMode"
              type="radio"
              name="ackrun-mcp-access-mode"
              :value="item.value"
              :disabled="saving"
              class="mt-0.5 accent-[var(--color-primary)]"
            />
            <label
              :for="`${uid}-mode-${item.value}`"
              class="cursor-pointer text-xs leading-relaxed"
            >
              <span class="font-medium text-[var(--text-primary)]">{{
                translate(item.label)
              }}</span>
              <span class="block text-[var(--text-secondary)]">{{
                translate(item.hint)
              }}</span>
            </label>
          </div>
        </fieldset>

        <fieldset
          class="space-y-2 rounded-[var(--radius-md)] border border-[var(--border-default)] p-3"
        >
          <legend class="px-1 text-xs font-medium text-[var(--text-secondary)]">
            {{ translate("工具视图") }}
          </legend>
          <div
            v-for="item in toolProfiles"
            :key="item.value"
            class="flex items-start gap-2"
          >
            <input
              :id="`${uid}-profile-${item.value}`"
              v-model="toolProfile"
              type="radio"
              name="ackrun-mcp-tool-profile"
              :value="item.value"
              :disabled="saving"
              class="mt-0.5 accent-[var(--color-primary)]"
            />
            <label
              :for="`${uid}-profile-${item.value}`"
              class="cursor-pointer text-xs leading-relaxed"
            >
              <span class="font-medium text-[var(--text-primary)]">{{
                translate(item.label)
              }}</span>
              <span class="block text-[var(--text-secondary)]">{{
                translate(item.hint)
              }}</span>
            </label>
          </div>
        </fieldset>
      </div>

      <div class="flex flex-wrap items-center gap-3">
        <div class="flex items-center gap-2 text-sm">
          <input
            :id="`${uid}-enabled`"
            v-model="enabled"
            type="checkbox"
            name="ackrun-mcp-enabled"
            :disabled="saving"
            class="accent-[var(--color-primary)]"
          />
          <label :for="`${uid}-enabled`" class="cursor-pointer">{{
            translate("启用 MCP")
          }}</label>
        </div>
        <Button variant="primary" size="sm" :loading="saving" @click="save()">
          {{ translate("保存") }}
        </Button>
        <Button size="sm" :disabled="saving" @click="save(true)">
          <template #icon><RefreshCw :size="14" /></template>
          {{
            settings.token_configured
              ? translate("更换 Token")
              : translate("生成 Token")
          }}
        </Button>
      </div>
      <p class="text-xs text-[var(--text-secondary)]">
        {{
          translate(
            "仅接受本机或局域网 IP 直连。独立 Token 可管理上述功能，更换后旧值立即失效。",
          )
        }}
      </p>
      <div v-if="issuedToken" class="space-y-2">
        <label class="block text-xs" for="ackrun-mcp-token">{{
          translate("本次 Token（仅显示一次）")
        }}</label>
        <div class="flex flex-wrap gap-2">
          <input
            id="ackrun-mcp-token"
            name="ackrun-mcp-token"
            :value="issuedToken"
            :type="visible ? 'text' : 'password'"
            readonly
            autocorrect="off"
            autocapitalize="none"
            spellcheck="false"
            class="aw-input min-w-0 flex-1 basis-full font-mono sm:basis-auto"
          />
          <Button
            size="sm"
            :aria-pressed="visible"
            :aria-label="
              visible ? translate('隐藏 Token') : translate('显示 Token')
            "
            @click="visible = !visible"
            ><component :is="visible ? EyeOff : Eye" :size="14"
          /></Button>
          <Button size="sm" @click="copy(issuedToken)">
            <Copy :size="14" />{{ translate("复制 Token") }}
          </Button>
        </div>
      </div>
      <div class="space-y-2">
        <label class="block text-xs" for="ackrun-mcp-endpoint">{{
          translate("Streamable HTTP 地址")
        }}</label>
        <div class="flex flex-wrap gap-2">
          <input
            id="ackrun-mcp-endpoint"
            v-model="endpoint"
            name="ackrun-mcp-endpoint"
            class="aw-input min-w-0 flex-1 basis-full font-mono sm:basis-auto"
            autocorrect="off"
            autocapitalize="none"
            spellcheck="false"
          />
          <Button size="sm" @click="copy(endpoint)"
            ><Copy :size="14" />{{ translate("复制地址") }}</Button
          >
          <Button
            size="sm"
            :disabled="!settings.enabled"
            @click="copy(currentSnippet)"
            ><Copy :size="14" />{{
              issuedToken
                ? translate("复制完整配置")
                : translate("复制配置模板")
            }}</Button
          >
        </div>
      </div>

      <details class="text-xs text-[var(--text-secondary)]" open>
        <summary class="cursor-pointer font-medium text-[var(--text-primary)]">
          {{ translate("客户端配置") }}
        </summary>
        <div class="mt-3 space-y-3">
          <div
            role="tablist"
            :aria-label="translate('客户端配置格式')"
            class="mcp-client-tablist flex overflow-x-auto border-b border-[var(--border-default)]"
          >
            <button
              v-for="(item, idx) in clientFormats"
              :id="`${uid}-tab-${item.id}`"
              :key="item.id"
              :ref="
                (el) => {
                  tabRefs[item.id] = el as HTMLButtonElement | null;
                }
              "
              type="button"
              role="tab"
              :aria-selected="activeClient === item.id"
              :tabindex="activeClient === item.id ? 0 : -1"
              class="mcp-client-tab flex-none px-3 py-2 text-xs transition-colors"
              @click="selectClient(item.id)"
              @keydown="onTabKeydown($event, idx)"
            >
              {{ item.id === "generic" ? translate(item.label) : item.label }}
            </button>
            <GlassSelection :active="activeClient" />
          </div>

          <div class="mcp-client-panels">
            <div
              v-for="item in clientFormats"
              :key="item.id"
              role="tabpanel"
              :aria-labelledby="`${uid}-tab-${item.id}`"
              v-bind="
                activeClient !== item.id
                  ? ({ hidden: 'until-found' } as any)
                  : { tabindex: 0 }
              "
              @beforematch="selectClient(item.id)"
            >
              <div
                class="space-y-2 rounded-[var(--radius-md)] bg-[var(--bg-elevated)] p-3"
              >
                <div
                  class="flex flex-wrap items-center justify-between gap-2 text-[11px]"
                >
                  <span v-if="item.path" class="font-mono">
                    {{ translate("配置文件路径：{0}", item.path) }}
                  </span>
                  <span v-else>{{ translate("通用 JSON") }}</span>
                  <Button
                    size="sm"
                    :disabled="!settings.enabled"
                    @click="
                      copy(
                        formatClientConfig(
                          item.id,
                          issuedToken || tokenPlaceholder,
                        ),
                      )
                    "
                  >
                    <Copy :size="12" />{{ translate("复制当前片段") }}
                  </Button>
                </div>
                <pre class="overflow-x-auto font-mono text-xs">{{
                  formatClientConfig(item.id, tokenPlaceholder)
                }}</pre>
              </div>
            </div>
          </div>

          <div class="space-y-1.5 pt-1">
            <div class="flex items-center gap-1.5 text-xs font-medium">
              <Sparkles :size="13" />{{ translate("常用排障 Prompt") }}
            </div>
            <div class="flex flex-wrap gap-2">
              <Button
                v-for="item in quickPrompts"
                :key="item.label"
                size="sm"
                @click="copy(translate(item.prompt))"
              >
                <Copy :size="12" />{{ translate(item.label) }}
              </Button>
            </div>
          </div>
        </div>
      </details>
    </div>
  </Card>
</template>

<style scoped>
.mcp-client-tab {
  position: relative;
  color: var(--text-secondary);
}

.mcp-client-tab[aria-selected="true"] {
  color: var(--text-primary);
}

.mcp-client-tab[aria-selected="true"]::after {
  content: "";
  position: absolute;
  inset: auto 0 0;
  border-block-end: 2px solid var(--color-primary);
}

.mcp-client-panels {
  display: grid;
}

.mcp-client-panels > [role="tabpanel"] {
  grid-area: 1 / 1;
  min-width: 0;
}
</style>
