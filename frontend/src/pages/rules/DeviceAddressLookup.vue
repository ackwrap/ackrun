<script setup lang="ts">
import { computed, ref, watch } from "vue";
import Button from "@/components/ui/Button.vue";
import { api } from "@/services/api";
import { translate } from "@/services/i18n";
import type { DeviceAddressResult } from "@/services/types";
import { splitDeviceRuleValues } from "./deviceRulePreview";

const props = defineProps<{ valuesText: string; disabled?: boolean }>();
const emit = defineEmits<{ update: [values: string] }>();
const identities = computed(() =>
  splitDeviceRuleValues(props.valuesText.split("\n")),
);
const sources = computed(() => [
  ...identities.value.macAddresses,
  ...identities.value.ipCidrs.filter((v) =>
    /^\d+(?:\.\d+){3}(?:\/32)?$/.test(v),
  ),
]);
const result = ref<DeviceAddressResult>();
const loading = ref(false);
const failed = ref(false);
let revision = 0;

watch(sources, () => {
  revision++;
  loading.value = failed.value = false;
  result.value = undefined;
});

async function lookup() {
  const request = ++revision;
  loading.value = true;
  failed.value = false;
  result.value = undefined;
  try {
    const response = await api.lookupDeviceAddresses(sources.value);
    if (request === revision) result.value = response;
  } catch {
    if (request === revision) failed.value = true;
  } finally {
    if (request === revision) loading.value = false;
  }
}

function missing(values: string[]) {
  const known = new Set([
    ...identities.value.macAddresses,
    ...identities.value.ipCidrs.map((value) => value.replace(/\/128$/, "")),
  ]);
  return values.filter((value) => !known.has(value));
}

function append(values: string[]) {
  const extra = missing(values);
  if (extra.length)
    emit("update", [props.valuesText.trim(), ...extra].join("\n"));
}
</script>

<template>
  <div
    v-if="sources.length"
    class="space-y-2 text-xs leading-5 text-[var(--text-secondary)]"
  >
    <p
      v-if="
        !identities.macAddresses.length &&
        !identities.ipCidrs.some((v) => v.includes(':'))
      "
      class="text-[var(--color-warning)]"
    >
      {{ translate("此规则只匹配 IPv4，设备的 IPv6 流量不在保护范围内。") }}
    </p>
    <Button size="sm" :disabled="disabled || loading" @click="lookup">
      {{ loading ? translate("正在查找…") : translate("查找同设备 IPv6") }}
    </Button>
    <p v-if="failed" role="alert" class="text-[var(--color-error)]">
      {{ translate("无法读取 OpenWrt 邻居表，请检查设备地址和路由器支持。") }}
    </p>
    <p v-else-if="result && !result.matches.length" role="status">
      {{ translate("没有可靠匹配。请确认设备在同一局域网且近期在线。") }}
    </p>
    <template v-else-if="result">
      <p>
        {{
          translate("请核对 MAC 和地址。添加只修改草稿，临时 IPv6 可能变化。")
        }}
      </p>
      <div
        v-for="match in result.matches"
        :key="match.source"
        class="space-y-2 rounded-lg bg-[var(--bg-base)] p-3"
      >
        <p class="break-all font-mono">
          <span v-if="match.source !== match.mac">{{ match.source }} → </span>
          {{ match.mac }}
        </p>
        <p v-for="ip in match.ipv6" :key="ip" class="break-all font-mono">
          {{ ip }}
        </p>
        <p v-if="!match.ipv6.length">
          {{ translate("未找到可用的 IPv6 地址") }}
        </p>
        <div class="flex flex-wrap gap-2">
          <Button
            v-if="missing(match.ipv6).length"
            size="sm"
            :disabled="disabled"
            @click="append(match.ipv6)"
          >
            {{ translate("添加 IPv6") }}
          </Button>
          <Button
            v-if="result.mac_allowed && missing([match.mac]).length"
            size="sm"
            :disabled="disabled"
            @click="append([match.mac])"
          >
            {{ translate("添加 MAC（覆盖双栈）") }}
          </Button>
        </div>
      </div>
      <p v-if="result.mac_allowed">
        {{
          translate(
            "确认绑定设备 MAC 后，IPv6 地址变化仍可匹配。排除接口上的流量不受保护。",
          )
        }}
      </p>
      <p v-else class="text-[var(--color-warning)]">
        {{
          translate("当前有来源地址直连例外，不能绑定 MAC。可补充 IPv6 地址。")
        }}
      </p>
    </template>
  </div>
</template>
