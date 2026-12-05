<script setup lang="ts">
import { ref } from "vue";
import { Globe } from "lucide-vue-next";
import { api } from "@/services/api";
import {
  applyLanguageSettings,
  displayLanguage,
  displayLanguageOptions,
  translate,
} from "@/services/i18n";
import type { DisplayLanguage } from "@/services/types";

const names: Record<DisplayLanguage, string> = {
  zh: "简体中文",
  en: "English",
};
const saving = ref(false);
const error = ref("");

async function saveLanguage(event: Event) {
  const select = event.currentTarget as HTMLSelectElement;
  const language = select.value as DisplayLanguage;
  if (language === displayLanguage.value || saving.value) return;

  saving.value = true;
  error.value = "";
  try {
    applyLanguageSettings(await api.setLanguageSettings(language));
  } catch (cause) {
    select.value = displayLanguage.value;
    error.value =
      cause instanceof Error ? cause.message : translate("无法保存显示语言。");
  } finally {
    saving.value = false;
  }
}
</script>

<template>
  <section
    class="rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
    :aria-busy="saving"
  >
    <label
      for="display-language"
      class="mb-3 flex items-center gap-2 font-semibold"
    >
      <Globe
        :size="18"
        class="text-[var(--color-primary)]"
        aria-hidden="true"
      />
      {{ translate("显示语言") }}
    </label>
    <select
      id="display-language"
      class="aw-input w-full max-w-xs"
      :value="displayLanguage"
      :disabled="saving"
      @change="saveLanguage"
    >
      <option
        v-for="language in displayLanguageOptions"
        :key="language"
        :value="language"
        :lang="language"
      >
        {{ names[language] }}
      </option>
    </select>
    <p v-if="error" role="alert" class="mt-2 text-sm text-[var(--color-error)]">
      {{ error }}
    </p>
  </section>
</template>
