import type {
  AppUpdateInstallResponse,
  AppUpdateInstallStatus,
} from "@/services/types";

type InstallResult =
  | { kind: "installed" | "handoff" | "unconfirmed" }
  | { kind: "failed"; message: string };

interface InstallMonitor {
  initial: string;
  target: string;
  mobile: boolean;
  submit?: () => Promise<AppUpdateInstallResponse>;
  rejected: (error: unknown) => boolean;
  read: (signal: AbortSignal) => Promise<AppUpdateInstallStatus>;
  progress: (status: AppUpdateInstallStatus) => void;
  accepted: (message: string) => void;
  finish: (result: InstallResult) => void;
}

// The installer can restart the service before the POST response reaches us.
// Only status reads are retried. The 90-second hint belongs to the view.
export function monitorInstall(options: InstallMonitor) {
  let target = options.target;
  let observed = !options.submit;
  let pending = !!options.submit;
  let idleReads = 0;
  let stopped = false;
  let timer: ReturnType<typeof setTimeout>;
  let reading: AbortController | undefined;

  function stop() {
    stopped = true;
    clearTimeout(timer);
    reading?.abort();
  }

  function finish(result: InstallResult) {
    stop();
    options.finish(result);
  }

  async function poll() {
    const controller = new AbortController();
    reading = controller;
    const timeout = setTimeout(() => controller.abort(), 10000);
    let current: AppUpdateInstallStatus | undefined;
    try {
      current = await options.read(controller.signal);
    } catch {
      // opkg and desktop installers can briefly take the API offline.
    } finally {
      clearTimeout(timeout);
      reading = undefined;
    }
    if (stopped) return;
    if (current) {
      options.progress(current);
      if (current.updating) {
        observed = true;
        idleReads = 0;
      } else if (current.update_error) {
        return finish({ kind: "failed", message: current.update_error });
      } else if (
        current.current_version &&
        (target
          ? current.current_version === target
          : current.current_version !== options.initial)
      ) {
        return finish({ kind: "installed" });
      } else if (options.mobile && observed) {
        return finish({ kind: "handoff" });
      } else if (!pending && ++idleReads >= 3) {
        // A single idle response may predate the POST or a service restart.
        // Never retry the write. Let the user recheck after confirmed idleness.
        return finish({ kind: "unconfirmed" });
      }
    } else {
      idleReads = 0;
    }
    timer = setTimeout(poll, 3000);
  }

  timer = setTimeout(poll, 3000);
  options.submit?.().then(
    (result) => {
      if (stopped) return;
      pending = false;
      observed = true;
      target = result.version;
      options.accepted(result.message);
    },
    (error) => {
      pending = false;
      if (stopped || !options.rejected(error)) return;
      finish({
        kind: "failed",
        message: error instanceof Error ? error.message : String(error),
      });
    },
  );
  return stop;
}
