<script setup lang="ts">
import { computed, ref, watch } from "vue";
import { X } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import { api } from "@/services/api";
import { translate } from "@/services/i18n";

export interface QuickRuleCandidate {
  domain?: string;
  ip?: string;
  sourceIP?: string;
  currentRule?: string;
  currentOutbound?: string;
  currentDirection?: string;
  preferredType?: WebRuleType;
}

type WebRuleType = "domain_suffix" | "domain" | "ip_cidr" | "source_ip_cidr";
type QuickOutbound = "direct" | "proxy" | "block";

const props = defineProps<{
  open: boolean;
  isRunning: boolean;
  candidate: QuickRuleCandidate | null;
}>();

const emit = defineEmits<{
  close: [];
  applied: [];
  notify: [message: string, type: "success" | "error" | "info"];
}>();

const dialogRef = ref<HTMLDialogElement | null>(null);
const ruleType = ref<WebRuleType>("domain");
const value = ref("");
const outbound = ref<QuickOutbound>("direct");
const name = ref("");
const nameDirty = ref(false);
const applyNow = ref(true);
const saving = ref(false);
const created = ref(false);
const locked = computed(() => saving.value || created.value);
const needsStrategy = computed(() => outbound.value === "proxy");
const errorMessage = ref("");
let backdropPointerId: number | null = null;

function isIPAddress(raw: string): boolean {
  const trimmed = raw.trim();
  if (!trimmed) return false;
  if (trimmed.includes(":")) return true;
  return /^\d{1,3}(\.\d{1,3}){3}$/.test(trimmed);
}

function toCIDR(rawIP: string): string {
  const trimmed = rawIP.trim();
  if (!trimmed || trimmed.includes("/")) return trimmed;
  return trimmed.includes(":") ? `${trimmed}/128` : `${trimmed}/32`;
}

function defaultRuleName(targetOutbound: QuickOutbound, targetValue: string) {
  const actionLabel =
    targetOutbound === "direct"
      ? translate("直连")
      : targetOutbound === "block"
        ? translate("拦截")
        : translate("代理");
  const clean = targetValue.trim();
  return clean ? `${actionLabel} ${clean}` : actionLabel;
}

function valueForType(
  type: WebRuleType,
  candidate: QuickRuleCandidate | null,
): string {
  if (!candidate) return "";
  const domain =
    candidate.domain && !isIPAddress(candidate.domain)
      ? candidate.domain.trim().toLowerCase().replace(/\.$/, "")
      : "";
  const ip =
    candidate.ip?.trim() ||
    (candidate.domain && isIPAddress(candidate.domain)
      ? candidate.domain.trim()
      : "");
  const sourceIP = candidate.sourceIP?.trim() || "";
  switch (type) {
    case "domain_suffix":
    case "domain":
      return domain;
    case "ip_cidr":
      return ip ? toCIDR(ip) : "";
    case "source_ip_cidr":
      return sourceIP ? toCIDR(sourceIP) : "";
  }
}

const availableRuleTypes = computed<
  { value: WebRuleType; label: string; hint: string }[]
>(() => [
  {
    value: "domain_suffix",
    label: translate("域名后缀"),
    hint: translate("匹配填写的域名及其所有子域名"),
  },
  {
    value: "domain",
    label: translate("精确域名"),
    hint: translate("仅匹配当前完整域名"),
  },
  {
    value: "ip_cidr",
    label: translate("目标 IP / CIDR"),
    hint: translate("按目标地址段匹配"),
  },
  {
    value: "source_ip_cidr",
    label: translate("设备规则 (来源 IP)"),
    hint: translate("按局域网来源设备匹配"),
  },
]);

const outboundOptions = computed<{ value: QuickOutbound; label: string }[]>(
  () => [
    { value: "direct", label: translate("直连") },
    { value: "proxy", label: translate("代理") },
    { value: "block", label: translate("拦截") },
  ],
);

function initFromCandidate(candidate: QuickRuleCandidate | null) {
  errorMessage.value = "";
  created.value = false;
  nameDirty.value = false;
  applyNow.value = true;
  const hasDomain = !!candidate?.domain && !isIPAddress(candidate.domain);
  const hasIP =
    !!candidate?.ip || (!!candidate?.domain && isIPAddress(candidate.domain));
  const hasSource = !!candidate?.sourceIP;

  if (
    candidate?.preferredType &&
    valueForType(candidate.preferredType, candidate)
  ) {
    ruleType.value = candidate.preferredType;
  } else if (hasDomain) {
    ruleType.value = "domain";
  } else if (hasIP) {
    ruleType.value = "ip_cidr";
  } else if (hasSource) {
    ruleType.value = "source_ip_cidr";
  } else {
    ruleType.value = "domain";
  }

  const currentOutbound = (
    candidate?.currentDirection ||
    candidate?.currentOutbound ||
    ""
  ).toLowerCase();
  outbound.value =
    ruleType.value === "source_ip_cidr" ||
    currentOutbound === "direct" ||
    currentOutbound === "bypass" ||
    currentOutbound === "全球直连"
      ? "proxy"
      : "direct";

  value.value = valueForType(ruleType.value, candidate);
  name.value = defaultRuleName(outbound.value, value.value);
}

function selectRuleType(nextType: WebRuleType) {
  if (nextType === ruleType.value) return;
  ruleType.value = nextType;
  if (nextType === "source_ip_cidr") outbound.value = "proxy";
  value.value = valueForType(nextType, props.candidate);
  if (!nameDirty.value) {
    name.value = defaultRuleName(outbound.value, value.value);
  }
}

watch(outbound, (next) => {
  if (!nameDirty.value) {
    name.value = defaultRuleName(next, value.value);
  }
});

watch(value, (next) => {
  if (!nameDirty.value) {
    name.value = defaultRuleName(outbound.value, next);
  }
});

watch(
  () => props.open,
  (isOpen) => {
    const dialog = dialogRef.value;
    if (isOpen) {
      initFromCandidate(props.candidate);
      if (dialog && !dialog.open) {
        dialog.showModal();
      }
    } else if (dialog?.open) {
      dialog.close();
    }
  },
  { flush: "post" },
);

function requestClose() {
  if (saving.value) return;
  emit("close");
}

function onDialogClose() {
  if (props.open && !saving.value) {
    emit("close");
  }
}

function onDialogCancel(event: Event) {
  if (saving.value) {
    event.preventDefault();
    return;
  }
  emit("close");
}

function onDialogPointerDown(event: PointerEvent) {
  if (
    event.isPrimary &&
    event.button === 0 &&
    event.target === dialogRef.value
  ) {
    backdropPointerId = event.pointerId;
  }
}

function onDialogPointerUp(event: PointerEvent) {
  if (event.pointerId !== backdropPointerId) return;
  backdropPointerId = null;
  if (
    event.isPrimary &&
    event.button === 0 &&
    event.target === dialogRef.value
  ) {
    requestClose();
  }
}

async function submit() {
  if (saving.value) return;
  const trimmedName = name.value.trim();
  const trimmedValue = value.value.trim();
  if (!trimmedName) {
    errorMessage.value = translate("请输入规则名称");
    return;
  }
  if (!trimmedValue) {
    errorMessage.value = translate("请输入匹配值");
    return;
  }
  saving.value = true;
  errorMessage.value = "";
  try {
    if (!created.value) {
      await api.createRouteRule({
        name: trimmedName,
        enabled: !needsStrategy.value,
        priority: 1,
        rule_type: ruleType.value,
        values: [trimmedValue],
        outbound: outbound.value,
        invert: false,
      });
      created.value = true;
    }

    if (needsStrategy.value) {
      emit(
        "notify",
        translate("已保存代理规则草稿，请到分流规则绑定策略后启用"),
        "info",
      );
    } else if (applyNow.value) {
      const [genReq, status] = await Promise.all([
        api.getConfigGenerateRequest(),
        api.getConfigStatus(false),
      ]);
      const generated = await api.generateConfig(genReq);
      if (!generated.valid) {
        throw new Error(generated.error || translate("配置校验失败"));
      }
      await api.applyConfig({
        file_name: status.file_name || "config.json",
      });
      if (props.isRunning) {
        await api.reloadConfig();
      }
      emit(
        "notify",
        props.isRunning
          ? translate("规则「{0}」已保存并重载配置", trimmedName)
          : translate("规则「{0}」已保存并写入配置", trimmedName),
        "success",
      );
    } else {
      emit(
        "notify",
        translate("规则「{0}」已保存，请生成并重载配置生效", trimmedName),
        "info",
      );
    }
    emit("applied");
    emit("close");
  } catch (err: any) {
    const reason = err?.message || translate("保存规则失败");
    errorMessage.value = created.value
      ? translate("规则已保存，应用失败：{0}", reason)
      : reason;
  } finally {
    saving.value = false;
  }
}
</script>

<template>
  <dialog
    ref="dialogRef"
    closedby="any"
    aria-labelledby="quick-rule-dialog-title"
    class="aw-quick-rule-dialog"
    @cancel="onDialogCancel"
    @close="onDialogClose"
    @pointerdown="onDialogPointerDown"
    @pointerup="onDialogPointerUp"
  >
    <div
      class="flex max-h-[90dvh] w-full flex-col overflow-hidden rounded-t-[20px] rounded-b-none border border-b-0 border-[var(--border-default)] bg-[var(--bg-elevated)] text-[var(--text-primary)] shadow-[var(--shadow-xl)] sm:max-h-[calc(100dvh-2rem)] sm:rounded-[var(--radius-xl)] sm:border-b"
    >
      <div
        class="mx-auto mt-2 h-1 w-10 shrink-0 rounded-full bg-[var(--border-default)] sm:hidden"
        aria-hidden="true"
      />
      <header
        class="flex items-center justify-between border-b border-[var(--border-light)] px-4 py-3 sm:px-5 sm:py-3.5"
      >
        <h1 id="quick-rule-dialog-title" class="text-sm font-semibold">
          {{ translate("快速新增分流规则") }}
        </h1>
        <button
          type="button"
          class="focus-ring flex h-10 w-10 items-center justify-center rounded-full text-[var(--text-secondary)] hover:bg-[var(--button-secondary-hover)] sm:h-7 sm:w-7"
          :aria-label="translate('关闭')"
          :disabled="saving"
          @click="requestClose"
        >
          <X :size="15" />
        </button>
      </header>

      <form
        class="space-y-3.5 overflow-y-auto px-4 pb-[max(1rem,env(safe-area-inset-bottom,0px))] pt-3.5 sm:px-5 sm:py-4"
        @submit.prevent="submit"
      >
        <div
          v-if="candidate?.currentRule || candidate?.currentOutbound"
          class="rounded-[var(--radius-md)] bg-[var(--bg-inset)] px-3 py-2 text-xs text-[var(--text-secondary)]"
        >
          <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
            <span v-if="candidate.currentOutbound">
              {{ translate("当前出口") }}:
              <strong class="font-semibold text-[var(--text-primary)]">{{
                candidate.currentOutbound
              }}</strong>
            </span>
            <span v-if="candidate.currentRule" class="min-w-0 truncate">
              {{ translate("当前命中规则") }}:
              <code class="text-[11px] text-[var(--text-primary)]">{{
                candidate.currentRule
              }}</code>
            </span>
          </div>
        </div>

        <div class="space-y-1.5">
          <span class="block text-xs font-medium text-[var(--text-secondary)]">
            {{ translate("匹配类型") }}
          </span>
          <div class="grid grid-cols-2 gap-1.5">
            <button
              v-for="item in availableRuleTypes"
              :key="item.value"
              :disabled="locked"
              type="button"
              class="focus-ring rounded-[var(--radius-md)] border px-2.5 py-1.5 text-left text-xs transition-colors"
              :class="
                ruleType === item.value
                  ? 'border-[var(--color-primary)] bg-[var(--color-primary-bg)] font-semibold text-[var(--text-primary)]'
                  : 'border-[var(--border-light)] bg-[var(--bg-surface)] text-[var(--text-secondary)] hover:border-[var(--border-default)]'
              "
              :title="item.hint"
              @click="selectRuleType(item.value)"
            >
              {{ item.label }}
            </button>
          </div>
        </div>

        <label class="block space-y-1">
          <span class="block text-xs font-medium text-[var(--text-secondary)]">
            {{ translate("匹配值") }}
          </span>
          <input
            v-model="value"
            :disabled="locked"
            type="text"
            class="w-full rounded-[var(--radius-md)] border border-[var(--border-default)] bg-[var(--bg-surface)] px-3 py-1.5 text-xs text-[var(--text-primary)]"
            :placeholder="
              ruleType === 'ip_cidr' || ruleType === 'source_ip_cidr'
                ? '198.51.100.10/32'
                : 'example.com'
            "
            required
          />
        </label>

        <div class="space-y-1.5">
          <span class="block text-xs font-medium text-[var(--text-secondary)]">
            {{ translate("目标动作") }}
          </span>
          <div class="grid grid-cols-3 gap-1.5">
            <button
              v-for="opt in outboundOptions"
              :key="opt.value"
              :disabled="
                locked ||
                (ruleType === 'source_ip_cidr' && opt.value !== 'proxy')
              "
              type="button"
              class="focus-ring rounded-[var(--radius-md)] border px-3 py-1.5 text-xs font-medium transition-colors"
              :class="
                outbound === opt.value
                  ? 'border-[var(--color-primary)] bg-[var(--color-primary-bg)] font-semibold text-[var(--text-primary)]'
                  : 'border-[var(--border-light)] bg-[var(--bg-surface)] text-[var(--text-secondary)] hover:border-[var(--border-default)]'
              "
              @click="outbound = opt.value"
            >
              {{ opt.label }}
            </button>
          </div>
        </div>

        <label class="block space-y-1">
          <span class="block text-xs font-medium text-[var(--text-secondary)]">
            {{ translate("规则名称") }}
          </span>
          <input
            v-model="name"
            :disabled="locked"
            type="text"
            class="w-full rounded-[var(--radius-md)] border border-[var(--border-default)] bg-[var(--bg-surface)] px-3 py-1.5 text-xs text-[var(--text-primary)]"
            required
            @input="nameDirty = true"
          />
        </label>

        <p v-if="needsStrategy" class="text-xs text-[var(--text-secondary)]">
          {{
            translate("代理规则将保存为停用草稿，请到分流规则绑定策略后启用")
          }}
        </p>
        <label
          v-else
          class="flex cursor-pointer items-center gap-2 rounded-[var(--radius-md)] bg-[var(--bg-inset)] px-3 py-2 text-xs text-[var(--text-secondary)]"
        >
          <input
            v-model="applyNow"
            :disabled="locked"
            type="checkbox"
            class="h-3.5 w-3.5"
          />
          <span>{{
            isRunning
              ? translate("保存后立即生成并重载配置")
              : translate("保存后立即生成并写入配置")
          }}</span>
        </label>

        <div
          v-if="errorMessage"
          role="alert"
          class="rounded-[var(--radius-md)] bg-[var(--color-error-bg)] px-3 py-2 text-xs text-[var(--color-error)]"
        >
          {{ errorMessage }}
        </div>

        <footer class="flex items-center justify-end gap-2 pt-1">
          <Button
            type="button"
            variant="secondary"
            size="sm"
            :disabled="saving"
            @click="requestClose"
          >
            {{ translate("取消") }}
          </Button>
          <Button type="submit" size="sm" :loading="saving" :disabled="saving">
            {{
              created
                ? translate("重试应用")
                : applyNow && !needsStrategy
                  ? translate("保存并生效")
                  : translate("仅保存规则")
            }}
          </Button>
        </footer>
      </form>
    </div>
  </dialog>
</template>

<style scoped>
.aw-quick-rule-dialog {
  margin: auto;
  padding: 0;
  border: 0;
  background: transparent;
  width: min(460px, calc(100vw - 2rem));
  max-width: none;
  max-height: calc(100dvh - 2rem);
  overflow: visible;
}

@media (max-width: 639px) {
  .aw-quick-rule-dialog {
    margin: auto 0 0;
    width: 100%;
    max-height: 90dvh;
  }
}

.aw-quick-rule-dialog[open] {
  display: flex;
  flex-direction: column;
}

.aw-quick-rule-dialog:modal {
  overscroll-behavior: contain;
}

.aw-quick-rule-dialog::backdrop {
  background: var(--bg-overlay, rgba(15, 23, 42, 0.55));
  overscroll-behavior: contain;
  overflow: hidden;
}
</style>
