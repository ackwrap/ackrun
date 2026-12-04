<script setup lang="ts">
import { computed, onMounted, ref } from "vue";
import { AckTierClient } from "@acktier-openwrt/client.js";
import type { AckTierBridge } from "@acktier-openwrt/client.js";
import { displayLanguage } from "@/services/i18n";
import {
  ackTierCenterApi,
  type AckTierCenterNode,
} from "@/services/acktierCenterApi";
import { ackTierWorkbenchBridge } from "@/services/acktierWorkbench";
import AckTierCenterPanel from "./AckTierCenterPanel.vue";

const props = defineProps<{
  deleteEnrollment?: AckTierBridge["deleteEnrollment"];
}>();
const centerNodes = ref<AckTierCenterNode[] | null>(null);
const capabilities = {
  get policy(): "host" | false {
    return centerNodes.value === null ? false : "host";
  },
  advertiseRoutes: false,
  setExitNode: false,
};
const bridge = computed(() =>
  ackTierWorkbenchBridge(
    displayLanguage.value,
    capabilities,
    props.deleteEnrollment,
  ),
);

onMounted(async () => {
  const center = await ackTierCenterApi.status().catch(() => null);
  if (center?.status === "available") centerNodes.value = center.nodes;
});
</script>

<template>
  <div
    class="acktier-workbench min-w-0 overflow-hidden rounded-[var(--radius-card)] border border-[var(--border-default)]"
  >
    <AckTierClient
      :key="`${displayLanguage}:${Boolean(deleteEnrollment)}`"
      :bridge="bridge"
    >
      <template #policy>
        <AckTierCenterPanel
          v-if="centerNodes !== null"
          :initial-nodes="centerNodes"
          @access-lost="centerNodes = null"
        />
      </template>
    </AckTierClient>
  </div>
</template>

<style scoped>
.acktier-workbench {
  --aw-mesh-surface: var(--bg-surface);
  --aw-mesh-subtle: var(--bg-subtle);
  --aw-mesh-hover: var(--bg-hover);
  --aw-mesh-muted: var(--text-secondary);
  --aw-mesh-strong-border: var(--border-strong);
  color-scheme: inherit;
}

.acktier-workbench :deep(.cockpit-root) {
  --bg-canvas: var(--bg-base);
  --bg-surface: var(--aw-mesh-surface);
  --bg-panel-alt: var(--bg-elevated);
  --bg-subtle: var(--aw-mesh-subtle);
  --bg-hover: var(--aw-mesh-hover);
  --border-hairline: var(--border-default);
  --border-faint: var(--border-light);
  --border-strong: var(--aw-mesh-strong-border);
  --card-shadow: var(--shadow-card);
  --topo-canvas: var(--bg-elevated);
  --topo-dot: var(--border-default);
  --text-main: var(--text-primary);
  --text-muted: var(--aw-mesh-muted);
  --text-dim: var(--text-tertiary);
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
  --btn-err-bg-hover: var(--color-error-bg);
  --btn-err-shadow: none;
  --status-ok: var(--color-success);
  --status-mesh: var(--accent-blue);
  --status-warn: var(--color-warning);
  --status-err: var(--color-error);
  --status-off: var(--text-disabled);
  --scrollbar-track: var(--bg-base);
  --scrollbar-thumb: var(--border-strong);
  --log-bg: var(--bg-base);
  --log-text: var(--text-primary);
  --log-hover: var(--aw-mesh-hover);
  --panel-radius: var(--radius-card);
  --workspace-width: none;
  min-height: 0;
  font-family: inherit;
}

.acktier-workbench :deep(.topbar) {
  position: static;
  background: var(--header-bg);
}

.acktier-workbench :deep(.topbar-inner) {
  display: flex;
  min-height: 44px;
  min-width: 0;
  padding-block: 0;
  justify-content: flex-start;
}

.acktier-workbench :deep(.brand-lockup),
.acktier-workbench :deep(.topbar-status),
.acktier-workbench :deep(.topbar-right) {
  display: none;
}

.acktier-workbench :deep(.main-nav[role="tablist"]) {
  min-width: 0;
  width: 100%;
  justify-content: flex-start;
  overflow-x: auto;
  padding-block-end: 0;
  border: 0;
}

.acktier-workbench :deep(.main-nav .nav-item[role="tab"]) {
  min-height: 44px;
  border: 0;
  border-radius: 0;
  background: transparent;
}

.acktier-workbench :deep(.main-nav .nav-item[aria-selected="true"]) {
  color: var(--color-primary);
}
</style>
