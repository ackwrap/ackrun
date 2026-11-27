import { computed, readonly, shallowRef } from "vue";
import english from "../locales/en.ts";
import type { DisplayLanguage, LanguageSettings } from "./types";

const currentLanguage = shallowRef<DisplayLanguage>("zh");
const supportedLanguages = shallowRef<DisplayLanguage[]>(["zh", "en"]);

export const displayLanguage = readonly(currentLanguage);
export const displayLocale = computed(() => currentLanguage.value === "zh" ? "zh-CN" : "en");
export const displayLanguageOptions = readonly(supportedLanguages);

export function applyLanguageSettings(settings: LanguageSettings) {
  const language = settings.language === "en" ? "en" : "zh";
  supportedLanguages.value = settings.supported_languages.filter(
    (value) => value === "zh" || value === "en",
  );
  currentLanguage.value = language;
  document.documentElement.lang = displayLocale.value;
}

export function translate(source: string, ...values: unknown[]): string {
  const message =
    currentLanguage.value === "en" ? (english[source] ?? source) : source;
  if (values.length === 0) return message;
  return message.replace(/\{(\d+)\}/g, (placeholder, index: string) =>
    Number(index) < values.length ? String(values[Number(index)]) : placeholder,
  );
}
