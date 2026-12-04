<script setup lang="ts">
import { translate } from "@/services/i18n";
import { onMounted, ref } from "vue";
import { RefreshCw } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import Card from "@/components/ui/Card.vue";
import StatusBadge from "@/components/ui/StatusBadge.vue";
import { ApiRequestError } from "@/services/api";
import { ackTierCenterApi } from "@/services/acktierCenterApi";
import type {
  AckTierCenterNode,
  AckTierCenterRequest,
} from "@/services/acktierCenterApi";
import { errorMessage, formatTime } from "../advanced/advancedUi";
import AckTierCenterKeys from "./AckTierCenterKeys.vue";
import AckTierCenterRequests from "./AckTierCenterRequests.vue";
import AckTierCenterPublication from "./AckTierCenterPublication.vue";
import AckTierCenterPolicy from "./AckTierCenterPolicy.vue";

const views = [
  ["nodes", translate("设备")],
  ["requests", translate("入网申请")],
  ["policy", translate("ACL 与策略")],
  ["keys", translate("申请码")],
  ["publication", translate("签名发布")],
] as const;
defineProps<{ showUnconfigured?: boolean }>();

const view = ref<(typeof views)[number][0]>("nodes");
const nodes = ref<AckTierCenterNode[] | null>(null);
const checking = ref(false);
const centerError = ref("");
const refreshVersion = ref(0);
const pendingRequest = ref<AckTierCenterRequest>();

function addToDraft(item: AckTierCenterRequest) {
  pendingRequest.value = item;
  view.value = "policy";
}

async function refreshCenter() {
  if (checking.value) return;
  checking.value = true;
  try {
    const status = await ackTierCenterApi.status();
    nodes.value = status.status === "available" ? status.nodes : null;
    centerError.value = "";
    refreshVersion.value++;
  } catch (cause) {
    nodes.value = null;
    centerError.value = errorMessage(cause);
  } finally {
    checking.value = false;
  }
}

function handleOperationError(cause: unknown) {
  if (
    cause instanceof ApiRequestError &&
    ["ACKTIER_CENTER_FORBIDDEN", "ACKTIER_CENTER_UNCONFIGURED"].includes(
      cause.code,
    )
  ) {
    nodes.value = null;
    centerError.value = cause.message;
  }
}

onMounted(refreshCenter);
</script>

<template>
  <Card
    v-if="nodes !== null || centerError || showUnconfigured"
    class="min-w-0"
  >
    <section aria-labelledby="acktier-center-title">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div class="flex flex-wrap items-center gap-3">
          <h2 id="acktier-center-title" class="text-sm font-semibold">
            {{ translate("中心管理") }}
          </h2>
          <StatusBadge
            v-if="nodes !== null"
            status="online"
            :label="translate('已授权')"
            :pulse="false"
          />
        </div>
        <Button :loading="checking" @click="refreshCenter">
          <template #icon><RefreshCw :size="14" aria-hidden="true" /></template>
          {{ translate("刷新中心") }}
        </Button>
      </div>

      <p
        v-if="centerError"
        role="alert"
        class="mt-3 break-words text-sm text-[var(--color-error)]"
      >
        {{ centerError }}
      </p>
      <p
        v-else-if="nodes === null && showUnconfigured && !checking"
        class="mt-3 text-sm text-[var(--text-secondary)]"
      >
        {{ translate("尚未配置 AckTier 中心管理。") }}
      </p>

      <template v-if="nodes !== null">
        <div
          role="group"
          :aria-label="translate('中心管理视图')"
          class="my-4 flex flex-wrap gap-2 border-b border-[var(--border-light)] pb-3"
        >
          <Button
            v-for="[id, label] in views"
            :key="id"
            :variant="view === id ? 'primary' : 'ghost'"
            :aria-pressed="view === id"
            @click="view = id"
          >
            {{ label }}
          </Button>
        </div>

        <template v-if="view === 'nodes'">
          <p
            v-if="nodes.length === 0"
            class="text-sm text-[var(--text-secondary)]"
          >
            {{ translate("暂无组网设备。") }}
          </p>
          <div
            v-else
            role="region"
            aria-labelledby="acktier-devices-table"
            tabindex="0"
            class="aw-data-table-wrap focus-ring"
          >
            <table class="aw-data-table min-w-[42rem] whitespace-nowrap">
              <caption id="acktier-devices-table" class="sr-only">
                {{
                  translate("中心组网设备")
                }}
              </caption>
              <thead>
                <tr>
                  <th scope="col">{{ translate("设备") }}</th>
                  <th scope="col">{{ translate("状态") }}</th>
                  <th scope="col">{{ translate("虚拟地址") }}</th>
                  <th scope="col">{{ translate("已授权网段") }}</th>
                  <th scope="col">{{ translate("最后在线") }}</th>
                </tr>
              </thead>
              <tbody>
                <tr v-for="node in nodes" :key="node.id">
                  <th
                    scope="row"
                    class="min-w-28 whitespace-normal break-words"
                  >
                    <div>{{ node.name || node.hostname || node.id }}</div>
                    <div
                      v-if="node.os"
                      class="mt-0.5 text-xs font-normal text-[var(--text-secondary)]"
                    >
                      {{ node.os
                      }}<template
                        v-if="
                          node.name &&
                          node.hostname &&
                          node.name !== node.hostname
                        "
                      >
                        · {{ node.hostname }}
                      </template>
                    </div>
                  </th>
                  <td>
                    <StatusBadge
                      :status="
                        node.key_revoked
                          ? 'error'
                          : node.online
                            ? 'online'
                            : 'offline'
                      "
                      :label="
                        node.key_revoked
                          ? translate('已撤权')
                          : node.online
                            ? translate('在线')
                            : translate('离线')
                      "
                      :pulse="false"
                      size="sm"
                    />
                  </td>
                  <td class="font-mono text-xs">
                    <div v-if="node.ipv4">{{ node.ipv4 }}</div>
                    <div v-if="node.ipv6">{{ node.ipv6 }}</div>
                    <span v-if="!node.ipv4 && !node.ipv6">—</span>
                  </td>
                  <td
                    class="max-w-56 whitespace-normal break-words font-mono text-xs"
                  >
                    {{ node.routes?.join("、") || "—" }}
                  </td>
                  <td>{{ formatTime(node.last_seen) }}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </template>
        <AckTierCenterRequests
          v-else-if="view === 'requests'"
          :key="refreshVersion"
          @operation-error="handleOperationError"
          @add-to-draft="addToDraft"
        />
        <AckTierCenterPolicy
          v-else-if="view === 'policy'"
          :key="refreshVersion"
          :pending="pendingRequest"
          @operation-error="handleOperationError"
          @clear-request="pendingRequest = undefined"
          @open-publication="view = 'publication'"
        />
        <AckTierCenterKeys
          v-else-if="view === 'keys'"
          :key="refreshVersion"
          @operation-error="handleOperationError"
        />
        <AckTierCenterPublication
          v-else
          :key="refreshVersion"
          @operation-error="handleOperationError"
        />
      </template>
    </section>
  </Card>
</template>
