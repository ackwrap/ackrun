<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed } from "vue";
import { mobilePickerLabel } from "./mobilePickers";
const p = withDefaults(
  defineProps<{
    total: number;
    page: number;
    pageSize: number;
    totalPages: number;
    pageSizeOptions?: number[];
  }>(),
  { pageSizeOptions: () => [10, 25, 50, 100] },
);
const emit = defineEmits<{ pageChange: [number]; pageSizeChange: [number] }>();
const start = computed(() => (p.total ? (p.page - 1) * p.pageSize + 1 : 0));
</script>
<template>
  <div
    class="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-md border border-[var(--border-default)] px-3 py-3 text-sm"
  >
    <span
      >{{ translate("显示") }} {{ start }}-{{
        Math.min(total, page * pageSize)
      }}
      {{ translate("/ 共") }} {{ total }} {{ translate("条") }}</span
    >
    <div class="flex flex-wrap items-center gap-2">
      <select
        :aria-label="mobilePickerLabel('每页条数')"
        :value="pageSize"
        @change="
          emit('pageChange', 1);
          emit(
            'pageSizeChange',
            Number(($event.target as HTMLSelectElement).value),
          );
        "
      >
        <option v-for="n in pageSizeOptions" :key="n" :value="n">
          {{ n }}
        </option></select
      ><button :disabled="page <= 1" @click="emit('pageChange', page - 1)">
        {{ translate("上一页") }}</button
      ><span
        >{{ translate("第") }} {{ page }} / {{ totalPages }}
        {{ translate("页") }}</span
      ><button
        :disabled="page >= totalPages"
        @click="emit('pageChange', page + 1)"
      >
        {{ translate("下一页") }}
      </button>
    </div>
  </div>
</template>
