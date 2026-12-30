<script setup lang="ts">
import { computed, onMounted, ref, useId, watch } from "vue";
import { AckTierClient, messages } from "@acktier-openwrt/client.js";
import type { AckTierBridge } from "@acktier-openwrt/client.js";
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { displayLanguage, translate } from "@/services/i18n";
import { advancedApi } from "@/services/advancedApi";
import type {
  AckTierDecentralizedStatus,
  AckTierStatus,
} from "@/services/advancedTypes";
import { ApiRequestError } from "@/services/api";
import {
  ackTierCenterApi,
  type AckTierCenterNode,
} from "@/services/acktierCenterApi";
import {
  ackTierWorkbenchBridge,
  type deleteAckTierEnrollment,
} from "@/services/acktierWorkbench";
import {
  ackTierTrustedNodeBridge,
  getAckTierTrustedNodeStatus,
} from "@/services/acktierTrustedNode";
import { errorMessage } from "../advanced/advancedUi";
import AckTierCenterPanel from "./AckTierCenterPanel.vue";
import AckTierP2PPolicyPanel from "./AckTierP2PPolicyPanel.vue";

Object.assign(messages.zh, {
  deleteEnrollmentDescription:
    "断开组网并清除本机的中心地址、入网身份、凭据和信任配置。OpenWrt 还会删除本机的可信配对、签名密钥和策略。这台设备将无法继续为原中心签发策略。传输设置和中心端记录保留。",
});
Object.assign(messages.en, {
  deleteEnrollmentDescription:
    "Disconnect and clear this device's saved center, enrollment identity, credentials, and trust settings. On OpenWrt, this also deletes the local trusted pairing, signing key, and policy. This device can no longer sign policy for the former center. Listener settings and center records are kept.",
});

const props = defineProps<{
  status?: AckTierStatus;
  deleteEnrollment?: typeof deleteAckTierEnrollment;
  restartEnrollment?: AckTierBridge["restart"];
  onStatusChange?: () => void | Promise<void>;
}>();
const centerNodes = ref<AckTierCenterNode[] | null>(null);
const trustedRole = ref<
  "unknown" | "unsupported" | "management-required" | "unpaired" | "paired"
>("unknown");
const localDecentralized = ref<AckTierDecentralizedStatus | null>(
  props.status?.decentralized?.enabled ? props.status.decentralized : null,
);
const clientInstanceKey = ref(0);
const clientRoot = ref<HTMLElement | null>(null);
const configActionsEl = ref<HTMLElement | null>(null);
const pairingHelpId = useId();
const topbarInnerEl = ref<HTMLElement | null>(null);
const topbarHostEl = ref<HTMLElement | null>(null);
const meshTabs = ref<HTMLElement | null>(null);
const meshTabIndex = ref(-1);

// AckTier owns the tab state. Read its committed selection after both tab
// clicks and in-panel navigation, including changes to the optional ACL tab.
function syncMeshTabs() {
  const track = topbarInnerEl.value?.querySelector<HTMLElement>(
    '.main-nav[role="tablist"]',
  );
  const tabs = Array.from(
    track?.querySelectorAll<HTMLElement>(':scope > [role="tab"]') ?? [],
  );
  const index = tabs.findIndex(
    (tab) => tab.getAttribute("aria-selected") === "true",
  );
  if (track === meshTabs.value && index === meshTabIndex.value) return;
  meshTabs.value = track ?? null;
  meshTabIndex.value = index;
  if (track && track.scrollWidth > track.clientWidth) {
    tabs[index]?.scrollIntoView({ block: "nearest", inline: "nearest" });
  }
}

let enrollmentResetCount = 0;
let centerRequestSeq = 0;

watch(
  () => props.status,
  (next) => {
    localDecentralized.value = next?.decentralized?.enabled
      ? next.decentralized
      : null;
  },
);

const isP2PAdmin = computed(() =>
  Boolean(
    localDecentralized.value?.enabled && localDecentralized.value?.isAdmin,
  ),
);

const policyMode = computed<"host" | "trusted-node" | false>(() => {
  if (isP2PAdmin.value) return "host";
  if (trustedRole.value === "paired") return "trusted-node";
  if (centerNodes.value !== null) return "host";
  return false;
});

watch(policyMode, (next, prev) => {
  if (next === "trusted-node" && prev === "host") {
    clientInstanceKey.value++;
  }
});

function bindClientRef(instance: unknown) {
  const root =
    typeof instance === "object" &&
    instance !== null &&
    "$el" in instance &&
    instance.$el instanceof HTMLElement
      ? instance.$el
      : null;
  clientRoot.value = root;
  topbarInnerEl.value =
    root?.querySelector<HTMLElement>(".topbar-inner") ?? null;
  topbarHostEl.value = root?.querySelector<HTMLElement>(".topbar") ?? null;
  syncMeshTabs();
  const trustInput = root?.querySelector<HTMLTextAreaElement>(
    `textarea[placeholder*='"ownerPublicKey"']`,
  );
  if (trustInput) {
    trustInput.placeholder = '{"publicKey":"…","minimumVersion":1}';
  }
}

watch(
  [clientRoot, trustedRole],
  ([root, role], _, onCleanup) => {
    configActionsEl.value = null;
    const workspace = root?.querySelector(".workspace");
    if (!workspace || role !== "management-required") return;
    // The embedded client mounts the configuration tab only when selected.
    const findActions = () => {
      configActionsEl.value =
        workspace.querySelector<HTMLElement>(".cfg-ops-row");
    };
    const observer = new MutationObserver(findActions);
    observer.observe(workspace, { childList: true, subtree: true });
    findActions();
    onCleanup(() => observer.disconnect());
  },
  { flush: "post" },
);

const capabilities = {
  get policy(): "host" | "trusted-node" | false {
    return policyMode.value;
  },
  get trustedPair() {
    return (
      !!props.status &&
      trustedRole.value === "unpaired" &&
      !localDecentralized.value?.enabled
    );
  },
  advertiseRoutes: false,
  setExitNode: false,
  setIcmpSimulation: false,
};
// The embedded client captures the bridge when it mounts. Keep that object
// stable so late status responses do not reset navigation or dialogs.
const bridge = Object.assign(
  ackTierWorkbenchBridge(displayLanguage.value, capabilities, {
    get deleteEnrollment() {
      const remove = props.deleteEnrollment;
      if (!remove) return undefined;
      return async () => {
        const result = await remove();
        localDecentralized.value = null;
        if (result.trustedNodeReset) {
          enrollmentResetCount++;
          trustedRole.value = "unpaired";
          void refreshCenterDelegation();
        }
        return result;
      };
    },
    get restart() {
      return props.restartEnrollment;
    },
    onStatusChange: () => props.onStatusChange?.(),
    onDecentralizedChange: (next) => {
      localDecentralized.value = next?.enabled ? next : null;
    },
  }),
  ackTierTrustedNodeBridge(displayLanguage.value, startPairedMesh),
  { trustedStatus: refreshTrustedNode },
);

async function handleP2PPolicyUpdated(
  next: AckTierDecentralizedStatus,
  refreshClient?: () => Promise<void>,
) {
  localDecentralized.value = next.enabled ? next : null;
  await Promise.all([
    refreshClient?.(),
    Promise.resolve(props.onStatusChange?.()),
  ]);
}

async function startPairedMesh(serverUrl: string): Promise<string> {
  try {
    const current = await advancedApi.getAckTierStatus();
    if (current.status === "running" || current.status === "reconnecting")
      return translate("可信节点已配对，本机组网已在运行。");
    const started = await advancedApi.startAckTier({
      server_url: serverUrl.trim().replace(/\/+$/, ""),
    });
    return started.status === "running" || started.status === "reconnecting"
      ? translate("可信节点已配对，已启动本机组网。")
      : translate("可信节点已配对，但组网未启动。请重试启动。");
  } catch (cause) {
    return translate(
      "可信节点已配对，但自动启动组网失败：{0}",
      errorMessage(cause),
    );
  } finally {
    trustedRole.value = "paired";
    centerNodes.value = null;
    void props.onStatusChange?.();
  }
}

const isPairedRole = () => trustedRole.value === "paired";

async function refreshCenterDelegation() {
  if (isPairedRole()) {
    centerNodes.value = null;
    return;
  }
  const seq = ++centerRequestSeq;
  const center = await ackTierCenterApi.status().catch(() => undefined);
  if (seq !== centerRequestSeq || isPairedRole()) return;
  centerNodes.value = center?.status === "available" ? center.nodes : null;
}

async function refreshTrustedNode() {
  const resetCount = enrollmentResetCount;
  const wasUnknown = trustedRole.value === "unknown";
  try {
    const status = await getAckTierTrustedNodeStatus();
    if (resetCount !== enrollmentResetCount)
      return { supported: true, paired: false };
    const nextRole = !status.supported
      ? "unsupported"
      : status.paired
        ? "paired"
        : "unpaired";
    trustedRole.value = nextRole;
    if (wasUnknown && nextRole === "paired") {
      clientInstanceKey.value++;
    }
    return status;
  } catch (cause) {
    if (resetCount !== enrollmentResetCount)
      return { supported: true, paired: false };
    if (
      cause instanceof ApiRequestError &&
      cause.code === "ACKTIER_TRUSTED_NODE_FORBIDDEN" &&
      cause.details &&
      typeof cause.details === "object" &&
      "supported" in cause.details
    ) {
      trustedRole.value =
        cause.details.supported === true
          ? "management-required"
          : "unsupported";
    } else if (wasUnknown) {
      trustedRole.value = "unpaired";
    }
    throw cause;
  } finally {
    if (trustedRole.value !== "paired") {
      void refreshCenterDelegation();
    } else {
      centerNodes.value = null;
    }
  }
}

onMounted(() => {
  void refreshTrustedNode().catch(() => undefined);
});
</script>

<template>
  <div class="acktier-workbench min-w-0">
    <div
      v-if="!topbarInnerEl"
      class="mb-3 rounded-[var(--radius-card)] border border-[var(--card-border)] bg-[var(--bg-surface)] px-4 py-2.5 shadow-[var(--shadow-card)]"
    >
      <slot name="toolbar" />
      <slot name="banner" />
    </div>
    <AckTierClient
      :key="clientInstanceKey"
      :ref="bindClientRef"
      :bridge="bridge"
      @vue:updated="syncMeshTabs"
    >
      <template v-if="policyMode === 'host'" #policy="slotProps">
        <AckTierP2PPolicyPanel
          v-if="isP2PAdmin"
          :decentralized="localDecentralized"
          :node-status="slotProps.status"
          @updated="(next) => handleP2PPolicyUpdated(next, slotProps.refresh)"
        />
        <AckTierCenterPanel
          v-else-if="centerNodes !== null"
          :initial-nodes="centerNodes"
          @access-lost="centerNodes = null"
        />
      </template>
    </AckTierClient>
    <Teleport v-if="meshTabs" :to="meshTabs">
      <GlassSelection :key="clientInstanceKey" :active="meshTabIndex" />
    </Teleport>
    <Teleport v-if="configActionsEl" :to="configActionsEl">
      <div class="aw-acktier-pairing-help">
        <button
          type="button"
          class="btn btn-sm"
          disabled
          :aria-describedby="pairingHelpId"
        >
          {{ translate("配对为可信节点") }}
        </button>
        <p :id="pairingHelpId" class="sec-desc">
          {{
            translate("配对需要已验证管理 Token 的会话，或从路由器本机访问。")
          }}
        </p>
      </div>
    </Teleport>
    <Teleport v-if="topbarInnerEl" :to="topbarInnerEl">
      <div class="aw-acktier-toolbar-end">
        <slot name="toolbar" />
      </div>
    </Teleport>
    <Teleport v-if="topbarHostEl" :to="topbarHostEl">
      <div v-if="$slots.banner" class="aw-acktier-topbar-banner">
        <slot name="banner" />
      </div>
    </Teleport>
  </div>
</template>

<style>
.acktier-workbench {
  --aw-mesh-surface: var(--bg-surface);
  --aw-mesh-subtle: var(--bg-subtle);
  --aw-mesh-hover: var(--bg-hover);
  --aw-mesh-muted: var(--text-secondary);
  --aw-mesh-strong-border: var(--card-border);
  color-scheme: inherit;
}

.acktier-workbench .cockpit-root {
  --bg-canvas: transparent;
  --bg-surface: var(--aw-mesh-surface);
  --bg-panel-alt: var(--bg-elevated);
  --bg-subtle: var(--aw-mesh-subtle);
  --bg-hover: var(--aw-mesh-hover);
  --border-hairline: var(--card-border);
  --border-faint: var(--border-divider);
  --border-strong: var(--aw-mesh-strong-border);
  --card-shadow: var(--shadow-card);
  --topo-canvas: var(--bg-elevated);
  --topo-dot: var(--border-default);
  --text-main: var(--text-primary);
  --text-muted: var(--aw-mesh-muted);
  --text-dim: var(--text-tertiary);
  --text-heading: 0.9375rem;
  --text-body: 0.8125rem;
  --text-sm: 0.75rem;
  --accent: var(--color-primary);
  --accent-hover: var(--color-primary-hover);
  --accent-tint: var(--color-primary-bg);
  --accent-ink: var(--button-primary-text);
  --btn-pri-bg: var(--button-primary-bg);
  --btn-pri-bg-hover: var(--button-primary-hover);
  --btn-pri-ink: var(--button-primary-text);
  --btn-pri-border: var(--button-primary-border);
  --btn-pri-shadow: none;
  --btn-pri-shadow-hover: none;
  --btn-sec-bg: var(--button-secondary-bg);
  --btn-sec-bg-hover: var(--button-secondary-hover);
  --btn-sec-shadow: none;
  --btn-sec-shadow-hover: none;
  --btn-err-bg: var(--color-error-bg);
  --btn-err-bg-hover: color-mix(
    in srgb,
    var(--color-error) 18%,
    var(--bg-surface)
  );
  --btn-err-shadow: none;
  --status-ok: var(--color-success);
  --status-mesh: var(--accent-blue);
  --status-warn: var(--color-warning);
  --status-err: var(--color-error);
  --status-off: var(--text-disabled);
  --scrollbar-track: var(--bg-base);
  --scrollbar-thumb: var(--border-card);
  --log-bg: var(--bg-base);
  --log-text: var(--text-primary);
  --log-hover: var(--aw-mesh-hover);
  --panel-radius: var(--radius-card);
  --panel-gap: 12px;
  --panel-inset: 16px;
  --workspace-width: none;
  --workspace-inset: 0px;
  min-height: 0;
  background: transparent;
  font-family: inherit;
  font-size: var(--text-body);
}

.acktier-workbench .cockpit-root .workspace {
  padding-block: 12px 0;
  padding-inline: 0;
}

.acktier-workbench .cockpit-root .topbar {
  position: static;
  display: flex;
  flex-direction: column;
  gap: 8px;
  background: var(--bg-surface);
  border: 1px solid var(--card-border);
  border-radius: var(--radius-card);
  box-shadow: var(--shadow-card);
  padding: 6px 12px;
}

.acktier-workbench .cockpit-root .topbar-inner {
  display: flex;
  flex-wrap: wrap;
  min-height: 0;
  min-width: 0;
  width: 100%;
  padding: 0;
  align-items: center;
  justify-content: space-between;
  gap: 8px 16px;
}

.acktier-workbench .cockpit-root .aw-acktier-toolbar-end {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: flex-end;
  gap: 8px 12px;
  margin-inline-start: auto;
  min-width: 0;
}

.acktier-workbench .aw-acktier-pairing-help {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8px;
}

.acktier-workbench .cockpit-root .aw-acktier-topbar-banner:empty {
  display: none;
}

.acktier-workbench .cockpit-root .brand-lockup,
.acktier-workbench .cockpit-root .topbar-status,
.acktier-workbench .cockpit-root .topbar-right {
  display: none;
}

.acktier-workbench .cockpit-root .main-nav[role="tablist"] {
  min-width: 0;
  width: auto;
  flex: 1 1 auto;
  flex-wrap: nowrap;
  justify-content: flex-start;
  align-items: center;
  gap: 4px;
  overflow-x: auto;
  scrollbar-width: none;
  -webkit-overflow-scrolling: touch;
  padding-block: 0;
  border: 0;
}

.acktier-workbench .cockpit-root .main-nav[role="tablist"]::-webkit-scrollbar {
  display: none;
}

.acktier-workbench .cockpit-root .main-nav .nav-item[role="tab"] {
  flex: none;
  white-space: nowrap;
  min-height: 32px;
  padding: 0 12px;
  border: 0;
  border-radius: var(--radius-control);
  background: transparent;
  color: var(--text-secondary);
  font-size: 0.8125rem;
  font-weight: 500;
}

.acktier-workbench .cockpit-root .main-nav .nav-item[role="tab"]:hover {
  background: var(--bg-subtle);
  color: var(--text-primary);
}

.acktier-workbench .cockpit-root .main-nav .nav-item[aria-selected="true"] {
  background: var(--color-primary-bg);
  color: var(--color-primary-hover);
  font-weight: 600;
}

.acktier-workbench .cockpit-root .main-nav .nav-item::after {
  display: none;
}

.acktier-workbench .cockpit-root .sheet,
.acktier-workbench .cockpit-root .panel-surface {
  background: var(--bg-surface);
  border: 1px solid var(--card-border);
  border-radius: var(--radius-card);
  box-shadow: var(--shadow-card);
}

.acktier-workbench .cockpit-root .pane-block {
  padding: 16px;
}

.acktier-workbench .cockpit-root .sec-heading {
  font-size: 0.9375rem;
  font-weight: 650;
  color: var(--text-primary);
}

.acktier-workbench .cockpit-root .group-heading {
  font-size: 0.875rem;
  font-weight: 650;
  color: var(--text-primary);
}

.acktier-workbench .cockpit-root .sec-desc {
  font-size: 0.75rem;
  color: var(--text-secondary);
}

/* Unify buttons, inputs, and selects with Ackwrap desktop geometry */
.acktier-workbench .cockpit-root .btn {
  height: 32px;
  padding: 0 14px;
  border-radius: var(--radius-control);
  border: 1px solid var(--card-border);
  background: var(--button-secondary-bg);
  color: var(--text-primary);
  font-size: 0.75rem;
  font-weight: 600;
  box-shadow: none;
  transition:
    background-color var(--duration-fast),
    border-color var(--duration-fast),
    color var(--duration-fast),
    transform var(--duration-fast);
}

.acktier-workbench .cockpit-root .btn-sm {
  height: 30px;
  padding: 0 12px;
}

.acktier-workbench .cockpit-root .btn:hover:not(:disabled) {
  background: var(--button-secondary-hover);
  border-color: var(--card-border);
  box-shadow: none;
  transform: none;
}

.acktier-workbench .cockpit-root .btn-primary {
  border-color: var(--button-primary-border);
  background: var(--button-primary-bg);
  color: var(--button-primary-text);
}

.acktier-workbench .cockpit-root .btn-primary:hover:not(:disabled) {
  background: var(--button-primary-hover);
  border-color: var(--button-primary-border);
}

/* Demote transport-panel save action so Config tab keeps a single primary CTA */
.acktier-workbench .cockpit-root .tl-head > .btn-primary {
  border-color: var(--card-border);
  background: var(--button-secondary-bg);
  color: var(--text-primary);
}

.acktier-workbench .cockpit-root .tl-head > .btn-primary:hover:not(:disabled) {
  background: var(--button-secondary-hover);
  border-color: var(--card-border);
}

.acktier-workbench .cockpit-root .btn-danger {
  border-color: color-mix(in srgb, var(--color-error) 34%, var(--card-border));
  background: var(--color-error-bg);
  color: var(--color-error);
}

.acktier-workbench .cockpit-root .btn-danger:hover:not(:disabled) {
  border-color: color-mix(in srgb, var(--color-error) 58%, var(--card-border));
  background: color-mix(in srgb, var(--color-error) 18%, var(--bg-surface));
  color: var(--color-error);
}

.acktier-workbench .cockpit-root .field-label {
  font-size: 0.75rem;
  font-weight: 500;
  color: var(--text-secondary);
}

.acktier-workbench .cockpit-root .field-input,
.acktier-workbench .cockpit-root .field-select,
.acktier-workbench .cockpit-root .field-textarea {
  border-radius: var(--radius-control);
  border: 1px solid var(--card-border);
  background: var(--bg-input);
  color: var(--text-primary);
  font-size: 0.8125rem;
}

.acktier-workbench .cockpit-root .field-input,
.acktier-workbench .cockpit-root .field-select {
  height: 34px;
}

@media (max-width: 639px) {
  .acktier-workbench .cockpit-root .topbar {
    padding: 6px 8px;
    gap: 6px;
  }

  .acktier-workbench .cockpit-root .topbar-inner {
    gap: 6px 8px;
  }

  .acktier-workbench .cockpit-root .main-nav[role="tablist"] {
    flex: 1 1 100%;
    width: 100%;
    padding-bottom: 4px;
    border-bottom: 1px solid var(--border-divider);
  }

  .acktier-workbench .cockpit-root .main-nav .nav-item[role="tab"] {
    padding: 0 10px;
    font-size: 0.78rem;
  }

  .acktier-workbench .cockpit-root .aw-acktier-toolbar-end {
    width: 100%;
    margin-inline-start: 0;
    justify-content: space-between;
  }

  .acktier-workbench .cockpit-root .pane-block {
    padding: 12px;
  }

  .acktier-workbench .cockpit-root .p2p-panel,
  .acktier-workbench .cockpit-root .p2p-subcard {
    padding: 10px 12px;
  }

  .acktier-workbench .cockpit-root .seg-control {
    max-width: 100%;
    overflow-x: auto;
    flex-wrap: nowrap;
    scrollbar-width: none;
  }

  .acktier-workbench .cockpit-root .seg-control::-webkit-scrollbar {
    display: none;
  }

  .acktier-workbench .cockpit-root .seg-option {
    flex: none;
    white-space: nowrap;
  }

  .acktier-workbench .cockpit-root .lk-card {
    padding: 8px 10px;
  }

  .acktier-workbench .cockpit-root .log-cat-card {
    min-width: 0;
    padding: 4px;
  }

  .acktier-workbench .cockpit-root .log-cat-card .side-head {
    display: none;
  }

  .acktier-workbench .cockpit-root .cat-list {
    display: flex;
    flex-direction: row;
    overflow-x: auto;
  }

  .acktier-workbench .cockpit-root .cat-btn {
    flex: none;
    width: auto;
    min-height: 36px;
    white-space: nowrap;
  }

  .acktier-workbench .cockpit-root .log-main-card .pane-block {
    padding: 8px 10px;
  }

  /* Share the two action columns between pause/refresh and export/copy. */
  .acktier-workbench .cockpit-root .log-head {
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto auto;
    gap: 6px;
  }

  .acktier-workbench .cockpit-root .log-title-wrap {
    gap: 2px 6px;
  }

  .acktier-workbench .cockpit-root .log-tools {
    display: contents;
  }

  .acktier-workbench .cockpit-root .log-tools input.log-filter[type="search"] {
    grid-area: 2 / 1;
    width: 100%;
    min-width: 0;
    min-height: 0;
    height: 36px;
    padding-inline: 6px;
    font-size: 0.8125rem;
  }

  .acktier-workbench .cockpit-root .log-tools .btn {
    height: 36px;
    padding-inline: 8px;
    white-space: nowrap;
  }
}

.acktier-workbench .cockpit-root .field-input:focus,
.acktier-workbench .cockpit-root .field-select:focus,
.acktier-workbench .cockpit-root .field-textarea:focus {
  border-color: var(--color-primary);
  box-shadow: 0 0 0 2px var(--color-primary-bg);
}

/* Switch track styling preserved cleanly across light and dark themes */
.acktier-workbench .cockpit-root .tl-switch {
  border-bottom: 0;
  padding: 0;
}

.acktier-workbench .cockpit-root .toggle-switch {
  appearance: none;
  -webkit-appearance: none;
  position: relative;
  width: 38px;
  height: 22px;
  min-width: 38px;
  padding: 0;
  border-radius: 999px;
  border: 1px solid var(--card-border);
  background: color-mix(in srgb, var(--text-tertiary) 24%, var(--bg-subtle));
  cursor: pointer;
  flex-shrink: 0;
  transition:
    background-color 0.18s ease,
    border-color 0.18s ease;
}

.acktier-workbench .cockpit-root .toggle-switch::after {
  content: "";
  position: absolute;
  top: 2px;
  left: 2px;
  width: 16px;
  height: 16px;
  border-radius: 50%;
  background: #ffffff;
  box-shadow: 0 1px 3px rgba(0, 0, 0, 0.25);
  transition: transform 0.18s cubic-bezier(0.22, 1, 0.36, 1);
}

.acktier-workbench .cockpit-root .toggle-switch:checked {
  background: var(--button-primary-bg);
  border-color: var(--button-primary-border);
}

.acktier-workbench .cockpit-root .toggle-switch:checked::after {
  transform: translateX(16px);
}

.acktier-workbench .cockpit-root .toggle-switch:focus-visible {
  outline: 2px solid var(--color-primary);
  outline-offset: 2px;
}

/* Child state based styling on transport listener tiles */
.acktier-workbench .cockpit-root .listener-settings {
  grid-template-columns: repeat(auto-fit, minmax(210px, 1fr));
  gap: 10px;
}

.acktier-workbench .cockpit-root .tl-tile {
  padding: 12px 14px;
  min-height: 82px;
  justify-content: space-between;
  border-radius: var(--radius-sm);
  border: 1px solid var(--border-divider);
  background: color-mix(in srgb, var(--bg-subtle) 56%, var(--bg-surface));
  transition:
    background-color var(--duration-fast),
    border-color var(--duration-fast),
    box-shadow var(--duration-fast);
}

.acktier-workbench .cockpit-root .tl-tile:has(.toggle-switch:checked) {
  background: var(--bg-surface);
  border-color: var(--button-primary-border);
  box-shadow: 0 2px 8px
    color-mix(in srgb, var(--color-primary) 12%, transparent);
}

@supports not selector(:has(*)) {
  .acktier-workbench .cockpit-root .tl-tile {
    background: var(--bg-surface);
  }
}

.acktier-workbench .cockpit-root .tl-name {
  font-size: 0.8125rem;
  font-weight: 650;
  color: var(--text-primary);
}

.acktier-workbench .cockpit-root .tl-off {
  font-size: 0.75rem;
  line-height: 32px;
  color: var(--text-tertiary);
}

/* Config studio refinements: eliminate duplicate header chrome, half-width solo card, and giant empty ops card */
.acktier-workbench .cockpit-root .cfg-title-row .run-pill,
.acktier-workbench .cockpit-root .cfg-actions .lang-seg {
  display: none;
}

.acktier-workbench .cockpit-root .cfg-groups:has(> .cfg-card:only-child) {
  grid-template-columns: minmax(0, 1fr);
}

.acktier-workbench
  .cockpit-root
  .cfg-groups.single
  > .cfg-card:only-child:has(.cfg-ops-row) {
  flex-direction: row;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 10px 16px;
  padding-block: 12px;
}

.acktier-workbench
  .cockpit-root
  .cfg-groups.single
  > .cfg-card:only-child:has(.cfg-ops-row)
  .group-heading {
  margin: 0;
}

.acktier-workbench
  .cockpit-root
  .cfg-groups.single
  > .cfg-card:only-child:has(.cfg-ops-row)
  .cfg-ops-row {
  margin-inline-start: auto;
}

.acktier-workbench .cockpit-root .cfg-danger-btn {
  margin-inline-start: auto;
}

/* Native <dialog> centering, scroll containment, and Ackwrap modal interior */
.acktier-workbench .cockpit-root .cockpit-dialog {
  --dialog-gutter: 20px;
  margin: auto;
  inset: 0;
  max-width: calc(100vw - 32px);
  max-height: calc(100dvh - 2rem);
  overflow-y: auto;
  border-radius: var(--radius-lg);
  border: 1px solid var(--card-border);
  background: var(--bg-elevated);
  color: var(--text-primary);
  box-shadow: var(--shadow-xl);
}

.acktier-workbench .cockpit-root .cockpit-dialog:modal {
  overscroll-behavior: contain;
}

.acktier-workbench .cockpit-root .cockpit-dialog::backdrop {
  background-color: rgba(0, 0, 0, 0);
  overflow: hidden;
  overscroll-behavior: contain;
}

.acktier-workbench
  .cockpit-root
  .cockpit-dialog:is([open]):where(:not([data-closing]))::backdrop {
  background-color: var(--bg-overlay);
  backdrop-filter: blur(3px);
}

.acktier-workbench .cockpit-root .cockpit-dialog .dialog-inner {
  padding: 0 var(--dialog-gutter);
  gap: 12px;
}

.acktier-workbench .cockpit-root .cockpit-dialog .dialog-title {
  margin: 0;
  font-size: 0.95rem;
  font-weight: 650;
  color: var(--text-primary);
}

.acktier-workbench
  .cockpit-root
  .cockpit-dialog
  .dialog-inner
  > :is(.dialog-title, :has(> .dialog-title), .dialog-footer) {
  margin-inline: calc(-1 * var(--dialog-gutter));
}

.acktier-workbench
  .cockpit-root
  .cockpit-dialog
  .dialog-inner
  > :is(.dialog-title, :has(> .dialog-title)) {
  padding: 16px var(--dialog-gutter) 12px;
  border-bottom: 1px solid var(--border-divider);
}

.acktier-workbench .cockpit-root .cockpit-dialog .mod-head {
  flex-wrap: wrap;
}

.acktier-workbench .cockpit-root .matrix-dlg .sim-grid {
  grid-template-columns: repeat(2, minmax(0, 1fr));
}

@media (max-width: 520px) {
  .acktier-workbench .cockpit-root .matrix-dlg .sim-grid > :nth-child(-n + 2) {
    grid-column: 1 / -1;
  }
}

.acktier-workbench .cockpit-root .cockpit-dialog .dialog-inner > .sec-desc {
  margin: 0;
  font-size: 0.8125rem;
  line-height: 1.6;
  color: var(--text-secondary);
}

.acktier-workbench
  .cockpit-root
  .cockpit-dialog
  .dialog-inner
  > .field-textarea {
  width: 100%;
  resize: vertical;
}

.acktier-workbench .cockpit-root .cockpit-dialog .dialog-footer {
  position: sticky;
  bottom: 0;
  z-index: 1;
  display: flex;
  flex-wrap: wrap;
  justify-content: flex-end;
  gap: 8px;
  margin-top: 4px;
  padding: 12px var(--dialog-gutter) 16px;
  border-top: 1px solid var(--border-divider);
  background: var(--bg-elevated);
}

.acktier-workbench .cockpit-root .cockpit-dialog .dialog-footer .btn-link {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  height: 32px;
  padding: 0 14px;
  border-radius: var(--radius-control);
  border: 1px solid var(--card-border);
  background: var(--button-secondary-bg);
  color: var(--text-primary);
  font-size: 0.75rem;
  font-weight: 550;
}

.acktier-workbench
  .cockpit-root
  .cockpit-dialog
  .dialog-footer
  .btn-link:hover:not(:disabled) {
  background: var(--button-secondary-hover);
  color: var(--text-primary);
}
</style>
