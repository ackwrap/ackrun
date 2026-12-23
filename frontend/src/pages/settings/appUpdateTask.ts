import { ref } from "vue";
import { api, ApiRequestError } from "@/services/api";
import { translate } from "@/services/i18n";
import type { AppUpdateInstallStatus, AppUpdateStatus } from "@/services/types";
import { monitorInstall } from "./appUpdateMonitor";

// The installer outlives the dialog and route that initiated it.
export const appUpdating = ref(false);
export const installSnapshot = ref<AppUpdateInstallStatus>();

export function observeInstall(
  initial: AppUpdateStatus,
  mobile: boolean,
  submit = false,
) {
  if (appUpdating.value) return;
  appUpdating.value = true;
  installSnapshot.value = { ...initial, updating: true };
  monitorInstall({
    initial: initial.current_version,
    target: submit ? initial.latest_version : "",
    mobile,
    submit: submit
      ? () => api.installAppUpdate(initial.latest_version)
      : undefined,
    rejected: (error) =>
      error instanceof ApiRequestError &&
      error.code !== "APP_UPDATE_IN_PROGRESS" &&
      (error.code.startsWith("APP_UPDATE_") ||
        (error.status >= 400 && error.status < 500)),
    read: (signal) => api.getAppUpdateInstallStatus(signal),
    progress: (status) => {
      installSnapshot.value = status;
    },
    accepted: (message) => {
      if (installSnapshot.value) installSnapshot.value.message = message;
    },
    finish(result) {
      if (result.kind === "installed") {
        window.location.reload();
        return;
      }
      const failed = result.kind === "failed" || result.kind === "unconfirmed";
      const message =
        result.kind === "failed"
          ? result.message
          : result.kind === "unconfirmed"
            ? translate("服务未在安装，版本未变。请重新检查更新。")
            : translate(
                "安装包已校验并调起系统安装器，请在系统弹窗或安装权限设置中确认完成更新。",
              );
      installSnapshot.value = {
        ...(installSnapshot.value ?? initial),
        updating: false,
        message,
        update_error: failed ? message : undefined,
      };
      appUpdating.value = false;
    },
  });
}
