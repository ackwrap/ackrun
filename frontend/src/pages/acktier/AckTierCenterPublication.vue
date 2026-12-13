<script setup lang="ts">
import { translate } from "@/services/i18n";
import { onMounted, ref } from "vue";
import Button from "@/components/ui/Button.vue";
import Modal from "@/components/ui/Modal.vue";
import { ackTierCenterApi } from "@/services/acktierCenterApi";
import type { AckTierCenterPublication } from "@/services/acktierCenterApi";
import {
  ackTierPolicyApi,
  type PolicyPublication,
  type PolicyReview,
  type PublicationPreview,
} from "@/services/acktierPolicyApi";
import { errorMessage, formatTime } from "../advanced/advancedUi";
import AckTierPolicyReview from "./AckTierPolicyReview.vue";

const emit = defineEmits<{ operationError: [cause: unknown] }>();
const publication = ref<AckTierCenterPublication>();
const loadError = ref("");
const formError = ref("");
const publishError = ref("");
const notice = ref("");
const fileInput = ref<HTMLInputElement>();
const file = ref<File>();
const pendingPublish = ref<{ body: string; preview: PublicationPreview }>();
const reviewing = ref(false);
const publishing = ref(false);
const history = ref<PolicyPublication[]>();
const historyError = ref("");
const loadingVersion = ref("");
const versionReview = ref<{ version: string; review: PolicyReview }>();
const maxFileBytes = 1024 * 1024;

async function loadPublication() {
  try {
    publication.value = await ackTierCenterApi.publication();
    loadError.value = "";
  } catch (cause) {
    loadError.value = errorMessage(cause);
    emit("operationError", cause);
  }
}

function selectFile(event: Event) {
  file.value = (event.target as HTMLInputElement).files?.[0];
  formError.value = "";
  notice.value = "";
}

async function loadHistory() {
  try {
    history.value = await ackTierPolicyApi.history();
    historyError.value = "";
  } catch (cause) {
    historyError.value = errorMessage(cause);
    emit("operationError", cause);
  }
}

async function inspectVersion(version: string) {
  if (loadingVersion.value) return;
  loadingVersion.value = version;
  historyError.value = "";
  try {
    versionReview.value = {
      version,
      review: await ackTierPolicyApi.publication(version),
    };
  } catch (cause) {
    historyError.value = errorMessage(cause);
    emit("operationError", cause);
  } finally {
    loadingVersion.value = "";
  }
}

function checkEnvelope(body: string) {
  try {
    const envelope: unknown = JSON.parse(body);
    return (
      !!envelope &&
      typeof envelope === "object" &&
      Object.keys(envelope).length === 2 &&
      "payload" in envelope &&
      typeof envelope.payload === "string" &&
      !!envelope.payload &&
      "signature" in envelope &&
      typeof envelope.signature === "string" &&
      !!envelope.signature
    );
  } catch {
    return false;
  }
}

async function reviewPublish() {
  if (reviewing.value || publishing.value) return;
  const selected = file.value;
  if (!selected || selected.size === 0 || selected.size > maxFileBytes) {
    formError.value = translate("请选择大小不超过 1 MiB 的已签授权 JSON 文件");
    return;
  }
  formError.value = "";
  publishError.value = "";
  reviewing.value = true;
  try {
    const body = await selected.text();
    if (!checkEnvelope(body)) {
      formError.value = translate("请选择所有者签发的 authorization.json");
      return;
    }
    const preview = await ackTierPolicyApi.previewPublication(body);
    if (!preview.valid) {
      formError.value = preview.reason || translate("中心未通过签名授权校验");
      return;
    }
    pendingPublish.value = { body, preview };
  } catch (cause) {
    formError.value = errorMessage(cause);
    emit("operationError", cause);
  } finally {
    reviewing.value = false;
  }
}

function closeConfirmation() {
  if (!publishing.value) pendingPublish.value = undefined;
}

async function publish() {
  const selected = pendingPublish.value;
  if (!selected || publishing.value) return;
  publishing.value = true;
  publishError.value = "";
  try {
    const result = await ackTierPolicyApi.publish(selected.body);
    publication.value = { version: result.version };
    notice.value = result.idempotent
      ? translate("组网授权 v{0} 已是当前版本", result.version)
      : translate("已发布组网授权 v{0}", result.version);
    pendingPublish.value = undefined;
    file.value = undefined;
    if (fileInput.value) fileInput.value.value = "";
    await Promise.all([loadPublication(), loadHistory()]);
  } catch (cause) {
    publishError.value = errorMessage(cause);
    emit("operationError", cause);
  } finally {
    publishing.value = false;
  }
}

onMounted(() => Promise.all([loadPublication(), loadHistory()]));
</script>

<template>
  <div class="space-y-4">
    <dl
      v-if="publication?.version"
      class="flex flex-wrap gap-x-6 gap-y-2 text-sm"
    >
      <div>
        <dt class="text-xs text-[var(--text-secondary)]">
          {{ translate("中心当前授权") }}
        </dt>
        <dd class="mt-1 font-mono">v{{ publication.version }}</dd>
      </div>
      <div v-if="publication.expires_at">
        <dt class="text-xs text-[var(--text-secondary)]">
          {{ translate("有效期至") }}
        </dt>
        <dd class="mt-1">{{ formatTime(publication.expires_at) }}</dd>
      </div>
    </dl>
    <p v-else-if="publication" class="text-sm text-[var(--text-secondary)]">
      {{ translate("中心尚未发布组网授权。") }}
    </p>
    <p v-if="loadError" role="alert" class="text-sm text-[var(--color-error)]">
      {{ loadError }}
    </p>
    <p v-if="notice" role="status" class="text-sm text-[var(--text-secondary)]">
      {{ notice }}
    </p>
    <form class="max-w-lg space-y-3" @submit.prevent="reviewPublish">
      <div>
        <label for="acktier-publication-file" class="text-sm">{{
          translate("已签授权文件")
        }}</label>
        <p
          id="acktier-publication-hint"
          class="mt-1 text-xs text-[var(--text-secondary)]"
        >
          {{
            translate("选择所有者签发的 authorization.json，由中心验签并发布。")
          }}
        </p>
        <input
          id="acktier-publication-file"
          ref="fileInput"
          type="file"
          accept=".json,application/json"
          :aria-describedby="
            formError
              ? 'acktier-publication-hint acktier-publication-error'
              : 'acktier-publication-hint'
          "
          :aria-invalid="!!formError"
          class="aw-input mt-2 w-full min-w-0 max-w-full text-xs"
          :disabled="publishing || reviewing"
          required
          @change="selectFile"
        />
      </div>
      <p
        v-if="formError"
        id="acktier-publication-error"
        role="alert"
        class="text-sm text-[var(--color-error)]"
      >
        {{ formError }}
      </p>
      <Button
        type="submit"
        size="sm"
        variant="primary"
        :disabled="publishing"
        :loading="reviewing"
      >
        {{ translate("预览已签授权") }}
      </Button>
    </form>
    <section
      class="space-y-2 border-t border-[var(--border-light)] pt-3"
      aria-labelledby="acktier-publication-history"
    >
      <h3 id="acktier-publication-history" class="text-sm font-semibold">
        {{ translate("发布历史") }}
      </h3>
      <p
        v-if="historyError"
        role="alert"
        class="text-sm text-[var(--color-error)]"
      >
        {{ historyError }}
      </p>
      <p
        v-if="history && !history.length"
        class="text-sm text-[var(--text-secondary)]"
      >
        {{ translate("暂无发布记录。") }}
      </p>
      <ul v-if="history?.length" class="divide-y divide-[var(--border-light)]">
        <li
          v-for="entry in history"
          :key="entry.version"
          class="flex flex-wrap items-center justify-between gap-2 py-2 text-sm"
        >
          <div>
            <span class="font-mono">v{{ entry.version }}</span>
            <span v-if="entry.active" class="font-medium">
              {{ translate("· 当前授权") }}</span
            >
            <span v-if="entry.expired" class="text-[var(--color-error)]">
              {{ translate("· 已过期") }}</span
            >
            <p class="text-xs text-[var(--text-secondary)]">
              {{ formatTime(entry.publishedAt) }} · {{ entry.members }}
              {{ translate("个成员 ·") }} {{ entry.rules }}
              {{ translate("条规则") }}
            </p>
          </div>
          <Button
            size="sm"
            :loading="loadingVersion === entry.version"
            :disabled="!!loadingVersion"
            :aria-label="
              translate('查看 v') + entry.version + translate(' 的规则')
            "
            @click="inspectVersion(entry.version)"
            >{{ translate("查看规则") }}</Button
          >
        </li>
      </ul>
    </section>
    <Modal
      :open="!!pendingPublish"
      :closable="!publishing"
      :title="translate('确认发布组网授权')"
      size="lg"
      @close="closeConfirmation"
    >
      <p class="break-words text-sm">
        {{
          pendingPublish?.preview.idempotent
            ? translate("该文件与当前授权相同。")
            : translate("中心已验证签名。确认后发布")
        }}
        <strong>v{{ pendingPublish?.preview.authorization?.version }}</strong>
        <span v-if="pendingPublish?.preview.authorization?.expiresAt">
          {{ translate("· 有效至") }}
          {{ formatTime(pendingPublish.preview.authorization.expiresAt) }}
        </span>
      </p>
      <AckTierPolicyReview
        v-if="pendingPublish"
        :review="pendingPublish.preview"
        class="mt-3"
      />
      <p
        v-if="publishError"
        role="alert"
        class="mt-3 text-sm text-[var(--color-error)]"
      >
        {{ publishError }}
      </p>
      <div class="mt-4 flex flex-wrap justify-end gap-2">
        <Button :disabled="publishing" @click="closeConfirmation">{{
          translate("取消")
        }}</Button>
        <Button variant="primary" :loading="publishing" @click="publish">{{
          translate("确认发布")
        }}</Button>
      </div>
    </Modal>
    <Modal
      :open="!!versionReview"
      :title="translate('授权 v') + versionReview?.version"
      size="lg"
      @close="versionReview = undefined"
    >
      <AckTierPolicyReview
        v-if="versionReview"
        :review="versionReview.review"
        :compiled-label="translate('该版本访问规则')"
      />
    </Modal>
  </div>
</template>
