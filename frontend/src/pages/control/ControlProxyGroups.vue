<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, nextTick, ref, watch } from "vue";
import { Check, ChevronRight, Layers, Search, X } from "lucide-vue-next";
import CreamSticker from "@/components/ui/CreamSticker.vue";
import Modal from "@/components/ui/Modal.vue";
import { getClashClient, type ProxyMap } from "@/services/clash";
import {
  activityInitial,
  isProxyGroup,
  resolveProxyName,
} from "@/utils/controlActivity";
import { proxyGroupFlagStyle, proxyGroupRegion } from "@/utils/proxyGroupFlags";

const props = defineProps<{
  isRunning: boolean;
  proxies: ProxyMap | null;
  error: string;
}>();
const emit = defineEmits<{
  refresh: [];
  notify: [message: string, type: "success" | "error" | "info"];
}>();
const groups = computed(() =>
  Object.values(props.proxies || {})
    .filter(isProxyGroup)
    .map((group) => ({ ...group, region: proxyGroupRegion(group.name) })),
);
const groupSearch = ref("");
const groupSearchOpen = ref(false);
const groupSearchInput = ref<HTMLInputElement | null>(null);
const groupSearchToggle = ref<HTMLButtonElement | null>(null);
const filteredGroups = computed(() => {
  const keyword = groupSearch.value.trim().toLowerCase();
  return groups.value.filter((group) =>
    group.name.toLowerCase().includes(keyword),
  );
});
const selectedName = ref("");
const search = ref("");
const saving = ref("");
const saveError = ref("");
const selectedGroup = computed(() =>
  groups.value.find((group) => group.name === selectedName.value),
);
const manual = computed(
  () => selectedGroup.value?.type.toLowerCase() === "selector",
);
const options = computed(() =>
  (selectedGroup.value?.all || []).filter((name) =>
    `${name} ${resolveProxyName(name, props.proxies || {})}`
      .toLowerCase()
      .includes(search.value.toLowerCase()),
  ),
);
const currentNode = (name: string) =>
  resolveProxyName(name, props.proxies || {});
function closeGroupSearch() {
  groupSearchOpen.value = false;
  groupSearch.value = "";
  groupSearchToggle.value?.focus();
}
async function toggleGroupSearch() {
  if (groupSearchOpen.value) {
    closeGroupSearch();
    return;
  }
  groupSearchOpen.value = true;
  await nextTick();
  groupSearchInput.value?.focus();
}
function openGroup(name: string) {
  selectedName.value = name;
  search.value = "";
  saveError.value = "";
}
async function selectNode(name: string) {
  const group = selectedGroup.value;
  if (!group || !manual.value || saving.value || !props.isRunning) return;
  if (group.now === name) {
    selectedName.value = "";
    return;
  }
  saving.value = name;
  saveError.value = "";
  try {
    await getClashClient().selectProxy(group.name, name);
    selectedName.value = "";
    emit("notify", translate("{0} 已切换节点", group.name), "success");
    emit("refresh");
  } catch (error: any) {
    saveError.value = translate("切换失败: {0}", error.message);
  } finally {
    saving.value = "";
  }
}
watch(
  () => props.isRunning,
  (running) => {
    if (!running) selectedName.value = "";
  },
);
</script>

<template>
  <section
    class="aw-card aw-cream-card flex h-[320px] min-w-0 flex-col rounded-[var(--radius-xl)] bg-[var(--bg-surface)] p-4"
    :aria-label="translate('策略组')"
  >
    <div
      class="aw-cream-card-heading mb-3 flex h-8 shrink-0 items-center justify-between gap-2"
    >
      <h2 class="flex shrink-0 items-center gap-2 text-xs font-semibold">
        <Layers :size="16" class="text-[var(--text-secondary)]" />{{
          translate("策略组")
        }}<span
          class="rounded-full bg-[var(--bg-inset)] px-2 py-0.5 text-[11px] tabular-nums text-[var(--text-secondary)]"
          >{{ proxies ? groups.length : "—" }}</span
        >
        <CreamSticker kind="bag" class="aw-policy-bag" />
      </h2>
      <div class="flex min-w-0 flex-1 items-center justify-end gap-2">
        <button
          v-if="error"
          class="text-xs text-[var(--color-primary)]"
          @click="emit('refresh')"
        >
          {{ translate("重试") }}
        </button>
        <input
          v-if="groupSearchOpen"
          id="control-proxy-group-search"
          ref="groupSearchInput"
          v-model="groupSearch"
          type="search"
          class="h-8 w-full min-w-0 max-w-48"
          :placeholder="translate('搜索策略组')"
          :aria-label="translate('按名称筛选策略组')"
          @keydown.esc.stop="closeGroupSearch"
        />
        <button
          ref="groupSearchToggle"
          type="button"
          class="focus-ring flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-[var(--text-secondary)] transition-colors hover:bg-[var(--button-secondary-hover)]"
          :aria-label="
            groupSearchOpen
              ? translate('收起策略组搜索')
              : translate('搜索策略组')
          "
          :title="
            groupSearchOpen
              ? translate('收起策略组搜索')
              : translate('搜索策略组')
          "
          :aria-expanded="groupSearchOpen"
          aria-controls="control-proxy-group-search"
          @click="toggleGroupSearch"
        >
          <X v-if="groupSearchOpen" :size="16" />
          <Search v-else :size="16" />
        </button>
      </div>
    </div>
    <div
      v-if="error"
      role="alert"
      class="mb-2 rounded-[var(--radius-md)] bg-[var(--color-error-bg)] p-2 text-xs text-[var(--color-error)]"
    >
      {{ error }}
    </div>
    <div class="min-h-0 flex-1 space-y-2 overflow-y-auto">
      <button
        v-for="(group, index) in filteredGroups"
        :key="group.name"
        class="aw-proxy-group focus-ring flex w-full min-w-0 items-center gap-3 rounded-[var(--radius-lg)] bg-[var(--bg-inset)] px-3 py-2.5 text-left transition-colors hover:bg-[var(--button-secondary-hover)]"
        :aria-label="translate('查看策略组 {0}', group.name)"
        :data-direct="group.now?.toLowerCase() === 'direct'"
        @click="openGroup(group.name)"
      >
        <span
          class="flex size-8 shrink-0 items-center justify-center"
          aria-hidden="true"
        >
          <span
            v-if="group.region"
            class="aw-proxy-flag size-6 shrink-0"
            :data-region="group.region"
            :style="proxyGroupFlagStyle(group.region)"
          />
          <span
            v-else
            class="aw-proxy-initial grid size-6 place-items-center rounded-[var(--radius-md)] bg-[var(--button-secondary-bg)] text-xs font-bold text-[var(--text-secondary)]"
          >
            {{ activityInitial(group.name) }}
          </span>
        </span>
        <span class="min-w-0 flex-1"
          ><span class="block truncate text-sm font-semibold">{{
            group.name
          }}</span
          ><span
            class="mt-0.5 block truncate text-xs text-[var(--text-secondary)]"
            :title="currentNode(group.now)"
            >{{ currentNode(group.now) || translate("尚未选择节点") }}</span
          ></span
        >
        <CreamSticker
          :kind="index % 3 === 0 ? 'panda' : 'koala'"
          class="aw-policy-animal"
        />
        <ChevronRight :size="15" class="shrink-0 text-[var(--text-tertiary)]" />
      </button>
      <div
        v-if="!filteredGroups.length"
        class="flex h-full min-h-36 items-center justify-center text-xs text-[var(--text-tertiary)]"
      >
        {{
          !isRunning
            ? translate("核心未运行")
            : error
              ? translate("策略组暂不可用")
              : groups.length
                ? translate("没有匹配的策略组")
                : proxies
                  ? translate("当前配置暂无策略组")
                  : translate("正在读取策略组…")
        }}
      </div>
    </div>
    <Modal
      :open="!!selectedName"
      :title="selectedName"
      size="md"
      :closable="!saving"
      :close-on-backdrop="!saving"
      @close="selectedName = ''"
    >
      <input
        v-model="search"
        type="search"
        class="mb-3 w-full"
        :placeholder="translate('搜索节点')"
        :aria-label="translate('搜索策略组节点')"
      />
      <p v-if="!manual" class="mb-3 text-xs text-[var(--text-secondary)]">
        {{ translate("该策略组自动选择节点。") }}
      </p>
      <div
        v-if="saveError"
        role="alert"
        class="mb-3 rounded-[var(--radius-md)] bg-[var(--color-error-bg)] p-3 text-xs text-[var(--color-error)]"
      >
        {{ saveError }}
      </div>
      <div class="max-h-96 space-y-2 overflow-y-auto">
        <div
          v-for="name in options"
          :key="name"
          class="flex min-w-0 items-center gap-3 rounded-[var(--radius-md)] bg-[var(--bg-inset)] p-3"
        >
          <Check
            v-if="selectedGroup?.now === name"
            :size="16"
            class="shrink-0 text-[var(--color-primary)]"
          />
          <span v-else class="w-4 shrink-0" />
          <span class="min-w-0 flex-1"
            ><span class="block truncate text-sm" :title="name">{{ name }}</span
            ><span
              v-if="currentNode(name) !== name"
              class="mt-1 block truncate text-xs text-[var(--text-secondary)]"
              >{{ currentNode(name) }}</span
            ></span
          >
          <button
            v-if="manual"
            class="aw-action-button shrink-0"
            :disabled="!!saving || !isRunning"
            @click="selectNode(name)"
          >
            {{
              saving === name
                ? translate("切换中…")
                : selectedGroup?.now === name
                  ? translate("当前")
                  : translate("选择")
            }}
          </button>
        </div>
        <p
          v-if="!options.length"
          class="py-8 text-center text-xs text-[var(--text-tertiary)]"
        >
          {{
            selectedGroup
              ? translate("没有匹配的节点")
              : translate("该策略组已不在当前配置中")
          }}
        </p>
      </div>
    </Modal>
  </section>
</template>
