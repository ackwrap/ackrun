<script setup lang="ts">
import { translate } from "@/services/i18n";
import { ref } from "vue";
import { Download } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import Modal from "@/components/ui/Modal.vue";
import AppUpdatePanel from "../settings/AppUpdatePanel.vue";

defineProps<{ disabled: boolean }>();
const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();
const open = ref(false);

function close() {
  open.value = false;
}
</script>

<template>
  <Button :disabled="disabled" @click="open = true">
    <Download :size="14" />{{ translate("检查更新") }}
  </Button>
  <Modal
    :open="open"
    :title="translate('检查 Ackwrap 更新')"
    size="lg"
    @close="close"
  >
    <AppUpdatePanel
      compact
      :disabled="disabled"
      @notify="(message, type) => emit('notify', message, type)"
    />
    <template #footer>
      <Button @click="close">{{ translate("关闭") }}</Button>
    </template>
  </Modal>
</template>
