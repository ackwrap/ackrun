<script setup lang="ts">
import CompactRow from "@/components/ui/CompactRow.vue";
import { reactive } from "vue";
import { translate } from "@/services/i18n";
import { hasNativeMobileShell } from "@/services/mobileBridge";
import { Edit, Eye, Globe, Plus, Trash2, Zap } from "lucide-vue-next";
import Pagination from "@/components/ui/Pagination.vue";
import { defaultFlag, getFlagImageURL } from "@/utils/nodeFlags";
import { subscriptionFilterLabel } from "./nodeGroupLabels";
import type { FacetItem, NodeGroup } from "./collectionTypes";
import { directNodeGroup } from "./collectionSources";

const props = defineProps<{
  groups: NodeGroup[];
  pagedGroups: NodeGroup[];
  selected: number[];
  subscriptions: FacetItem[];
  flags: Record<string, string>;
  page: number;
  pageSize: number;
  totalPages: number;
}>();
const emit = defineEmits<{
  "update:selected": [number[]];
  "update:page": [number];
  "update:pageSize": [number];
  create: [];
  quick: [];
  batchDelete: [];
  detail: [NodeGroup];
  edit: [NodeGroup];
  remove: [NodeGroup];
}>();

const useNativeEmoji = hasNativeMobileShell();
const failedFlags = reactive<Record<string, boolean>>({});

function toggleSelected(id: number) {
  emit(
    "update:selected",
    props.selected.includes(id)
      ? props.selected.filter((item) => item !== id)
      : [...props.selected, id],
  );
}

function togglePage() {
  const allSelected =
    props.pagedGroups.length > 0 &&
    props.pagedGroups.every((group) => props.selected.includes(group.id));
  emit(
    "update:selected",
    allSelected
      ? props.selected.filter(
          (id) => !props.pagedGroups.some((group) => group.id === id),
        )
      : [
          ...new Set([
            ...props.selected,
            ...props.pagedGroups.map((group) => group.id),
          ]),
        ],
  );
}
</script>

<template>
  <section class="space-y-4">
    <div class="flex flex-wrap justify-between gap-2">
      <p class="text-sm text-[var(--text-secondary)]">
        {{
          translate(
            "默认按地域自动分组，新增节点、导入和订阅更新后自动归组；支持自定义节点组",
          )
        }}
      </p>
      <div class="flex flex-wrap gap-2">
        <button
          v-if="selected.length"
          class="aw-action-button"
          @click="emit('batchDelete')"
        >
          <Trash2 :size="14" />{{ translate("批量删除") }}
        </button>
        <button class="aw-action-button" @click="emit('quick')">
          <Zap :size="14" />{{ translate("智能快速配置") }}
        </button>
        <button class="aw-action-button" @click="emit('create')">
          <Plus :size="14" />{{ translate("新增节点组") }}
        </button>
      </div>
    </div>
    <div
      class="aw-mobile-table-wrap overflow-x-auto border border-[var(--border-default)]"
    >
      <table
        class="aw-data-table aw-fold-table aw-with-lead aw-with-metric min-w-[1120px]"
      >
        <thead>
          <tr>
            <th class="aw-mobile-selection">
              <input
                type="checkbox"
                :aria-label="translate('选择当前页')"
                :checked="
                  pagedGroups.length > 0 &&
                  pagedGroups.every((group) => selected.includes(group.id))
                "
                @change="togglePage"
              />
            </th>
            <th class="aw-mobile-name">{{ translate("名称") }}</th>
            <th
              v-for="column in [
                translate('类型'),
                translate('协议限制'),
                translate('订阅限制'),
                translate('包含关键词'),
                translate('排除关键词'),
              ]"
              :key="column"
            >
              {{ column }}
            </th>
            <th class="aw-mobile-metric">{{ translate("匹配节点") }}</th>
            <th class="aw-mobile-status">{{ translate("状态") }}</th>
            <th>{{ translate("操作") }}</th>
          </tr>
        </thead>
        <tbody>
          <CompactRow :label="directNodeGroup.name">
            <td class="aw-mobile-selection">
              <input
                type="checkbox"
                disabled
                :aria-label="translate('全球直连为固定内置组，不能批量删除')"
              />
            </td>
            <td class="aw-mobile-name">
              <Globe :size="16" class="mr-2 inline" />{{ directNodeGroup.name }}
              <small class="ml-2 text-[var(--text-tertiary)]">{{
                translate("内置")
              }}</small>
            </td>
            <td :data-label="translate('类型')">{{ translate("直连") }}</td>
            <td
              :data-label="translate('节点筛选')"
              colspan="4"
              class="text-[var(--text-secondary)]"
            >
              {{
                translate(
                  "固定 DIRECT 出站，不经过代理，不参与节点筛选或自动测速",
                )
              }}
            </td>
            <td class="aw-mobile-metric">—</td>
            <td class="aw-mobile-status">{{ translate("始终启用") }}</td>
            <td class="aw-mobile-actions text-[var(--text-tertiary)]">
              {{ translate("固定内置组") }}
            </td>
          </CompactRow>
          <CompactRow
            v-for="group in pagedGroups"
            :key="group.id"
            :label="group.name"
            :data-selected="selected.includes(group.id)"
          >
            <td class="aw-mobile-selection">
              <input
                type="checkbox"
                :checked="selected.includes(group.id)"
                :aria-label="translate('选择 {0}', group.name)"
                @change="toggleSelected(group.id)"
              />
            </td>
            <td class="aw-mobile-name">
              <span
                v-if="
                  useNativeEmoji ||
                  failedFlags[flags[String(group.id)] || defaultFlag]
                "
                class="mr-2 inline-flex h-4 w-4 items-center justify-center text-[15px] leading-none"
                aria-hidden="true"
                >{{ flags[String(group.id)] || defaultFlag }}</span
              >
              <img
                v-else
                :src="getFlagImageURL(flags[String(group.id)] || defaultFlag)"
                :alt="flags[String(group.id)] || defaultFlag"
                class="mr-2 inline h-4 w-4"
                @error="
                  failedFlags[flags[String(group.id)] || defaultFlag] = true
                "
              />{{ group.name }}
            </td>
            <td :data-label="translate('类型')">
              {{
                group.type === "urltest" ? translate("自动") : translate("手动")
              }}
            </td>
            <td :data-label="translate('协议限制')">
              {{ group.filter_protocols || translate("全部") }}
            </td>
            <td :data-label="translate('订阅限制')">
              {{
                subscriptionFilterLabel(
                  group.filter_subscriptions,
                  subscriptions,
                )
              }}
            </td>
            <td :data-label="translate('包含关键词')">
              {{ group.filter_include || "-" }}
            </td>
            <td :data-label="translate('排除关键词')">
              {{ group.filter_exclude || "-" }}
            </td>
            <td class="aw-mobile-metric">
              {{ group.matched_node_count || 0 }} {{ translate("个") }}
            </td>
            <td class="aw-mobile-status">
              {{ group.enabled ? translate("启用") : translate("停用") }}
            </td>
            <td class="aw-mobile-actions">
              <div class="flex flex-wrap gap-2">
                <button @click="emit('detail', group)">
                  <Eye :size="12" class="inline" />{{ translate("详情") }}
                </button>
                <button @click="emit('edit', group)">
                  <Edit :size="12" class="inline" />{{ translate("编辑") }}
                </button>
                <button @click="emit('remove', group)">
                  <Trash2 :size="12" class="inline" />{{ translate("删除") }}
                </button>
              </div>
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>
    <Pagination
      :total="groups.length"
      :page="page"
      :page-size="pageSize"
      :total-pages="totalPages"
      @page-change="emit('update:page', $event)"
      @page-size-change="emit('update:pageSize', $event)"
    />
  </section>
</template>
