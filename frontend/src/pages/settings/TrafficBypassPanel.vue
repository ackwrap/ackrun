<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onMounted, ref, watch } from "vue";
import { Plus, ShieldOff, Trash2 } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import Modal from "@/components/ui/Modal.vue";
import { useNarrowViewport } from "@/composables/useNarrowViewport";
import { api } from "@/services/api";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import type {
  TrafficBypassRule,
  TrafficBypassRuleType,
} from "@/services/types";

const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();
const isNativeMobile = hasNativeMobileShell();
const isNarrowViewport = useNarrowViewport();
const runtimePlatform = ref("");
const isMobilePlatform = computed(
  () =>
    isNativeMobile ||
    runtimePlatform.value === "android" ||
    runtimePlatform.value === "ios",
);
const rules = ref<TrafficBypassRule[]>([]);
const loading = ref(true);
const loadError = ref("");
const saving = ref(false);
const canEdit = computed(
  () => !loading.value && !saving.value && !loadError.value,
);
const addOpen = ref(false);
const draft = ref<TrafficBypassRule>({
  type: isNativeMobile ? "ip_cidr" : "process_name",
  value: "",
  remark: "",
});
const allTypes: Array<{
  value: TrafficBypassRuleType;
  label: string;
  placeholder: string;
}> = [
  {
    value: "process_name",
    label: translate("进程名称"),
    placeholder: "easytier-core",
  },
  {
    value: "interface",
    label: translate("网络接口"),
    placeholder: "easytier-tun",
  },
  {
    value: "ip_cidr",
    label: translate("目标 IP/CIDR"),
    placeholder: "10.0.0.0/8",
  },
  {
    value: "source_ip_cidr",
    label: translate("来源 IP/CIDR"),
    placeholder: "192.168.1.0/24",
  },
  {
    value: "domain_suffix",
    label: translate("域名后缀"),
    placeholder: "example.com",
  },
];
const availableTypes = computed(() =>
  isMobilePlatform.value
    ? allTypes.filter(
        (item) => item.value !== "process_name" && item.value !== "interface",
      )
    : allTypes,
);
const defaultRuleType = computed<TrafficBypassRuleType>(() =>
  isMobilePlatform.value ? "ip_cidr" : "process_name",
);
watch(availableTypes, (items) => {
  if (!items.some((item) => item.value === draft.value.type)) {
    draft.value.type = defaultRuleType.value;
  }
});

function placeholder(type: TrafficBypassRuleType) {
  return allTypes.find((item) => item.value === type)?.placeholder || "";
}

function typeLabel(type: TrafficBypassRuleType) {
  return allTypes.find((item) => item.value === type)?.label || type;
}

async function load() {
  loading.value = true;
  loadError.value = "";
  try {
    const result = await api.getTrafficBypassSettings();
    previousInterfaces = interfaceSet(result.rules);
    rules.value = result.rules.map((rule) => ({ ...rule }));
    return true;
  } catch (error: any) {
    loadError.value = translate("无法读取已保存的流量排除：{0}", error.message);
    return false;
  } finally {
    loading.value = false;
  }
}

function openAdd() {
  if (!canEdit.value) return;
  draft.value = { type: defaultRuleType.value, value: "", remark: "" };
  addOpen.value = true;
}

function addRule() {
  if (!canEdit.value) return;
  const rule = {
    type: draft.value.type,
    value: draft.value.value.trim(),
    remark: draft.value.remark?.trim() || "",
  };
  if (!rule.value) {
    emit("notify", translate("请输入排除项的匹配值"), "error");
    return;
  }
  if (
    rules.value.some(
      (item) => item.type === rule.type && item.value === rule.value,
    )
  ) {
    emit("notify", translate("该排除项已存在"), "info");
    return;
  }
  rules.value.push(rule);
  addOpen.value = false;
}

function removeRule(index: number) {
  if (!canEdit.value) return;
  rules.value.splice(index, 1);
}

const confirmInterfaces = ref(false);
let previousInterfaces = "";
function interfaceSet(items: TrafficBypassRule[]) {
  return JSON.stringify(
    items
      .filter((item) => item.type === "interface")
      .map((item) => item.value)
      .sort(),
  );
}
async function save(confirmed = false) {
  confirmInterfaces.value = false;
  if (!confirmed && previousInterfaces !== interfaceSet(rules.value)) {
    confirmInterfaces.value = true;
    return;
  }

  if (!canEdit.value) return;
  saving.value = true;
  try {
    await api.setTrafficBypassSettings({
      rules: rules.value,
      confirm_device_protection: confirmed,
    });
    if (await load()) {
      emit("notify", translate("流量排除设置已保存，配置将自动更新"));
    } else {
      emit(
        "notify",
        translate("保存请求已完成，但无法核实结果，请重新读取"),
        "info",
      );
    }
  } catch (error: any) {
    emit(
      "notify",
      translate("保存流量排除设置失败: {0}", error.message),
      "error",
    );
  } finally {
    saving.value = false;
  }
}

onMounted(() => {
  void load();
  api
    .getRuntime()
    .then((status) => {
      runtimePlatform.value = (status.platform || "").toLowerCase();
    })
    .catch(() => {});
});
</script>

<template>
  <section
    class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
  >
    <div class="mb-4 flex flex-wrap items-start justify-between gap-3">
      <div>
        <div class="flex items-center gap-2">
          <ShieldOff :size="18" class="text-[var(--color-primary)]" />
          <h2 class="font-semibold">{{ translate("流量排除") }}</h2>
        </div>
        <p class="mt-1 text-xs text-[var(--text-secondary)]">
          {{
            translate(
              "指定哪些流量绕过透明代理；它不为设备选择代理节点，也不等同于系统防火墙放行。",
            )
          }}
        </p>
        <p
          v-if="!isMobilePlatform"
          class="mt-1 text-xs leading-5 text-[var(--text-secondary)]"
        >
          {{
            translate(
              "来自排除接口的流量会绕过 MAC 和 IP 设备规则、DNS 接管及常驻阻断。请勿排除受保护设备接入的接口。修改接口排除前请停止核心。MAC 绑定不能与来源地址排除并用。设备规则允许本地网络直连（FakeIP 除外），不允许外网目标、域名或重叠的来源排除。",
            )
          }}
        </p>
        <RouterLink
          v-if="!isMobilePlatform"
          to="/settings#network"
          aria-current-value="false"
          class="focus-ring mt-1 inline-block text-xs text-[var(--color-primary)] underline"
          >{{ translate("查看网络与防火墙") }}</RouterLink
        >
      </div>
      <Button size="sm" :disabled="!canEdit" @click="openAdd">
        <Plus :size="14" />{{ translate("添加排除项") }}
      </Button>
    </div>

    <div v-if="loadError" class="space-y-2">
      <p role="alert" class="break-words text-xs text-[var(--color-error)]">
        {{ loadError }}
      </p>
      <Button size="sm" :disabled="saving" @click="load">{{
        translate("重新读取")
      }}</Button>
    </div>

    <div
      v-else
      class="overflow-x-auto rounded-[var(--radius-lg)] border border-[var(--border-default)]"
    >
      <div
        v-if="isNarrowViewport"
        class="grid grid-cols-[minmax(0,1fr)_28%_2.5rem] gap-2 bg-[var(--bg-inset)] py-2 pl-2 pr-1 text-xs font-semibold text-[var(--text-secondary)]"
      >
        <span>{{ translate("匹配值") }}</span>
        <span>{{ translate("备注") }}</span>
        <span class="text-center">{{ translate("操作") }}</span>
      </div>
      <div
        v-else
        class="hidden grid-cols-[180px_minmax(240px,1fr)_minmax(180px,0.7fr)_44px] gap-3 border-b border-[var(--border-default)] bg-[var(--bg-base)] px-3 py-2 text-xs text-[var(--text-secondary)] sm:grid"
      >
        <span>{{ translate("排除类型") }}</span
        ><span>{{ translate("匹配值") }}</span
        ><span>{{ translate("备注") }}</span
        ><span></span>
      </div>
      <div
        v-if="loading"
        class="py-10 text-center text-sm text-[var(--text-secondary)]"
      >
        {{ translate("加载中...") }}
      </div>
      <div
        v-else-if="!rules.length"
        class="py-10 text-center text-sm text-[var(--text-secondary)]"
      >
        {{ translate("暂无排除项，所有透明代理流量按现有规则处理。") }}
      </div>
      <div
        v-for="(rule, index) in rules"
        v-else
        :key="index"
        class="border-b border-[var(--border-default)] last:border-b-0"
        :class="
          isNarrowViewport
            ? 'grid grid-cols-[minmax(0,1fr)_28%_2.5rem] items-center gap-2 py-1 pl-2 pr-1 [overflow-wrap:anywhere]'
            : 'grid gap-2 p-3 sm:grid-cols-[180px_minmax(240px,1fr)_minmax(180px,0.7fr)_44px] sm:gap-3'
        "
      >
        <template v-if="isNarrowViewport">
          <div class="min-w-0 leading-5">
            <span class="block font-mono text-[13px] font-medium">{{
              rule.value
            }}</span>
            <span class="block text-xs text-[var(--text-secondary)]">{{
              typeLabel(rule.type)
            }}</span>
          </div>
          <span class="text-xs text-[var(--text-secondary)]">{{
            rule.remark || "—"
          }}</span>
        </template>
        <template v-else>
          <span class="self-center text-xs text-[var(--text-secondary)]">
            {{ typeLabel(rule.type) }}
          </span>
          <span
            class="min-w-0 self-center truncate font-mono text-xs"
            :title="rule.value"
          >
            {{ rule.value }}
          </span>
          <span
            class="min-w-0 self-center truncate text-xs text-[var(--text-secondary)]"
            :title="rule.remark || ''"
          >
            {{ rule.remark || "--" }}
          </span>
        </template>
        <button
          type="button"
          class="aw-action-button aw-action-danger justify-self-end"
          :class="{ 'size-10': isNarrowViewport }"
          :aria-label="`${translate('删除排除项')} ${rule.value}`"
          :title="translate('删除排除项')"
          :disabled="!canEdit"
          @click="removeRule(index)"
        >
          <Trash2 :size="14" />
        </button>
      </div>
    </div>

    <div class="mt-4 flex justify-end">
      <Button
        size="sm"
        :loading="saving"
        :disabled="!canEdit"
        @click="save()"
        >{{ translate("保存流量排除设置") }}</Button
      >
    </div>

    <Modal
      :open="addOpen"
      :title="translate('添加排除项')"
      size="sm"
      @close="addOpen = false"
    >
      <form class="space-y-4" @submit.prevent="addRule">
        <label class="block space-y-1.5">
          <span class="text-xs text-[var(--text-secondary)]">{{
            translate("排除类型")
          }}</span>
          <select v-model="draft.type" class="aw-input w-full">
            <option
              v-for="item in availableTypes"
              :key="item.value"
              :value="item.value"
            >
              {{ item.label }}
            </option>
          </select>
        </label>
        <label class="block space-y-1.5">
          <span class="text-xs text-[var(--text-secondary)]">{{
            translate("匹配值")
          }}</span>
          <input
            v-model="draft.value"
            class="aw-input w-full"
            :placeholder="placeholder(draft.type)"
            autofocus
          />
        </label>
        <label class="block space-y-1.5">
          <span class="text-xs text-[var(--text-secondary)]">{{
            translate("备注（可选）")
          }}</span>
          <input
            v-model="draft.remark"
            class="aw-input w-full"
            maxlength="200"
            :placeholder="translate('可留空')"
          />
        </label>
      </form>
      <template #footer>
        <Button @click="addOpen = false">{{ translate("取消") }}</Button>
        <Button variant="primary" @click="addRule">{{
          translate("添加")
        }}</Button>
      </template>
    </Modal>
  </section>
  <ConfirmDialog
    :open="confirmInterfaces"
    :title="translate('确认修改排除接口')"
    :message="translate('排除接口会改变设备防泄漏覆盖范围，请确认后保存。')"
    danger
    @cancel="confirmInterfaces = false"
    @confirm="save(true)"
  />
</template>
