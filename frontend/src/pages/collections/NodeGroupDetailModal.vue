<script setup lang="ts">
import CompactRow from "@/components/ui/CompactRow.vue";
import { translate } from "@/services/i18n";
import { computed } from "vue";
import Modal from "@/components/ui/Modal.vue";
import NodeFlagName from "@/components/NodeFlagName.vue";
import { subscriptionFilterLabel } from "./nodeGroupLabels";

interface FacetItem {
  value: string;
  label: string;
  count: number;
}
interface Group {
  id: number;
  name: string;
  filter_protocols: string;
  filter_subscriptions: string;
  filter_include: string;
  filter_exclude: string;
}
interface Node {
  uid: string;
  name: string;
  type: string;
  subscription_id: number;
  subscription_name: string;
  latency_ms: number;
  status: string;
}
const props = defineProps<{
  group: Group;
  nodes: Node[];
  loading: boolean;
  subscriptions: FacetItem[];
  flags: Record<string, string>;
}>();
const emit = defineEmits<{ close: [] }>();
const subscriptionLabel = computed(() =>
  subscriptionFilterLabel(
    props.group.filter_subscriptions,
    props.subscriptions,
  ),
);
</script>

<template>
  <Modal
    :open="true"
    :title="translate('节点组详情：{0}', group.name)"
    size="xl"
    @close="emit('close')"
  >
    <p class="mb-4 text-sm text-[var(--text-secondary)]">
      {{ translate("当前匹配") }}
      {{ nodes.length }}
      {{ translate("个节点。排除关键词优先，随后包含关键词任意命中即加入。") }}
    </p>
    <div
      class="mb-4 grid gap-3 rounded-md border border-[var(--border-default)] bg-[var(--bg-secondary)] p-3 md:grid-cols-4"
    >
      <div>
        {{ translate("协议：")
        }}<b class="uppercase text-[var(--text-primary)]">{{
          group.filter_protocols || translate("全部")
        }}</b>
      </div>
      <div>
        {{ translate("订阅：")
        }}<b class="text-[var(--text-primary)]">{{ subscriptionLabel }}</b>
      </div>
      <div class="md:col-span-2">
        {{ translate("包含：")
        }}<b class="font-mono text-[var(--text-primary)]">{{
          group.filter_include || translate("无")
        }}</b>
      </div>
      <div class="md:col-span-4">
        {{ translate("排除：")
        }}<b class="font-mono text-[var(--text-primary)]">{{
          group.filter_exclude || translate("无")
        }}</b>
      </div>
    </div>
    <div class="aw-data-table-wrap aw-mobile-table-wrap max-h-[60vh]">
      <table class="aw-data-table aw-fold-table aw-with-metric min-w-[820px]">
        <thead>
          <tr>
            <th class="aw-mobile-name">{{ translate("节点名称") }}</th>
            <th>{{ translate("协议") }}</th>
            <th>{{ translate("订阅来源") }}</th>
            <th class="aw-mobile-metric">{{ translate("延迟") }}</th>
            <th class="aw-mobile-status">{{ translate("状态") }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-if="loading">
            <td colspan="5" class="py-10 text-center">
              {{ translate("加载中...") }}
            </td>
          </tr>
          <tr v-else-if="!nodes.length">
            <td colspan="5" class="py-10 text-center">
              {{ translate("没有匹配到节点") }}
            </td>
          </tr>
          <CompactRow
            v-for="node in nodes"
            v-else
            :key="`${node.subscription_id}:${node.uid}`"
            :label="node.name"
          >
            <td class="aw-mobile-name max-w-[420px] truncate font-medium">
              <NodeFlagName :name="node.name" :flag="flags[node.uid]" />
              <small class="aw-row-subtitle"
                >{{ node.type }} ·
                {{ node.subscription_name || node.subscription_id }}</small
              >
            </td>
            <td :data-label="translate('协议')" class="uppercase">
              {{ node.type }}
            </td>
            <td :data-label="translate('订阅来源')">
              {{
                node.subscription_name ||
                translate("订阅 {0}", node.subscription_id)
              }}
            </td>
            <td class="aw-mobile-metric">
              {{ node.latency_ms > 0 ? `${node.latency_ms} ms` : "-" }}
            </td>
            <td class="aw-mobile-status">
              {{ node.status || "unknown" }}
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>
  </Modal>
</template>
