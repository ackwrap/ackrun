<script setup lang="ts">
import { translate } from "@/services/i18n";
import { onBeforeUnmount, onMounted, ref } from "vue";
import { Database } from "lucide-vue-next";
import { api } from "@/services/api";
import Button from "@/components/ui/Button.vue";

const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();

const cacheFileEnabled = ref(true);
const cacheFileStoreFakeIP = ref(true);
const cacheFileStoreDNS = ref(true);
const loading = ref(true);
const loaded = ref(false);
const loadError = ref("");
const saving = ref(false);
let disposed = false;

const panel =
  "rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]";

async function load() {
  loading.value = true;
  loaded.value = false;
  loadError.value = "";
  try {
    const settings = await api.getExperimentalSettings();
    if (disposed) return;
    cacheFileEnabled.value = settings.cache_file_enabled !== false;
    cacheFileStoreFakeIP.value = settings.cache_file_store_fakeip !== false;
    cacheFileStoreDNS.value = settings.cache_file_store_dns !== false;
    loaded.value = true;
  } catch (cause: any) {
    if (!disposed)
      loadError.value = translate("加载实验性功能失败: {0}", cause.message);
  } finally {
    loading.value = false;
  }
}

async function save() {
  if (saving.value || loading.value || !loaded.value) return;
  saving.value = true;
  try {
    await api.setExperimentalSettings({
      cache_file_enabled: cacheFileEnabled.value,
      cache_file_store_fakeip: cacheFileStoreFakeIP.value,
      cache_file_store_dns: cacheFileStoreDNS.value,
    });
    if (!disposed) emit("notify", translate("实验性功能设置已保存"), "success");
  } catch (cause: any) {
    if (!disposed)
      emit("notify", translate("保存失败: {0}", cause.message), "error");
  } finally {
    saving.value = false;
  }
}

onMounted(load);
onBeforeUnmount(() => {
  disposed = true;
});
</script>

<template>
  <section :class="panel" class="flex flex-col">
    <div
      v-if="loading"
      role="status"
      class="py-12 text-center text-sm text-[var(--text-secondary)]"
    >
      {{ translate("正在加载设置...") }}
    </div>
    <div v-else-if="loadError" role="alert" class="space-y-3">
      <p class="text-sm text-[var(--color-error)]">{{ loadError }}</p>
      <Button size="sm" @click="load">{{ translate("重新加载") }}</Button>
    </div>
    <fieldset v-else :disabled="saving || !loaded" class="space-y-6">
      <div>
        <div class="mb-3 flex flex-wrap items-center justify-between gap-3">
          <div class="flex items-center gap-2">
            <Database :size="17" class="shrink-0 text-[var(--color-primary)]" />
            <div>
              <h2 class="font-semibold">{{ translate("缓存文件") }}</h2>
              <p class="text-xs text-[var(--text-secondary)]">
                {{
                  translate(
                    "缓存 FakeIP、规则集和 DNS 数据，提高启动与查询性能。",
                  )
                }}
              </p>
            </div>
          </div>
          <label class="flex cursor-pointer items-center gap-2 text-xs">
            <input
              v-model="cacheFileEnabled"
              type="checkbox"
              class="h-4 w-4 accent-[var(--color-primary)]"
            />
            {{ translate("启用缓存文件") }}
          </label>
        </div>
        <div v-if="cacheFileEnabled" class="grid gap-3 sm:grid-cols-2">
          <label
            class="flex cursor-pointer items-start gap-3 rounded-[var(--radius-md)] border border-[var(--border-default)] bg-[var(--bg-page)] p-3"
          >
            <input
              v-model="cacheFileStoreFakeIP"
              type="checkbox"
              class="mt-0.5 h-4 w-4 shrink-0 accent-[var(--color-primary)]"
            />
            <span>
              <span class="block text-xs font-medium">{{
                translate("缓存 FakeIP")
              }}</span>
              <span class="mt-0.5 block text-xs text-[var(--text-secondary)]">{{
                translate("重启后保留已分配的 FakeIP 映射。")
              }}</span>
            </span>
          </label>
          <label
            class="flex cursor-pointer items-start gap-3 rounded-[var(--radius-md)] border border-[var(--border-default)] bg-[var(--bg-page)] p-3"
          >
            <input
              v-model="cacheFileStoreDNS"
              type="checkbox"
              class="mt-0.5 h-4 w-4 shrink-0 accent-[var(--color-primary)]"
            />
            <span>
              <span class="block text-xs font-medium">{{
                translate("持久化完整 DNS 缓存")
              }}</span>
              <span class="mt-0.5 block text-xs text-[var(--text-secondary)]">{{
                translate("重启后继续复用完整 DNS 查询结果。")
              }}</span>
            </span>
          </label>
        </div>
      </div>

      <Button
        size="sm"
        class="self-start"
        :loading="saving"
        :disabled="!loaded"
        @click="save"
      >
        {{ translate("保存实验性功能设置") }}
      </Button>
    </fieldset>
  </section>
</template>
