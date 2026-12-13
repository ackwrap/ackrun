<script setup lang="ts">
import { translate } from "@/services/i18n";
import { onMounted, ref } from "vue";
import Button from "@/components/ui/Button.vue";
import CompactRow from "@/components/ui/CompactRow.vue";
import { ackTierCenterApi } from "@/services/acktierCenterApi";
import type { AckTierCenterRequest } from "@/services/acktierCenterApi";
import { writeClipboardText } from "@/utils/clipboard";
import { errorMessage, formatTime } from "../advanced/advancedUi";

const emit = defineEmits<{
  operationError: [cause: unknown];
  addToDraft: [item: AckTierCenterRequest];
}>();
const requests = ref<AckTierCenterRequest[]>();
const error = ref("");
const feedback = ref("");

async function load() {
  try {
    requests.value = await ackTierCenterApi.requests();
  } catch (cause) {
    error.value = errorMessage(cause);
    emit("operationError", cause);
  }
}

async function copyPublicKey(key: string) {
  feedback.value = "";
  try {
    await writeClipboardText(key);
    feedback.value = translate("节点公钥已复制");
  } catch (cause) {
    feedback.value = errorMessage(cause);
  }
}

onMounted(load);
</script>

<template>
  <div class="space-y-3">
    <p class="text-sm text-[var(--text-secondary)]">
      {{ translate("核对设备公钥后可加入策略草稿，由所有者签发授权。") }}
    </p>
    <p v-if="error" role="alert" class="text-sm text-[var(--color-error)]">
      {{ error }}
    </p>
    <p v-else-if="!requests" role="status" class="text-sm">
      {{ translate("正在加载入网申请…") }}
    </p>
    <p
      v-else-if="requests.length === 0"
      class="text-sm text-[var(--text-secondary)]"
    >
      {{ translate("暂无入网申请。") }}
    </p>
    <div
      v-else
      role="region"
      aria-labelledby="acktier-requests-table"
      tabindex="0"
      class="aw-data-table-wrap aw-mobile-table-wrap focus-ring"
    >
      <table
        class="aw-data-table aw-fold-table min-w-[42rem] whitespace-nowrap"
      >
        <caption id="acktier-requests-table" class="sr-only">
          {{
            translate("中心入网申请")
          }}
        </caption>
        <thead>
          <tr>
            <th scope="col" class="aw-mobile-name">{{ translate("设备") }}</th>
            <th scope="col">{{ translate("节点公钥") }}</th>
            <th scope="col">{{ translate("申报网段") }}</th>
            <th scope="col">{{ translate("最近请求") }}</th>
            <th scope="col" class="aw-mobile-status">
              {{ translate("操作") }}
            </th>
          </tr>
        </thead>
        <tbody>
          <CompactRow
            v-for="item in requests"
            :key="item.node_key"
            :label="item.hostname || translate('未命名设备')"
          >
            <td
              :data-label="translate('设备')"
              class="aw-mobile-name min-w-28 whitespace-normal break-words"
            >
              <div class="aw-row-title-text">
                {{ item.hostname || translate("未命名设备") }}
              </div>
              <span class="aw-row-subtitle font-mono">
                {{ item.node_key.slice(0, 18) }}…
              </span>
              <div
                v-if="item.os"
                class="text-xs font-normal text-[var(--text-secondary)]"
              >
                {{ item.os }}
              </div>
            </td>
            <td :data-label="translate('节点公钥')" class="min-w-52">
              <code class="block max-w-60 whitespace-normal break-all text-xs">
                {{ item.node_key }}
              </code>
              <Button
                class="mt-1"
                size="sm"
                :aria-label="
                  translate('复制 {0} 的节点公钥', item.hostname || '设备')
                "
                @click="copyPublicKey(item.node_key)"
              >
                {{ translate("复制公钥") }}
              </Button>
            </td>
            <td
              :data-label="translate('申报网段')"
              class="max-w-56 whitespace-normal break-words font-mono text-xs"
            >
              {{ item.routes?.join("、") || "—" }}
            </td>
            <td :data-label="translate('最近请求')">
              {{ formatTime(item.last_seen) }}
            </td>
            <td :data-label="translate('操作')" class="aw-mobile-status">
              <Button size="sm" @click="emit('addToDraft', item)">{{
                translate("加入草稿")
              }}</Button>
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>
    <p
      v-if="feedback"
      role="status"
      class="text-sm text-[var(--text-secondary)]"
    >
      {{ feedback }}
    </p>
  </div>
</template>
