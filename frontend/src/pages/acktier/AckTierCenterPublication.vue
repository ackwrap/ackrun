<script setup lang="ts">
import { onMounted, ref } from "vue";
import Button from "@/components/ui/Button.vue";
import Modal from "@/components/ui/Modal.vue";
import { ackTierCenterApi } from "@/services/acktierCenterApi";
import type { AckTierCenterPublication } from "@/services/acktierCenterApi";
import { errorMessage, formatTime } from "../advanced/advancedUi";

const emit = defineEmits<{ operationError: [cause: unknown] }>();
const publication = ref<AckTierCenterPublication>();
const loadError = ref("");
const formError = ref("");
const publishError = ref("");
const notice = ref("");
const fileInput = ref<HTMLInputElement>();
const file = ref<File>();
const confirming = ref(false);
const publishing = ref(false);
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
}

function reviewPublish() {
  if (!file.value || file.value.size === 0 || file.value.size > maxFileBytes) {
    formError.value = "请选择大小不超过 1 MiB 的已签授权 JSON 文件";
    return;
  }
  formError.value = "";
  publishError.value = "";
  confirming.value = true;
}

function closeConfirmation() {
  if (!publishing.value) confirming.value = false;
}

async function publish() {
  const selected = file.value;
  if (!selected || publishing.value) return;
  publishing.value = true;
  publishError.value = "";
  try {
    const result = await ackTierCenterApi.publish(await selected.text());
    publication.value = { version: result.version };
    notice.value = `已发布组网授权 v${result.version}`;
    confirming.value = false;
    file.value = undefined;
    if (fileInput.value) fileInput.value.value = "";
    await loadPublication();
  } catch (cause) {
    publishError.value = errorMessage(cause);
    emit("operationError", cause);
  } finally {
    publishing.value = false;
  }
}

onMounted(loadPublication);
</script>

<template>
  <div class="space-y-4">
    <dl
      v-if="publication?.version"
      class="flex flex-wrap gap-x-6 gap-y-2 text-sm"
    >
      <div>
        <dt class="text-xs text-[var(--text-secondary)]">中心当前授权</dt>
        <dd class="mt-1 font-mono">v{{ publication.version }}</dd>
      </div>
      <div v-if="publication.expires_at">
        <dt class="text-xs text-[var(--text-secondary)]">有效期至</dt>
        <dd class="mt-1">{{ formatTime(publication.expires_at) }}</dd>
      </div>
    </dl>
    <p v-else-if="publication" class="text-sm text-[var(--text-secondary)]">
      中心尚未发布组网授权。
    </p>
    <p v-if="loadError" role="alert" class="text-sm text-[var(--color-error)]">
      {{ loadError }}
    </p>
    <p v-if="notice" role="status" class="text-sm text-[var(--text-secondary)]">
      {{ notice }}
    </p>
    <form class="max-w-lg space-y-3" @submit.prevent="reviewPublish">
      <div>
        <label for="acktier-publication-file" class="text-sm"
          >已签授权文件</label
        >
        <p
          id="acktier-publication-hint"
          class="mt-1 text-xs text-[var(--text-secondary)]"
        >
          选择所有者签发的 authorization.json，由中心验签并发布。
        </p>
        <input
          id="acktier-publication-file"
          ref="fileInput"
          type="file"
          accept=".json,application/json"
          aria-describedby="acktier-publication-hint"
          class="aw-input mt-2 w-full max-w-full"
          :disabled="publishing"
          required
          @change="selectFile"
        />
      </div>
      <p
        v-if="formError"
        role="alert"
        class="text-sm text-[var(--color-error)]"
      >
        {{ formError }}
      </p>
      <Button type="submit" variant="primary" :disabled="publishing">
        发布已签授权
      </Button>
    </form>
    <Modal
      :open="confirming"
      :closable="!publishing"
      title="确认发布组网授权"
      size="sm"
      @close="closeConfirmation"
    >
      <p class="break-words text-sm">
        发布「{{ file?.name }}」后，中心将按文件更新组网成员和访问规则。
      </p>
      <p
        v-if="publishError"
        role="alert"
        class="mt-3 text-sm text-[var(--color-error)]"
      >
        {{ publishError }}
      </p>
      <div class="mt-4 flex flex-wrap justify-end gap-2">
        <Button :disabled="publishing" @click="closeConfirmation">取消</Button>
        <Button variant="primary" :loading="publishing" @click="publish"
          >确认发布</Button
        >
      </div>
    </Modal>
  </div>
</template>
