<script setup lang="ts">
import CompactRow from "@/components/ui/CompactRow.vue";
import { translate } from "@/services/i18n";
import { ref, watch } from "vue";
import { Check } from "lucide-vue-next";
import Modal from "@/components/ui/Modal.vue";
import NodeFlagName from "@/components/NodeFlagName.vue";
import { api } from "@/services/api";
import type { NodeItem } from "@/services/types";

const props = defineProps<{
  open: boolean;
  selected: string[];
  single?: boolean;
}>();
const emit = defineEmits<{
  close: [];
  "update:selected": [string[]];
  error: [string];
}>();
const nodes = ref<NodeItem[]>([]);
const keyword = ref("");
const loading = ref(false);
const flags = ref<Record<string, string>>({});

async function load() {
  loading.value = true;
  try {
    nodes.value = (
      await api.getNodes({ enabled: true, limit: 1000, keyword: keyword.value })
    ).items;
    const inferred = await api.inferNodeFlags(
      nodes.value.map((node) => ({
        key: node.uid,
        name: node.name,
        server: node.server,
      })),
    );
    flags.value = Object.fromEntries(
      inferred.items.map((item) => [item.key, item.flag]),
    );
  } catch (error) {
    emit(
      "error",
      translate(
        "加载节点失败: {0}",
        error instanceof Error ? error.message : "请求失败",
      ),
    );
  } finally {
    loading.value = false;
  }
}

function toggle(uid: string) {
  if (props.single) {
    emit("update:selected", [uid]);
    return;
  }
  emit(
    "update:selected",
    props.selected.includes(uid)
      ? props.selected.filter((item) => item !== uid)
      : [...props.selected, uid],
  );
}

function selectAndClose(uid: string) {
  emit("update:selected", [uid]);
  emit("close");
}

watch(
  () => props.open,
  (open) => {
    if (open) void load();
  },
  { immediate: true },
);
</script>

<template>
  <Modal
    :open="open"
    :title="translate('手动选择节点')"
    size="xl"
    @close="emit('close')"
  >
    <div class="mb-3 flex gap-2">
      <input
        v-model="keyword"
        class="aw-input min-w-0 flex-1"
        :placeholder="translate('搜索节点名称')"
        @keyup.enter="load"
      />
      <button class="aw-action-button" @click="load">
        {{ translate("搜索") }}
      </button>
    </div>
    <div class="aw-mobile-table-wrap max-h-[55vh] overflow-auto">
      <table
        class="aw-data-table aw-fold-table aw-with-lead aw-with-metric min-w-[820px]"
      >
        <thead>
          <tr>
            <th class="aw-mobile-selection">{{ translate("选择") }}</th>
            <th class="aw-mobile-name">{{ translate("节点名称") }}</th>
            <th>{{ translate("协议") }}</th>
            <th>{{ translate("订阅来源") }}</th>
            <th class="aw-mobile-metric">{{ translate("延迟") }}</th>
            <th :class="{ 'aw-mobile-status': !single }">
              {{ translate("状态") }}
            </th>
            <th v-if="single" class="aw-mobile-status text-right">
              {{ translate("操作") }}
            </th>
          </tr>
        </thead>
        <tbody>
          <tr v-if="loading">
            <td :colspan="single ? 7 : 6" class="py-10 text-center">
              {{ translate("加载中...") }}
            </td>
          </tr>
          <tr v-else-if="!nodes.length">
            <td :colspan="single ? 7 : 6" class="py-10 text-center">
              {{ translate("没有匹配的节点") }}
            </td>
          </tr>
          <CompactRow
            v-for="node in nodes"
            v-else
            :key="node.id"
            :label="node.name"
            :data-selected="selected.includes(node.uid)"
          >
            <td class="aw-mobile-selection">
              <input
                :type="single ? 'radio' : 'checkbox'"
                :checked="selected.includes(node.uid)"
                :aria-label="translate('选择 {0}', node.name)"
                @change="toggle(node.uid)"
              />
            </td>
            <td class="aw-mobile-name">
              <NodeFlagName :name="node.name" :flag="flags[node.uid]" />
              <small class="aw-row-subtitle"
                >{{ node.type }} ·
                {{ node.subscription_name || node.subscription_id }}</small
              >
            </td>
            <td :data-label="translate('协议')">{{ node.type }}</td>
            <td :data-label="translate('订阅来源')">
              {{ node.subscription_name }}
            </td>
            <td class="aw-mobile-metric">
              {{ node.latency_ms || "-" }}
            </td>
            <td
              :class="{ 'aw-mobile-status': !single }"
              :data-label="translate('状态')"
            >
              {{ node.status }}
            </td>
            <td v-if="single" class="aw-mobile-status text-right">
              <button
                type="button"
                class="aw-action-button"
                @click="selectAndClose(node.uid)"
              >
                <Check :size="13" />{{ translate("选择") }}
              </button>
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>
  </Modal>
</template>
