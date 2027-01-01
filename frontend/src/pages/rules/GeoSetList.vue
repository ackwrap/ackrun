<script setup lang="ts">
import { RefreshCw } from "lucide-vue-next";
import { displayLocale, translate } from "@/services/i18n";
import type { GeoRuleSet } from "@/services/types";
import { pendingSet, failedSet, setStatus } from "./geoRuleSets";
defineProps<{ sets: GeoRuleSet[] }>();
defineEmits<{ refresh: [GeoRuleSet] }>();
</script>
<template>
  <ul class="max-h-72 min-w-0 overflow-y-auto">
    <li
      v-for="r in sets"
      :key="r.tag"
      class="flex items-center gap-2 border-t border-[var(--border-light)] py-2 text-xs"
    >
      <div class="min-w-0 flex-1">
        <div class="break-all font-medium">{{ r.tag }}</div>
        <div class="mt-1 text-[var(--text-secondary)]">
          {{ translate("引用") }} {{ r.references
          }}<template v-if="r.updated_at">
            ·
            {{
              new Date(r.updated_at).toLocaleString(displayLocale, {
                month: "2-digit",
                day: "2-digit",
                hour: "2-digit",
                minute: "2-digit",
                hourCycle: "h23",
              })
            }}</template
          >
        </div>
      </div>
      <span
        class="max-w-[42%]"
        :class="
          failedSet(r)
            ? 'text-[var(--color-error)]'
            : 'text-[var(--text-secondary)]'
        "
        >{{ setStatus(r) }}</span
      >
      <button
        type="button"
        class="aw-action-button aw-action-neutral"
        :aria-label="
          (failedSet(r) ? translate('重试') : translate('更新')) + ' ' + r.tag
        "
        :disabled="pendingSet(r)"
        @click="$emit('refresh', r)"
      >
        <RefreshCw :size="14" />
      </button>
    </li>
  </ul>
</template>
