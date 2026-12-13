<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onMounted, ref } from "vue";
import Button from "@/components/ui/Button.vue";
import CompactRow from "@/components/ui/CompactRow.vue";
import Modal from "@/components/ui/Modal.vue";
import StatusBadge from "@/components/ui/StatusBadge.vue";
import { ackTierCenterApi } from "@/services/acktierCenterApi";
import type { AckTierCenterKey } from "@/services/acktierCenterApi";
import { writeClipboardText } from "@/utils/clipboard";
import { errorMessage, formatTime } from "../advanced/advancedUi";

const emit = defineEmits<{ operationError: [cause: unknown] }>();
const keys = ref<AckTierCenterKey[]>();
const loadError = ref("");
const notice = ref("");
const created = ref<{ id: string; value: string }>();
const dialog = ref<"create" | "revoke" | null>(null);
const dialogError = ref("");
const pending = ref(false);
const label = ref("");
const ttlHours = ref(24);
const reusable = ref(false);
const revokeTarget = ref<AckTierCenterKey>();

function keyStatus(key: AckTierCenterKey) {
  if (key.revoked)
    return { status: "error", label: translate("已吊销") } as const;
  if (key.expires_at && Date.parse(key.expires_at) <= Date.now())
    return { status: "stopped", label: translate("已过期") } as const;
  if (!key.reusable && key.used_count > 0)
    return { status: "stopped", label: translate("已使用") } as const;
  return { status: "online", label: translate("有效") } as const;
}

const rows = computed(() =>
  (keys.value ?? []).map((key) => ({ key, badge: keyStatus(key) })),
);

async function load() {
  try {
    keys.value = await ackTierCenterApi.keys();
  } catch (cause) {
    loadError.value = errorMessage(cause);
    emit("operationError", cause);
  }
}

function openCreate() {
  label.value = "";
  ttlHours.value = 24;
  reusable.value = false;
  dialogError.value = "";
  dialog.value = "create";
}

function openRevoke(key: AckTierCenterKey) {
  revokeTarget.value = key;
  dialogError.value = "";
  dialog.value = "revoke";
}

function closeDialog() {
  if (!pending.value) dialog.value = null;
}

function showError(cause: unknown) {
  dialogError.value = errorMessage(cause);
  emit("operationError", cause);
}

async function createKey() {
  if (pending.value) return;
  pending.value = true;
  dialogError.value = "";
  try {
    const { key, ...metadata } = await ackTierCenterApi.createKey({
      label: label.value.trim(),
      ttl_hours: ttlHours.value,
      reusable: reusable.value,
    });
    keys.value = [metadata, ...(keys.value ?? [])];
    created.value = { id: metadata.id, value: key };
    notice.value = translate("申请码已生成");
    dialog.value = null;
  } catch (cause) {
    showError(cause);
  } finally {
    pending.value = false;
  }
}

async function revokeKey() {
  const target = revokeTarget.value;
  if (pending.value || !target) return;
  pending.value = true;
  dialogError.value = "";
  try {
    const result = await ackTierCenterApi.revokeKey(target.id);
    keys.value = keys.value?.map((key) =>
      key.id === target.id ? { ...key, revoked: true } : key,
    );
    if (created.value?.id === target.id) created.value = undefined;
    notice.value = result.message;
    dialog.value = null;
  } catch (cause) {
    showError(cause);
  } finally {
    pending.value = false;
  }
}

async function copyCreatedKey() {
  if (!created.value) return;
  try {
    await writeClipboardText(created.value.value);
    notice.value = translate("申请码已复制");
  } catch (cause) {
    notice.value = errorMessage(cause);
  }
}

onMounted(load);
</script>

<template>
  <div class="space-y-3">
    <div
      v-if="keys"
      class="flex flex-wrap items-center justify-between gap-2.5"
    >
      <p class="text-sm text-[var(--text-secondary)]">
        {{ translate("申请码用于提交入网申请，入网需由所有者签发授权。") }}
      </p>
      <Button size="sm" variant="primary" @click="openCreate">{{
        translate("生成申请码")
      }}</Button>
    </div>
    <p v-if="notice" role="status" class="text-sm text-[var(--text-secondary)]">
      {{ notice }}
    </p>
    <div
      v-if="created"
      class="space-y-3 rounded-[var(--radius-lg)] border border-[var(--border-light)] p-3"
    >
      <p class="text-sm">
        {{ translate("请保存申请码，离开此视图后无法再次查看明文。") }}
      </p>
      <code class="block break-all rounded-md bg-[var(--bg-input)] p-2 text-sm">
        {{ created.value }}
      </code>
      <div class="flex flex-wrap gap-2">
        <Button size="sm" @click="copyCreatedKey">{{
          translate("复制申请码")
        }}</Button>
        <Button size="sm" variant="ghost" @click="created = undefined">{{
          translate("隐藏明文")
        }}</Button>
      </div>
    </div>
    <p v-if="loadError" role="alert" class="text-sm text-[var(--color-error)]">
      {{ loadError }}
    </p>
    <p v-else-if="!keys" role="status" class="text-sm">
      {{ translate("正在加载申请码…") }}
    </p>
    <p
      v-else-if="rows.length === 0"
      class="text-sm text-[var(--text-secondary)]"
    >
      {{ translate("暂无申请码。") }}
    </p>
    <div
      v-else
      role="region"
      aria-labelledby="acktier-keys-table"
      tabindex="0"
      class="aw-data-table-wrap aw-mobile-table-wrap focus-ring"
    >
      <table
        class="aw-data-table aw-fold-table aw-with-metric min-w-[36rem] whitespace-nowrap"
      >
        <caption id="acktier-keys-table" class="sr-only">
          {{
            translate("中心申请码记录")
          }}
        </caption>
        <thead>
          <tr>
            <th scope="col" class="aw-mobile-name">{{ translate("备注") }}</th>
            <th scope="col" class="aw-mobile-status">
              {{ translate("状态") }}
            </th>
            <th scope="col" class="aw-mobile-metric">
              {{ translate("类型") }}
            </th>
            <th scope="col">{{ translate("使用次数") }}</th>
            <th scope="col">{{ translate("到期时间") }}</th>
            <th scope="col">{{ translate("操作") }}</th>
          </tr>
        </thead>
        <tbody>
          <CompactRow
            v-for="{ key, badge } in rows"
            :key="key.id"
            :label="key.label || key.id"
          >
            <td
              :data-label="translate('备注')"
              class="aw-mobile-name max-w-48 whitespace-normal break-words"
            >
              <div class="aw-row-title-text">{{ key.label || key.id }}</div>
            </td>
            <td :data-label="translate('状态')" class="aw-mobile-status">
              <StatusBadge
                :status="badge.status"
                :label="badge.label"
                :pulse="false"
                size="sm"
              />
            </td>
            <td :data-label="translate('类型')" class="aw-mobile-metric">
              {{ key.reusable ? translate("可重复") : translate("单次") }}
            </td>
            <td :data-label="translate('使用次数')">{{ key.used_count }}</td>
            <td :data-label="translate('到期时间')">
              {{ formatTime(key.expires_at) }}
            </td>
            <td :data-label="translate('操作')" class="aw-mobile-actions">
              <Button
                v-if="badge.status === 'online'"
                size="sm"
                :aria-label="translate('吊销申请码 {0}', key.label || key.id)"
                @click="openRevoke(key)"
              >
                {{ translate("吊销") }}
              </Button>
              <span v-else>—</span>
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>

    <Modal
      :open="dialog !== null"
      :title="
        dialog === 'create'
          ? translate('生成入网申请码')
          : translate('确认吊销申请码')
      "
      :closable="!pending"
      size="sm"
      @close="closeDialog"
    >
      <p
        v-if="dialogError"
        role="alert"
        class="mb-3 text-sm text-[var(--color-error)]"
      >
        {{ dialogError }}
      </p>
      <form v-if="dialog === 'create'" @submit.prevent="createKey">
        <fieldset :disabled="pending" class="grid min-w-0 gap-4">
          <div>
            <label for="acktier-key-label" class="text-sm">{{
              translate("备注")
            }}</label>
            <input
              id="acktier-key-label"
              v-model="label"
              class="aw-input mt-1 w-full"
              required
            />
          </div>
          <div>
            <label for="acktier-key-ttl" class="text-sm">{{
              translate("有效期（小时）")
            }}</label>
            <p
              id="acktier-key-ttl-hint"
              class="mt-1 text-xs text-[var(--text-secondary)]"
            >
              {{ translate("可填 1 到 720 小时。") }}
            </p>
            <input
              id="acktier-key-ttl"
              v-model.number="ttlHours"
              class="aw-input mt-1 w-full"
              type="number"
              min="1"
              max="720"
              step="1"
              aria-describedby="acktier-key-ttl-hint"
              required
            />
          </div>
          <label class="flex items-center gap-2 text-sm">
            <input
              v-model="reusable"
              type="checkbox"
              class="checkbox checkbox-sm"
            />
            {{ translate("允许重复使用") }}
          </label>
          <div class="flex flex-wrap justify-end gap-2">
            <Button @click="closeDialog">{{ translate("取消") }}</Button>
            <Button variant="primary" type="submit" :loading="pending">{{
              translate("生成")
            }}</Button>
          </div>
        </fieldset>
      </form>
      <div v-else class="space-y-4">
        <p class="break-words text-sm">
          {{ translate("吊销「") }}{{ revokeTarget?.label || revokeTarget?.id
          }}{{ translate("」后，设备将无法再使用这条申请码提交入网申请。") }}
        </p>
        <div class="flex flex-wrap justify-end gap-2">
          <Button :disabled="pending" @click="closeDialog">{{
            translate("取消")
          }}</Button>
          <Button variant="danger" :loading="pending" @click="revokeKey">{{
            translate("确认吊销")
          }}</Button>
        </div>
      </div>
    </Modal>
  </div>
</template>
