<script setup lang="ts">
import {
  onBeforeUnmount,
  onMounted,
  ref,
  useId,
  useTemplateRef,
  watch,
} from "vue";
import Button from "@/components/ui/Button.vue";
import { apiTokenRequired } from "@/services/apiAuth";
import { translate } from "@/services/i18n";
import { sshApi } from "@/services/sshApi";
import type { SSHCredential } from "@/services/sshTypes";

const props = defineProps<{ credential: SSHCredential }>();
const emit = defineEmits<{ close: [] }>();
const dialog = useTemplateRef<HTMLDialogElement>("dialog");
const titleID = useId();
const request = new AbortController();
const password = ref<string | null>(null);
const failed = ref(false);

function clearPassword() {
  request.abort();
  password.value = null;
}

function dismiss() {
  clearPassword();
  dialog.value?.close();
  emit("close");
}

onMounted(async () => {
  dialog.value?.showModal();
  window.addEventListener("pagehide", dismiss);
  try {
    const result = await sshApi.revealCredentialPassword(
      props.credential.id,
      request.signal,
    );
    if (request.signal.aborted) return;
    if (typeof result.password === "string") password.value = result.password;
    else failed.value = true;
  } catch {
    if (!request.signal.aborted) failed.value = true;
  }
});

watch(apiTokenRequired, (required) => {
  if (required) dismiss();
});
onBeforeUnmount(() => {
  window.removeEventListener("pagehide", dismiss);
  clearPassword();
});
</script>

<template>
  <dialog
    ref="dialog"
    class="aw-dialog fixed inset-0 m-auto max-h-[calc(100%-2rem)] w-[calc(100%-2rem)] max-w-[420px] overflow-auto rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-elevated)] text-[var(--text-primary)] shadow-[var(--shadow-xl)]"
    :aria-labelledby="titleID"
    @close="dismiss"
  >
    <header class="border-b border-[var(--border-light)] px-6 py-4">
      <h2 :id="titleID" class="text-base font-semibold">
        {{ translate("查看密码") }}
      </h2>
    </header>
    <div class="space-y-2 px-6 py-4">
      <p class="break-words text-sm text-[var(--text-secondary)]">
        {{ credential.name }}
      </p>
      <pre
        v-if="password !== null"
        class="max-h-52 select-text overflow-auto whitespace-pre-wrap break-all rounded-[var(--radius-lg)] bg-[var(--bg-surface)] p-3 font-mono text-sm"
        >{{ password }}</pre>
      <p v-else-if="!failed" class="text-sm">{{ translate("加载中...") }}</p>
      <p aria-live="polite" class="text-sm text-[var(--color-error)]">
        {{ failed ? translate("读取密码失败，请关闭后重试。") : "" }}
      </p>
    </div>
    <footer
      class="flex justify-end border-t border-[var(--border-light)] px-6 py-4"
    >
      <Button autofocus @click="dismiss">{{ translate("关闭") }}</Button>
    </footer>
  </dialog>
</template>

<style scoped>
dialog::backdrop {
  background: var(--bg-overlay);
}
</style>
