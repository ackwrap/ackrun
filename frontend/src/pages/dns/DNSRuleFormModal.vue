<script setup lang="ts">
import { translate } from "@/services/i18n";
import type { DnsRuleDraft } from "./dnsDraft";
import Button from "@/components/ui/Button.vue";
import Modal from "@/components/ui/Modal.vue";

interface ServerOption {
  tag: string;
  server_type: string;
}

defineProps<{
  form: DnsRuleDraft;
  conditions: string[];
  servers: ServerOption[];
  saving: boolean;
}>();

defineEmits<{ close: []; save: [] }>();

function valuePlaceholder(type: string) {
  switch (type) {
    case "geosite":
      return "cn\ngeolocation-!cn";
    case "rule_set":
      return "geosite-cn";
    case "query_type":
      return "A\nAAAA";
    case "clash_mode":
      return "rule";
    default:
      return "baidu.com\nqq.com";
  }
}

function valueHelp(type: string) {
  if (type === "query_type")
    return translate("每行一个大写查询类型或 0 到 65535 的数字。");
  if (type === "clash_mode")
    return translate("仅填写一个模式，留空使用 rule。");
  if (type === "geosite")
    return translate(
      "每行一个 GeoSite 分类名；保存后生成配置时自动转换为 geosite-* rule_set。",
    );
  if (type === "rule_set")
    return translate(
      "每行一个 rule_set tag，例如 geosite-cn；该规则集必须已配置。",
    );
  return translate("每行一个值。");
}
</script>

<template>
  <Modal
    :open="true"
    :title="form.id ? translate('编辑 DNS 规则') : translate('新增 DNS 规则')"
    size="lg"
    :closable="!saving"
    @close="$emit('close')"
  >
    <fieldset :disabled="saving" class="grid min-w-0 gap-4 md:grid-cols-2">
      <template v-for="(match, index) in form.matches" :key="index">
        <label class="text-sm text-[var(--text-secondary)]">
          {{ translate("匹配条件") }}
          <select v-model="match.type" class="aw-input mt-1 w-full">
            <option
              v-for="condition in conditions"
              :key="condition"
              :value="condition"
              :disabled="
                form.matches.some((m, i) => i !== index && m.type === condition)
              "
            >
              {{ condition }}
            </option>
          </select>
        </label>
        <label v-if="index === 0" class="text-sm text-[var(--text-secondary)]">
          DNS Server
          <select v-model="form.server" class="aw-input mt-1 w-full">
            <option value="">{{ translate("请选择 Server") }}</option>
            <option
              v-for="server in servers"
              :key="server.tag"
              :value="server.tag"
            >
              {{ server.tag }}
            </option>
          </select>
        </label>
        <label class="text-sm text-[var(--text-secondary)] md:col-span-2">
          {{ translate("匹配值") }}
          <textarea
            v-model="match.text"
            :rows="form.matches.length > 1 ? 3 : 6"
            class="aw-input mt-1 w-full resize-y font-mono"
            :placeholder="valuePlaceholder(match.type)"
          />
          <span class="mt-1 block text-xs text-[var(--text-tertiary)]">
            {{ valueHelp(match.type) }}
          </span>
        </label>
      </template>
      <label class="text-sm text-[var(--text-secondary)]">
        Rewrite TTL
        <input
          v-model.number="form.rewrite_ttl"
          type="number"
          min="0"
          class="aw-input mt-1 w-full"
          :placeholder="translate('0 表示不改写')"
        />
      </label>
      <label class="text-sm text-[var(--text-secondary)]">
        Client Subnet
        <input
          v-model="form.client_subnet"
          class="aw-input mt-1 w-full"
          :placeholder="translate('例如 203.0.113.0/24，可留空')"
        />
      </label>
    </fieldset>
    <div
      class="mt-4 flex flex-wrap gap-x-6 gap-y-3 rounded-[var(--radius-lg)] border border-[var(--border-light)] bg-[var(--bg-surface)] px-4 py-3"
    >
      <label class="inline-flex items-center gap-2 text-sm">
        <input v-model="form.enabled" type="checkbox" />
        {{ translate("启用规则") }}
      </label>
      <label class="inline-flex items-center gap-2 text-sm">
        <input v-model="form.disable_cache" type="checkbox" />
        {{ translate("禁用此规则的 DNS 缓存") }}
      </label>
    </div>
    <template #footer>
      <Button :disabled="saving" @click="$emit('close')">{{
        translate("取消")
      }}</Button>
      <Button variant="primary" :loading="saving" @click="$emit('save')">{{
        translate("保存")
      }}</Button>
    </template>
  </Modal>
</template>
