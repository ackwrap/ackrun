<script setup lang="ts">
import { ref, watch } from "vue";
import { ChevronDown, Star } from "lucide-vue-next";
import NodeFlagName from "@/components/NodeFlagName.vue";
import { displayLocale, translate } from "@/services/i18n";
import type { NodeItem } from "@/services/types";

const props = defineProps<{
  nodes: NodeItem[];
  flags: Record<string, string>;
  loading: boolean;
  selected: Set<number>;
  tcping: Set<string>;
  subscriptionLabel: (id: number, name: string) => string;
}>();
defineEmits<{
  toggle: [id: number];
  toggleAll: [];
  ping: [uid: string];
  preferred: [node: NodeItem];
}>();

const expanded = ref<number | null>(null);
watch(
  () => props.nodes,
  () => (expanded.value = null),
);

function toggleRow(id: number) {
  expanded.value = expanded.value === id ? null : id;
}
</script>

<template>
  <div class="-mx-2">
    <table
      class="aw-data-table table-fixed"
      :aria-label="translate('节点列表')"
    >
      <colgroup>
        <col class="w-9" />
        <col />
        <col class="w-16" />
        <col class="w-20" />
      </colgroup>
      <thead class="z-10">
        <tr>
          <th class="p-0">
            <label class="grid h-10 place-items-center">
              <input
                type="checkbox"
                :aria-label="translate('选择当前页')"
                :disabled="!nodes.length"
                :checked="nodes.length > 0 && selected.size === nodes.length"
                :indeterminate="
                  selected.size > 0 && selected.size < nodes.length
                "
                @change="$emit('toggleAll')"
              />
            </label>
          </th>
          <th class="px-0">{{ translate("节点") }}</th>
          <th class="px-0 text-center">{{ translate("延迟") }}</th>
          <th class="px-0 text-center">{{ translate("操作") }}</th>
        </tr>
      </thead>
      <tbody>
        <tr v-if="!nodes.length">
          <td colspan="4" class="py-8 text-center">
            {{
              loading
                ? translate("加载中...")
                : translate("暂无节点，请先同步订阅。")
            }}
          </td>
        </tr>
        <template v-for="node in nodes" :key="node.id">
          <tr :data-selected="selected.has(node.id)">
            <td class="p-0">
              <label class="grid h-12 place-items-center">
                <input
                  type="checkbox"
                  :checked="selected.has(node.id)"
                  :aria-label="translate('选择 {0}', node.name)"
                  @change="$emit('toggle', node.id)"
                />
              </label>
            </td>
            <td class="p-0">
              <button
                class="focus-ring flex min-h-12 w-full flex-col justify-center gap-0.5 text-left"
                :aria-expanded="expanded === node.id"
                @click="toggleRow(node.id)"
              >
                <NodeFlagName
                  class="max-w-full text-[13px] font-semibold text-[var(--text-primary)]"
                  :name="node.name"
                  :flag="flags[node.id]"
                />
                <span
                  class="max-w-full"
                  :class="displayLocale === 'en' ? 'line-clamp-2' : 'truncate'"
                >
                  <span v-if="!node.enabled" class="text-[var(--color-error)]"
                    >{{ translate("已禁用") }} ·
                  </span>
                  {{ node.type }} ·
                  {{
                    subscriptionLabel(
                      node.subscription_id,
                      node.subscription_name,
                    )
                  }}
                </span>
              </button>
            </td>
            <td class="p-0">
              <button
                class="focus-ring min-h-11 w-full text-center font-medium tabular-nums"
                :class="
                  node.status === 'unavailable'
                    ? 'text-[var(--color-error)]'
                    : 'text-[var(--color-primary)]'
                "
                :aria-label="`${translate('节点测速')} ${node.name}`"
                :disabled="tcping.has(node.uid)"
                @click="$emit('ping', node.uid)"
              >
                {{
                  tcping.has(node.uid)
                    ? translate("测速中…")
                    : node.latency_ms > 0
                      ? `${node.latency_ms} ms`
                      : node.status === "unavailable"
                        ? translate("失败")
                        : translate("测速")
                }}
              </button>
            </td>
            <td class="p-0">
              <div class="flex">
                <button
                  class="focus-ring grid h-11 w-10 place-items-center"
                  :class="{ 'text-[var(--color-primary)]': node.preferred }"
                  :aria-label="`${translate('首选')} ${node.name}`"
                  :aria-pressed="node.preferred"
                  @click="$emit('preferred', node)"
                >
                  <Star
                    :size="17"
                    :fill="node.preferred ? 'currentColor' : 'none'"
                  />
                </button>
                <button
                  class="focus-ring grid h-11 w-10 place-items-center"
                  :aria-label="`${translate('节点操作')} ${node.name}`"
                  :aria-expanded="expanded === node.id"
                  @click="toggleRow(node.id)"
                >
                  <ChevronDown
                    :size="18"
                    :class="{ 'rotate-180': expanded === node.id }"
                  />
                </button>
              </div>
            </td>
          </tr>
          <tr v-if="expanded === node.id">
            <td colspan="4" class="bg-[var(--bg-subtle)] p-0">
              <slot :node="node" />
            </td>
          </tr>
        </template>
      </tbody>
    </table>
  </div>
</template>
