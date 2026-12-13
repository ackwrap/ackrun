import { computed, onBeforeUnmount, ref, watch } from "vue";
import { Droplet, Moon, Sun } from "lucide-vue-next";
import { syncNativeShellTheme } from "@/services/mobileBridge";

export const themes = [
  { id: "dark", label: "夜间", icon: Moon },
  { id: "light", label: "白天", icon: Sun },
  { id: "glass", label: "液态玻璃", icon: Droplet },
] as const;

// Keep the material choice independent of the effective light/dark palette.
export function useAppearance() {
  const key = "ackwrap.theme";
  const saved = localStorage.getItem(key);
  const theme = ref(themes.find((item) => item.id === saved)?.id ?? "dark");
  const currentTheme = computed(
    () => themes.find((item) => item.id === theme.value) ?? themes[0],
  );
  const system = window.matchMedia("(prefers-color-scheme: dark)");
  function apply() {
    const id = theme.value;
    const glass = id === "glass";
    const scheme = glass ? (system.matches ? "dark" : "light") : id;
    const root = document.documentElement;
    root.dataset.theme = scheme;
    root.toggleAttribute("data-glass", glass);
    const meta = document.querySelector<HTMLMetaElement>(
      'meta[name="theme-color"]',
    );
    if (meta)
      meta.content = getComputedStyle(root)
        .getPropertyValue("--bg-base")
        .trim();
    syncNativeShellTheme(scheme);
  }

  function followSystem() {
    if (theme.value === "glass") apply();
  }
  system.addEventListener("change", followSystem);
  onBeforeUnmount(() => system.removeEventListener("change", followSystem));
  watch(
    theme,
    (value) => {
      apply();
      localStorage.setItem(key, value);
    },
    { immediate: true },
  );
  return { theme, currentTheme };
}
