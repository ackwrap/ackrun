<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onBeforeUnmount, ref } from "vue";
import { Clock3 } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import Modal from "@/components/ui/Modal.vue";
import { MobileTimePicker } from "@/components/ui/mobilePickers";
import { api } from "@/services/api";
import type { CoreRestartSettings } from "@/services/types";

const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();
const open = ref(false),
  saving = ref(false),
  loading = ref(false),
  loaded = ref(false),
  error = ref(""),
  settings = ref<CoreRestartSettings>({
    mode: "daily",
    time: "04:00:00",
    weekday: 1,
  }),
  form = ref<CoreRestartSettings>({
    mode: "daily",
    time: "04:00",
    weekday: 1,
  });
const weekdayOptions = [
  [1, translate("周一")],
  [2, translate("周二")],
  [3, translate("周三")],
  [4, translate("周四")],
  [5, translate("周五")],
  [6, translate("周六")],
  [0, translate("周日")],
] as const;
const summary = computed(() => {
  if (settings.value.mode === "off") return translate("定时重启已关闭");
  const time = settings.value.time.slice(0, 5);
  if (settings.value.mode === "weekly") {
    const weekday =
      weekdayOptions.find((item) => item[0] === settings.value.weekday)?.[1] ||
      translate("每周");
    return translate("{0} {1} 重启", weekday, time);
  }
  return translate("每天 {0} 重启", time);
});

let disposed = false;
onBeforeUnmount(() => {
  disposed = true;
});

async function show() {
  if (loading.value || saving.value) return;
  open.value = true;
  loading.value = true;
  loaded.value = false;
  error.value = "";
  try {
    const value = await api.getCoreRestartSettings();
    if (disposed) return;
    settings.value = value;
    form.value = { ...value, time: value.time.slice(0, 5) };
    loaded.value = true;
  } catch (cause: any) {
    if (!disposed)
      error.value = translate("加载定时重启设置失败: {0}", cause.message);
  } finally {
    loading.value = false;
  }
}

async function save() {
  if (saving.value || loading.value || !loaded.value) return;
  if (form.value.mode !== "off" && !form.value.time) {
    emit("notify", translate("请选择定时重启时间"), "error");
    return;
  }
  saving.value = true;
  try {
    const value = await api.updateCoreRestartSettings({
      ...form.value,
      time: form.value.time || settings.value.time,
    });
    if (disposed) return;
    settings.value = value;
    open.value = false;
    emit("notify", translate("定时重启设置已保存：{0}", summary.value));
  } catch (error: any) {
    emit(
      "notify",
      translate("保存定时重启设置失败: {0}", error.message),
      "error",
    );
  } finally {
    saving.value = false;
  }
}

defineExpose({ show });
</script>

<template>
  <Button
    class="aw-core-inline-command"
    size="sm"
    :title="loaded ? summary : translate('设置核心定时重启时间')"
    @click="show"
  >
    <Clock3 :size="14" aria-hidden="true" />{{ translate("定时重启") }}
  </Button>
  <Modal
    :open="open"
    :title="translate('核心定时重启')"
    size="md"
    :closable="!saving"
    @close="open = false"
  >
    <p
      v-if="loading"
      role="status"
      class="text-sm text-[var(--text-secondary)]"
    >
      {{ translate("正在读取定时重启设置…") }}
    </p>
    <div v-else-if="error" role="alert" class="space-y-3">
      <p class="text-sm text-[var(--color-error)]">{{ error }}</p>
      <Button size="sm" @click="show">{{ translate("重新加载") }}</Button>
    </div>
    <fieldset
      v-else
      :disabled="saving || !loaded"
      class="grid gap-4 sm:grid-cols-3"
    >
      <label class="text-sm">
        {{ translate("周期") }}
        <select v-model="form.mode" class="aw-input mt-1 w-full">
          <option value="off">{{ translate("关闭定时重启") }}</option>
          <option value="daily">{{ translate("每天") }}</option>
          <option value="weekly">{{ translate("每周") }}</option>
        </select>
      </label>
      <label class="text-sm">
        {{ translate("时间") }}
        <MobileTimePicker
          v-if="MobileTimePicker"
          v-model="form.time"
          :disabled="form.mode === 'off'"
        />
        <input
          v-else
          v-model="form.time"
          type="time"
          class="aw-input mt-1 w-full"
          :disabled="form.mode === 'off'"
        />
      </label>
      <label class="text-sm">
        {{ translate("每周") }}
        <select
          v-model.number="form.weekday"
          class="aw-input mt-1 w-full"
          :disabled="form.mode !== 'weekly'"
        >
          <option
            v-for="item in weekdayOptions"
            :key="item[0]"
            :value="item[0]"
          >
            {{ item[1] }}
          </option>
        </select>
      </label>
    </fieldset>
    <p class="mt-4 text-xs leading-5 text-[var(--text-tertiary)]">
      {{
        translate(
          "默认每天 04:00。只有核心正在运行时才会重启；核心已停止时自动跳过，不会主动启动。",
        )
      }}
    </p>
    <template #footer>
      <Button :disabled="saving" @click="open = false">{{
        translate("取消")
      }}</Button>
      <Button
        variant="primary"
        :loading="saving"
        :disabled="loading || !loaded"
        @click="save"
        >{{ translate("保存") }}</Button
      >
    </template>
  </Modal>
</template>
