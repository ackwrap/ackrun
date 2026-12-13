<script setup lang="ts">
import { translate } from "@/services/i18n";
import { onMounted, ref } from "vue";
import Button from "@/components/ui/Button.vue";
import Modal from "@/components/ui/Modal.vue";
import type { AckTierCenterRequest } from "@/services/acktierCenterApi";
import {
  ackTierPolicyApi,
  type PolicyACL,
  type PolicyAnalysis,
  type PolicyDraft,
  type PolicyDraftSummary,
  type PolicyMember,
} from "@/services/acktierPolicyApi";
import { errorMessage, formatTime } from "../advanced/advancedUi";
import AckTierDraftMembers from "./AckTierDraftMembers.vue";
import AckTierPolicyReview from "./AckTierPolicyReview.vue";
import AckTierPolicyRules from "./AckTierPolicyRules.vue";

defineProps<{ pending?: AckTierCenterRequest }>();
const emit = defineEmits<{
  operationError: [cause: unknown];
  clearRequest: [];
  openPublication: [];
}>();
const drafts = ref<PolicyDraftSummary[]>([]);
const detail = ref<PolicyDraft>();
const active = ref<Awaited<ReturnType<typeof ackTierPolicyApi.active>>>();
const selected = ref("");
const busy = ref(false);
const error = ref("");
const notice = ref("");
const dialog = ref<"create" | "edit" | "delete">();
const dialogError = ref("");
const importSource = ref(false);
const form = ref({ name: "", note: "", source: "", rebase: false });
const validation = ref<PolicyAnalysis>();

function report(cause: unknown) {
  emit("operationError", cause);
  return errorMessage(cause);
}

async function refresh() {
  if (busy.value) return;
  busy.value = true;
  error.value = "";
  try {
    const [list, current] = await Promise.all([
      ackTierPolicyApi.drafts(),
      ackTierPolicyApi.active(),
    ]);
    const target =
      list.find(({ id }) => id === selected.value)?.id || list[0]?.id || "";
    const draft = target ? await ackTierPolicyApi.draft(target) : undefined;
    drafts.value = list;
    active.value = current;
    detail.value = draft;
    selected.value = target;
  } catch (cause) {
    error.value = report(cause);
  } finally {
    busy.value = false;
  }
}

async function selectDraft(event: Event) {
  const select = event.target as HTMLSelectElement;
  if (busy.value) return;
  busy.value = true;
  error.value = "";
  notice.value = "";
  try {
    const next = await ackTierPolicyApi.draft(select.value);
    detail.value = next;
    selected.value = next.draft.id;
  } catch (cause) {
    select.value = selected.value;
    error.value = report(cause);
  } finally {
    busy.value = false;
  }
}

function updateDetail(result: PolicyDraft) {
  detail.value = result;
  selected.value = result.draft.id;
  const { id, name, note, baseVersion, updatedAt, policy } = result.draft;
  drafts.value = [
    {
      id,
      name,
      note,
      baseVersion,
      updatedAt,
      baseStale: result.analysis.baseStale,
      valid: result.analysis.valid,
      members: policy.members?.length ?? 0,
      aclRules: policy.acl.acls?.length ?? 0,
    },
    ...drafts.value.filter((draft) => draft.id !== id),
  ];
}

async function mutate(
  action: (draft: PolicyDraft["draft"]) => Promise<PolicyDraft>,
  message: string,
) {
  const current = detail.value?.draft;
  if (!current || busy.value) return;
  busy.value = true;
  error.value = "";
  notice.value = "";
  try {
    updateDetail(await action(current));
    notice.value = message;
  } catch (cause) {
    emit("operationError", cause);
    throw cause;
  } finally {
    busy.value = false;
  }
}

const saveACL = (acl: PolicyACL) =>
  mutate(
    (draft) => ackTierPolicyApi.saveACL(draft, acl),
    translate("ACL 已保存到中心草稿"),
  );
const addMember = (member: PolicyMember) =>
  mutate(
    (draft) => ackTierPolicyApi.addMember(draft, member),
    translate("成员已加入中心草稿"),
  );
const removeMember = (key: string) =>
  mutate(
    (draft) => ackTierPolicyApi.removeMember(draft, key),
    translate("成员已从中心草稿移除"),
  );

function openDialog(mode: NonNullable<(typeof dialog)["value"]>) {
  dialog.value = mode;
  dialogError.value = "";
  validation.value = undefined;
  importSource.value = false;
  const current = detail.value;
  form.value =
    mode === "edit" && current
      ? {
          name: current.draft.name,
          note: current.draft.note || "",
          source: current.policyJSON,
          rebase: false,
        }
      : { name: "", note: "", source: "", rebase: false };
}

function closeDialog() {
  if (!busy.value) dialog.value = undefined;
}

async function readPolicyFile(event: Event) {
  const input = event.target as HTMLInputElement;
  const file = input.files?.[0];
  if (!file) return;
  dialogError.value = "";
  validation.value = undefined;
  if (file.size > 512 * 1024 || !file.size) {
    dialogError.value = translate("请选择大小不超过 512 KiB 的 policy.json");
    input.value = "";
    return;
  }
  busy.value = true;
  try {
    form.value.source = await file.text();
  } catch {
    dialogError.value = translate("无法读取策略文件");
  } finally {
    busy.value = false;
    input.value = "";
  }
}

async function validatePolicy() {
  if (busy.value) return;
  busy.value = true;
  dialogError.value = "";
  validation.value = undefined;
  try {
    validation.value = await ackTierPolicyApi.validate(form.value.source);
  } catch (cause) {
    dialogError.value = report(cause);
  } finally {
    busy.value = false;
  }
}

async function submitDraft() {
  if (busy.value) return;
  const mode = dialog.value;
  const { name, note, source, rebase } = form.value;
  dialogError.value = "";
  notice.value = "";
  if (mode === "edit") {
    try {
      await mutate(
        (draft) => ackTierPolicyApi.update(draft, name, note, rebase, source),
        translate("策略草稿已更新"),
      );
      closeDialog();
    } catch (cause) {
      dialogError.value = errorMessage(cause);
    }
    return;
  }
  busy.value = true;
  try {
    if (mode === "create") {
      const next = await ackTierPolicyApi.create(
        name,
        note,
        !!active.value?.hasActive,
        importSource.value ? source : undefined,
      );
      updateDetail(next);
      notice.value = translate("已在中心新建策略草稿");
    } else if (mode === "delete" && detail.value) {
      await ackTierPolicyApi.delete(detail.value.draft);
      drafts.value = drafts.value.filter(({ id }) => id !== selected.value);
      detail.value = undefined;
      selected.value = "";
      notice.value = translate("中心草稿已删除");
    }
    dialog.value = undefined;
  } catch (cause) {
    dialogError.value = report(cause);
  } finally {
    busy.value = false;
  }
}

async function exportDraft() {
  const draft = detail.value?.draft;
  if (!draft || busy.value) return;
  busy.value = true;
  error.value = "";
  notice.value = "";
  try {
    const blob = await ackTierPolicyApi.exportDraft(draft);
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = "policy.json";
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
    notice.value = translate("已导出待签 policy.json");
  } catch (cause) {
    error.value = report(cause);
  } finally {
    busy.value = false;
  }
}

onMounted(refresh);
</script>

<template>
  <div class="min-w-0 space-y-5">
    <div class="flex flex-wrap items-center justify-between gap-2.5">
      <h3 class="text-sm font-semibold">{{ translate("策略草稿") }}</h3>
      <div class="flex flex-wrap gap-2">
        <Button size="sm" :disabled="busy" @click="refresh">{{
          translate("刷新策略")
        }}</Button>
        <Button
          size="sm"
          variant="primary"
          :disabled="!active || busy"
          @click="openDialog('create')"
          >{{ translate("新建草稿") }}</Button
        >
      </div>
    </div>
    <p
      v-if="error"
      role="alert"
      class="break-words text-sm text-[var(--color-error)]"
    >
      {{ error }}
    </p>
    <p v-if="notice" role="status" class="text-sm text-[var(--text-secondary)]">
      {{ notice }}
    </p>
    <p v-if="busy && !active" role="status" class="text-sm">
      {{ translate("正在读取中心策略…") }}
    </p>
    <div
      v-if="active"
      class="rounded-lg border border-[var(--border-default)] p-3"
    >
      <p class="text-sm">
        {{ translate("当前授权") }}
        <span v-if="active.authorization" class="font-mono">
          v{{ active.authorization.version }} ·
          {{
            active.authorization.expired
              ? translate("已过期")
              : translate("有效至 ") +
                formatTime(active.authorization.expiresAt)
          }}
        </span>
        <span v-else class="text-[var(--text-secondary)]">{{
          translate("尚未发布")
        }}</span>
      </p>
      <AckTierPolicyReview
        v-if="active.hasActive"
        :review="active"
        :compiled-label="translate('当前授权规则')"
        class="mt-2"
      />
    </div>
    <p v-if="pending && !detail" class="break-words text-sm">
      {{ translate("先选择或新建草稿，再加入") }}
      {{ pending.hostname || translate("申请设备") }}。
      <Button size="sm" :disabled="busy" @click="emit('clearRequest')">{{
        translate("取消加入")
      }}</Button>
    </p>
    <label v-if="drafts.length" class="block max-w-sm text-sm">
      {{ translate("选择草稿") }}
      <select
        :value="selected"
        :disabled="busy"
        class="aw-select mt-1 w-full"
        @change="selectDraft"
      >
        <option v-if="!selected" disabled value="">
          {{ translate("请选择草稿") }}
        </option>
        <option v-for="draft in drafts" :key="draft.id" :value="draft.id">
          {{ draft.name }} · {{ draft.members }} {{ translate("个成员 ·") }}
          {{ draft.aclRules }} {{ translate("条规则") }}
        </option>
      </select>
    </label>
    <p v-else-if="active && !busy" class="text-sm text-[var(--text-secondary)]">
      {{ translate("暂无策略草稿。") }}
    </p>
    <template v-if="detail">
      <div
        class="flex flex-wrap items-start justify-between gap-3 border-b border-[var(--border-light)] pb-4"
      >
        <div class="min-w-0 space-y-1 break-words text-sm">
          <h4 class="font-semibold">{{ detail.draft.name }}</h4>
          <p v-if="detail.draft.note">{{ detail.draft.note }}</p>
          <p class="text-xs text-[var(--text-secondary)]">
            {{
              detail.draft.baseVersion
                ? translate("基于 v") + detail.draft.baseVersion
                : translate("初始策略")
            }}
            · {{ formatTime(detail.draft.updatedAt) }}
            <span v-if="detail.analysis.baseStale">
              {{ translate("· 当前授权版本已更新") }}</span
            >
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <Button size="sm" :disabled="busy" @click="openDialog('edit')">{{
            translate("编辑策略 JSON")
          }}</Button>
          <Button
            size="sm"
            variant="danger"
            :disabled="busy"
            @click="openDialog('delete')"
            >{{ translate("删除草稿") }}</Button
          >
        </div>
      </div>
      <AckTierPolicyRules
        :key="'acl-' + detail.draft.id"
        :acl="detail.draft.policy.acl"
        :busy="busy"
        :save="saveACL"
      />
      <AckTierDraftMembers
        :key="'members-' + detail.draft.id"
        :members="detail.draft.policy.members"
        :pending="pending"
        :busy="busy"
        :add="addMember"
        :remove="removeMember"
        @clear-request="emit('clearRequest')"
      />
      <div class="space-y-3 border-t border-[var(--border-light)] pt-4">
        <h4 class="text-sm font-semibold">
          {{
            detail.analysis.valid
              ? translate("中心校验通过")
              : translate("中心校验未通过")
          }}
        </h4>
        <AckTierPolicyReview :review="detail.analysis" />
        <div class="flex flex-wrap gap-2">
          <Button
            size="sm"
            variant="primary"
            :disabled="busy || !detail.analysis.valid"
            @click="exportDraft"
            >{{ translate("导出待签策略") }}</Button
          >
          <Button size="sm" :disabled="busy" @click="emit('openPublication')">{{
            translate("前往签名发布")
          }}</Button>
        </div>
        <p class="text-sm text-[var(--text-secondary)]">
          {{
            translate(
              "在所有者设备签发 policy.json，然后上传生成的 authorization.json。",
            )
          }}
        </p>
        <code
          class="block overflow-x-auto break-all rounded-md bg-[var(--bg-inset)] px-2.5 py-1.5 font-mono text-xs"
          >acktier owner sign --dir ./owner --policy ./policy.json --valid-for
          168h</code
        >
      </div>
    </template>
    <Modal
      :open="!!dialog"
      :title="
        dialog === 'edit'
          ? translate('编辑策略 JSON')
          : dialog === 'delete'
            ? translate('删除策略草稿')
            : translate('新建策略草稿')
      "
      :closable="!busy"
      :close-on-backdrop="false"
      size="lg"
      @close="closeDialog"
    >
      <form class="space-y-3" @submit.prevent="submitDraft">
        <fieldset v-if="dialog !== 'delete'" :disabled="busy" class="space-y-3">
          <label class="block text-sm">
            {{ translate("草稿名称") }}
            <input
              v-model.trim="form.name"
              maxlength="64"
              :placeholder="translate('留空使用默认名称')"
              class="aw-input mt-1 w-full"
            />
          </label>
          <label class="block text-sm">
            {{ translate("备注") }}
            <input
              v-model.trim="form.note"
              maxlength="240"
              class="aw-input mt-1 w-full"
            />
          </label>
          <label
            v-if="dialog === 'create'"
            class="flex items-center gap-2 text-sm"
          >
            <input
              v-model="importSource"
              type="checkbox"
              class="checkbox checkbox-sm"
            />
            {{ translate("导入完整 policy.json") }}
          </label>
          <p
            v-if="dialog === 'create' && !importSource"
            class="text-sm text-[var(--text-secondary)]"
          >
            {{
              active?.hasActive
                ? translate("从与当前授权匹配的策略源创建草稿。")
                : translate("在中心创建初始草稿。")
            }}
          </p>
          <template v-if="dialog === 'edit' || importSource">
            <label class="block text-sm">
              {{ translate("读取策略文件") }}
              <input
                type="file"
                accept=".json,application/json"
                class="aw-input mt-1 w-full max-w-full"
                @change="readPolicyFile"
              />
            </label>
            <label class="block text-sm">
              policy.json
              <textarea
                v-model="form.source"
                required
                spellcheck="false"
                rows="12"
                class="aw-input mt-1 w-full font-mono text-xs"
                @input="validation = undefined"
              />
            </label>
            <label
              v-if="dialog === 'edit' && detail?.analysis.baseStale"
              class="flex items-center gap-2 text-sm"
            >
              <input
                v-model="form.rebase"
                type="checkbox"
                class="checkbox checkbox-sm"
              />
              {{ translate("将草稿基准更新为当前授权版本") }}
            </label>
            <Button
              :disabled="busy || !form.source.trim()"
              @click="validatePolicy"
              >{{ translate("交由中心校验") }}</Button
            >
            <div v-if="validation" class="space-y-2">
              <p role="status" class="text-sm">
                {{
                  validation.valid
                    ? translate("中心校验通过")
                    : translate("中心校验未通过")
                }}
              </p>
              <AckTierPolicyReview :review="validation" />
            </div>
          </template>
        </fieldset>
        <p v-else class="break-words text-sm">
          {{ translate("确定删除中心草稿「") }}{{ detail?.draft.name }}」？
        </p>
        <p
          v-if="dialogError"
          role="alert"
          class="break-words text-sm text-[var(--color-error)]"
        >
          {{ dialogError }}
        </p>
        <div class="flex flex-wrap justify-end gap-2">
          <Button :disabled="busy" @click="closeDialog">{{
            translate("取消")
          }}</Button>
          <Button
            type="submit"
            :loading="busy"
            :variant="dialog === 'delete' ? 'danger' : 'primary'"
          >
            {{
              dialog === "delete"
                ? translate("删除草稿")
                : dialog === "edit"
                  ? translate("保存草稿")
                  : translate("创建草稿")
            }}
          </Button>
        </div>
      </form>
    </Modal>
  </div>
</template>
