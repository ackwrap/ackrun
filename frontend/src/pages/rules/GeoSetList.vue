<script setup lang="ts">
import { computed } from "vue";
import { RefreshCw } from "lucide-vue-next";
import { useNarrowViewport } from "@/composables/useNarrowViewport";
import { displayLocale, translate } from "@/services/i18n";
import type { GeoRuleSet, RouteRule } from "@/services/types";
import { pendingSet, failedSet, setStatus } from "./geoRuleSets";
const props = defineProps<{ sets: GeoRuleSet[]; rules?: RouteRule[] }>();
defineEmits<{ refresh: [GeoRuleSet] }>();
const narrow = useNarrowViewport("(max-width: 959px)");
const wide = computed(() => !!props.rules && !narrow.value);
const names = computed(() => new Map(props.rules?.map((r) => [r.id, r.name])));
function references(r: GeoRuleSet) {
  if (!props.rules) return translate("引用") + " " + r.references;
  const ids = r.rule_ids ?? [];
  const labels = ids.map((id) => names.value.get(id) || "#" + id);
  const dns = r.references - ids.length;
  if (dns > 0) labels.push(dns === 1 ? "DNS" : "DNS × " + dns);
  return labels.join(" · ");
}
function updated(ms?: number) {
  if (!ms) return "—";
  return new Date(ms).toLocaleString(displayLocale.value, {
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  });
}
</script>
<template>
  <div :class="rules ? 'aw-data-table-wrap' : 'max-h-72 overflow-y-auto'">
    <table class="aw-data-table table-fixed">
      <thead v-if="wide">
        <tr>
          <th>{{ translate("分类") }}</th>
          <th>{{ translate("引用规则") }}</th>
          <th class="w-36">{{ translate("更新时间") }}</th>
          <th class="w-36">{{ translate("状态") }}</th>
          <th class="w-20">{{ translate("操作") }}</th>
        </tr>
      </thead>
      <tbody>
        <tr v-for="r in sets" :key="r.tag">
          <td class="[overflow-wrap:anywhere]">
            <div class="font-medium text-[var(--text-primary)]">
              {{ r.tag }}
            </div>
            <div v-if="!wide" class="mt-1 text-[var(--text-secondary)]">
              {{ references(r) }}
              <template v-if="r.updated_at">
                · {{ updated(r.updated_at) }}</template
              >
            </div>
          </td>
          <template v-if="wide">
            <td class="truncate" :title="references(r)">{{ references(r) }}</td>
            <td>{{ updated(r.updated_at) }}</td>
          </template>
          <td
            :class="[
              !wide && 'w-[30%] text-right',
              failedSet(r)
                ? 'text-[var(--color-error)]'
                : pendingSet(r)
                  ? 'text-[var(--color-primary)]'
                  : 'text-[var(--color-success)]',
            ]"
          >
            {{ setStatus(r) }}
          </td>
          <td :class="{ 'w-14': !wide }">
            <button
              type="button"
              class="aw-action-button aw-action-neutral"
              :aria-label="
                (failedSet(r) ? translate('重试') : translate('更新')) +
                ' ' +
                r.tag
              "
              :title="failedSet(r) ? translate('重试') : translate('更新')"
              :disabled="pendingSet(r)"
              @click="$emit('refresh', r)"
            >
              <RefreshCw :size="14" />
            </button>
          </td>
        </tr>
      </tbody>
    </table>
  </div>
</template>
