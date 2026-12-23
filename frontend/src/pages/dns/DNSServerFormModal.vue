<script setup lang="ts">
import { translate } from "@/services/i18n";
import Modal from "@/components/ui/Modal.vue";

interface ServerForm {
  id?: number;
  tag?: string;
  enabled?: boolean;
  server_type?: string;
  address?: string;
  address_resolver?: string;
  address_strategy?: string;
  strategy?: string;
  detour?: string;
  client_subnet?: string;
}

defineProps<{
  form: ServerForm;
  saving: boolean;
  types: string[];
  strategies: Record<string, string>;
  detours: string[];
}>();
defineEmits<{ close: []; save: [] }>();
</script>

<template>
  <Modal
    :open="true"
    :title="
      form.id ? translate('编辑 DNS 服务器') : translate('新增 DNS 服务器')
    "
    size="lg"
    :closable="!saving"
    @close="$emit('close')"
  >
    <fieldset :disabled="saving" class="grid min-w-0 gap-3 md:grid-cols-3">
      <label>Tag<input v-model="form.tag" /></label>
      <label
        >{{ translate("类型")
        }}<select v-model="form.server_type">
          <option v-for="item in types" :key="item">{{ item }}</option>
        </select></label
      >
      <label>{{ translate("地址") }}<input v-model="form.address" /></label>
      <label>Address Resolver<input v-model="form.address_resolver" /></label>
      <label
        >Address Strategy<select v-model="form.address_strategy">
          <option value="">{{ translate("留空") }}</option>
          <option
            v-for="(label, value) in strategies"
            :key="value"
            :value="value"
          >
            {{ label }}
          </option>
        </select></label
      >
      <label
        >Strategy<select v-model="form.strategy">
          <option value="">{{ translate("留空") }}</option>
          <option
            v-for="(label, value) in strategies"
            :key="value"
            :value="value"
          >
            {{ label }}
          </option>
        </select></label
      >
      <label
        >Detour<select v-model="form.detour">
          <option v-for="item in detours" :key="item" :value="item">
            {{ item || translate("默认出站") }}
          </option>
        </select></label
      >
      <label>Client Subnet<input v-model="form.client_subnet" /></label>
      <label
        ><input v-model="form.enabled" type="checkbox" />{{
          translate("启用")
        }}</label
      >
    </fieldset>
    <template #footer>
      <button
        class="aw-action-button aw-action-neutral"
        :disabled="saving"
        @click="$emit('close')"
      >
        {{ translate("取消") }}
      </button>
      <button
        class="aw-action-button aw-action-success"
        :disabled="saving"
        @click="$emit('save')"
      >
        {{ translate("保存") }}
      </button>
    </template>
  </Modal>
</template>
