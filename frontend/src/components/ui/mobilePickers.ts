import { defineAsyncComponent } from "vue";
import { translate } from "@/services/i18n";
import { hasNativeMobileShell } from "@/services/mobileBridge";

// OpenWrt and desktop browsers use the same WebUI, even at phone widths.
const enabled =
  hasNativeMobileShell() &&
  typeof window.HTMLDialogElement?.prototype.showModal === "function";

export const MobileSelectPicker = enabled
  ? defineAsyncComponent(() => import("./SelectPicker.vue"))
  : null;
export const MobileTimePicker = enabled
  ? defineAsyncComponent(() => import("./TimePicker.vue"))
  : null;

export function mobilePickerLabel(label: string) {
  return enabled ? translate(label) : undefined;
}
