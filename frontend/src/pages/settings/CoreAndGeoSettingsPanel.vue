<script setup lang="ts">
import { translate } from "@/services/i18n";
import { onBeforeUnmount, onMounted, ref } from "vue";
import { SlidersHorizontal } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import { api } from "@/services/api";
import type { GeoSource } from "@/services/types";

const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();
const autoStartCore = ref(true);
const geoSource = ref<GeoSource>("sagernet");
const savedGeoSource = ref<GeoSource>("sagernet");
const loading = ref(true);
const saving = ref<"autoStart" | "geoSource" | null>(null);
const loadError = ref("");
let disposed = false;

async function load() {
  loading.value = true;
  loadError.value = "";
  try {
    const settings = await api.getGeneralSettings();
    if (disposed) return;
    autoStartCore.value = settings.auto_start_core !== false;
    geoSource.value = settings.geo_source || "sagernet";
    savedGeoSource.value = geoSource.value;
  } catch (cause: any) {
    if (!disposed)
      loadError.value = translate(
        "无法读取核心与 Geo 设置：{0}",
        cause.message,
      );
  } finally {
    loading.value = false;
  }
}

async function changeAutoStart(event: Event) {
  const input = event.currentTarget as HTMLInputElement;
  const enabled = input.checked;
  input.checked = autoStartCore.value;
  if (loading.value || saving.value || loadError.value) return;
  saving.value = "autoStart";
  try {
    await api.setGeneralSettings({ auto_start_core: enabled });
    if (disposed) return;
    autoStartCore.value = enabled;
    emit("notify", translate("已{0}核心自动启动", enabled ? "开启" : "关闭"));
  } catch (cause: any) {
    if (disposed) return;
    emit(
      "notify",
      translate("核心自动启动设置失败：{0}", cause.message),
      "error",
    );
    await load();
  } finally {
    saving.value = null;
  }
}

async function saveGeoSource() {
  if (loading.value || saving.value || loadError.value) return;
  if (geoSource.value === savedGeoSource.value) return;
  saving.value = "geoSource";
  const next = geoSource.value;
  try {
    await api.setGeneralSettings({ geo_source: next });
    if (disposed) return;
    savedGeoSource.value = next;
    emit(
      "notify",
      translate("Geo 来源已切换，配置将自动重新生成；请按现有流程应用到核心"),
    );
  } catch (cause: any) {
    if (disposed) return;
    emit(
      "notify",
      translate("Geo 数据来源切换失败：{0}", cause.message),
      "error",
    );
    await load();
  } finally {
    saving.value = null;
  }
}

onMounted(load);
onBeforeUnmount(() => {
  disposed = true;
});
</script>

<template>
  <section
    class="self-start rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
  >
    <div class="mb-4 flex items-center gap-2">
      <SlidersHorizontal :size="18" class="text-[var(--color-primary)]" />
      <h2 class="font-semibold">{{ translate("核心与 Geo 设置") }}</h2>
    </div>
    <div v-if="loadError" class="mb-3 space-y-2">
      <p role="alert" class="text-xs text-[var(--color-error)]">
        {{ loadError }}
      </p>
      <Button size="sm" :disabled="loading || !!saving" @click="load">{{
        translate("重新读取")
      }}</Button>
    </div>
    <label
      class="flex cursor-pointer items-center justify-between gap-4 rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] px-4 py-3"
      :class="(loading || saving) && 'cursor-wait opacity-70'"
    >
      <span class="min-w-0">
        <span class="block text-sm font-medium">{{
          translate("启动时运行内嵌核心")
        }}</span>
        <span class="mt-1 block text-xs leading-5 text-[var(--text-secondary)]">
          {{
            translate(
              "设备开机或无恢复记录时生效，需要有效配置。同一次开机内，Ackwrap 重启会恢复之前的核心启停状态。",
            )
          }}
        </span>
      </span>
      <input
        :checked="autoStartCore"
        type="checkbox"
        class="h-4 w-4 shrink-0"
        :disabled="loading || !!saving || !!loadError"
        @change="changeAutoStart"
      />
    </label>
    <div
      class="mt-3 rounded-[var(--radius-lg)] border border-[var(--border-default)] bg-[var(--bg-base)] px-4 py-3"
      :class="(loading || saving || loadError) && 'opacity-70'"
    >
      <label
        for="geo-source"
        class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between sm:gap-4"
      >
        <span class="shrink-0 text-sm font-medium">{{
          translate("Geo 数据来源")
        }}</span>
        <select
          id="geo-source"
          v-model="geoSource"
          class="w-full sm:max-w-52"
          :disabled="loading || !!saving || !!loadError"
          aria-describedby="geo-source-description"
          @change="saveGeoSource"
        >
          <option value="sagernet">{{ translate("SagerNet（默认）") }}</option>
          <option value="loyalsoldier">Loyalsoldier</option>
        </select>
      </label>
      <p
        id="geo-source-description"
        class="mt-2 text-xs leading-5 text-[var(--text-secondary)]"
      >
        {{ translate("缺失分类自动回退 SagerNet，切换失败保留原来源。") }}
      </p>
      <p
        v-if="saving === 'geoSource'"
        class="mt-2 text-xs leading-5 text-[var(--color-primary)]"
      >
        {{ translate("正在下载并校验 Geo 数据，请稍候…") }}
      </p>
    </div>
  </section>
</template>
