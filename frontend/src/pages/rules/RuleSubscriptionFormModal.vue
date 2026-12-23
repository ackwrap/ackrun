<script setup lang="ts">
import { translate } from "@/services/i18n";
import { watch } from "vue";
import { Link2 } from "lucide-vue-next";
import Modal from "@/components/ui/Modal.vue";
import { MobileTimePicker } from "@/components/ui/mobilePickers";
import type { RouteRuleSubscriptionRequest } from "@/services/types";

defineProps<{ editing: boolean; saving: boolean }>();
const form = defineModel<RouteRuleSubscriptionRequest>("form", {
  required: true,
});
const generate = defineModel<boolean>("generate", { required: true });
const referenceOutbound = defineModel<string>("referenceOutbound", {
  required: true,
});

const emit = defineEmits<{
  close: [];
  save: [];
}>();

watch(
  () => form.value.sync_mode,
  (mode) => {
    if (mode !== "off" && !form.value.sync_time) {
      form.value.sync_time = "03:30:00";
    }
  },
  { immediate: true },
);

function submit() {
  if (form.value.sync_mode !== "off" && !form.value.sync_time) {
    form.value.sync_time = "03:30:00";
  }
  emit("save");
}
</script>

<template>
  <Modal
    :open="true"
    :title="editing ? translate('编辑规则订阅') : translate('新增规则订阅')"
    size="lg"
    :closable="!saving"
    @close="$emit('close')"
  >
    <fieldset class="grid min-w-0 gap-3 sm:grid-cols-2" :disabled="saving">
      <label class="text-xs">
        {{ translate("名称") }}
        <input v-model="form.name" :placeholder="translate('订阅名称')" />
      </label>
      <label class="text-xs">
        {{ translate("规则集 Tag") }}
        <input v-model="form.tag" :placeholder="translate('例如 private')" />
      </label>
      <label class="text-xs sm:col-span-2">
        {{ translate("下载地址") }}
        <input v-model="form.url" placeholder="https://..." />
      </label>
      <label class="text-xs">
        {{ translate("格式") }}
        <select v-model="form.format">
          <option
            v-for="item in ['auto', 'binary', 'source', 'clash']"
            :key="item"
          >
            {{ item }}
          </option>
        </select>
      </label>
      <label class="text-xs">
        {{ translate("同步周期") }}
        <select v-model="form.sync_mode">
          <option
            v-for="item in ['off', 'daily', 'weekly', 'monthly']"
            :key="item"
          >
            {{ item }}
          </option>
        </select>
      </label>
      <label class="text-xs">
        {{ translate("同步时间") }}
        <MobileTimePicker
          v-if="MobileTimePicker"
          :model-value="form.sync_time || '03:30:00'"
          seconds
          :disabled="form.sync_mode === 'off'"
          @update:model-value="form.sync_time = $event || '03:30:00'"
        />
        <input
          v-else
          v-model="form.sync_time"
          type="time"
          step="1"
          :disabled="form.sync_mode === 'off'"
        />
      </label>
      <label class="text-xs">
        {{ translate("星期 / 日期") }}
        <input v-model.number="form.sync_weekday" type="number" />
      </label>
    </fieldset>

    <fieldset
      :disabled="saving"
      class="mt-4 flex min-w-0 flex-wrap items-center gap-x-5 gap-y-2 text-xs"
    >
      <label class="flex items-center gap-2">
        <input v-model="form.enabled" type="checkbox" />{{ translate("启用") }}
      </label>
      <label class="flex items-center gap-2">
        <input v-model="form.use_proxy" type="checkbox" />{{
          translate("下载走代理")
        }}
      </label>
      <label v-if="!editing" class="flex items-center gap-2">
        <input v-model="generate" type="checkbox" />{{
          translate("同时生成引用规则")
        }}
      </label>
      <label v-if="!editing" class="flex items-center gap-2">
        {{ translate("引用动作") }}
        <select v-model="referenceOutbound" class="!mt-0 !w-28">
          <option
            v-for="item in ['proxy', 'direct', 'bypass', 'block']"
            :key="item"
          >
            {{ item }}
          </option>
        </select>
      </label>
    </fieldset>
    <template #footer>
      <button
        class="aw-action-button aw-action-neutral"
        :disabled="saving"
        @click="$emit('close')"
      >
        {{ translate("取消") }}
      </button>
      <button
        class="aw-action-button aw-action-success"
        :disabled="saving"
        @click="submit"
      >
        <Link2 :size="13" />{{ editing ? translate("更新") : translate("添加")
        }}{{ translate("订阅") }}
      </button>
    </template>
  </Modal>
</template>
