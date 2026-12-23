<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from "vue";
import Button from "@/components/ui/Button.vue";
import { api } from "@/services/api";
import { translate } from "@/services/i18n";
import type { DeviceAddressResult } from "@/services/types";
import {
  deviceAddressChoices,
  MAX_DEVICE_VALUES,
  splitDeviceRuleValues,
  uniqueRuleValues,
} from "./deviceRulePreview";

function normalizeIPv4Host(value: string): string | null {
  const match = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:\/32)?$/.exec(
    value,
  );
  if (!match) return null;
  const octets = match.slice(1, 5);
  if (
    octets.some((part) => {
      const num = Number(part);
      return part !== String(num) || num < 0 || num > 255;
    })
  ) {
    return null;
  }
  return `${octets.join(".")}/32`;
}

const props = defineProps<{ valuesText: string; disabled?: boolean }>();
const emit = defineEmits<{ update: [values: string] }>();
const draft = computed(() => uniqueRuleValues(props.valuesText));
const remaining = computed(() => MAX_DEVICE_VALUES - draft.value.length);
const identities = computed(() => splitDeviceRuleValues(draft.value));
const ipv4Only = computed(
  () =>
    !identities.value.macAddresses.length &&
    identities.value.ipCidrs.length > 0 &&
    identities.value.ipCidrs.every((value) => {
      const host = value.replace(/\/(?:[1-9]|[12]\d|3[0-2])$/, "");
      return !host.includes("/") && normalizeIPv4Host(host) !== null;
    }),
);
const sources = computed(() => {
  const list = new Set<string>(identities.value.macAddresses);
  for (const value of identities.value.ipCidrs) {
    const ipv4 = normalizeIPv4Host(value);
    if (ipv4) list.add(ipv4);
  }
  return [...list];
});
const sourcesKey = computed(() => sources.value.join("\n"));
const openWrtSupported = ref(false);
const supportError = ref("");
const checkingSupport = ref(false);
const result = ref<DeviceAddressResult>();
const loading = ref(false);
const errorMessage = ref("");
let revision = 0;
let active = true;

async function checkSupport() {
  if (checkingSupport.value) return;
  checkingSupport.value = true;
  try {
    const settings = await api.getGeneralSettings();
    if (!active) return;
    openWrtSupported.value = settings.dnsmasq_takeover_supported;
    supportError.value = "";
  } catch (error: unknown) {
    if (!active) return;
    supportError.value =
      (error instanceof Error && error.message.trim()) ||
      translate("无法读取配置，请重试。");
  } finally {
    if (active) checkingSupport.value = false;
  }
}

onMounted(checkSupport);

onBeforeUnmount(() => {
  active = false;
  revision++;
});

watch(sourcesKey, () => {
  revision++;
  loading.value = false;
  errorMessage.value = "";
  result.value = undefined;
});

async function lookup() {
  if (!openWrtSupported.value || remaining.value < 0) return;
  const request = ++revision;
  loading.value = true;
  errorMessage.value = "";
  result.value = undefined;
  try {
    const response = await api.lookupDeviceAddresses(sources.value);
    if (request === revision) result.value = response;
  } catch (error: unknown) {
    if (request === revision) {
      const detail = error instanceof Error ? error.message.trim() : "";
      errorMessage.value =
        detail ||
        translate("无法读取 OpenWrt 邻居表，请检查设备地址和路由器支持。");
    }
  } finally {
    if (request === revision) loading.value = false;
  }
}

const choices = computed(() => {
  if (!result.value) return [];
  const known = new Set([
    ...identities.value.macAddresses.map((value) => value.toLowerCase()),
    ...identities.value.ipCidrs.map((value) =>
      value.replace(/\/128$/, "").toLowerCase(),
    ),
  ]);
  return deviceAddressChoices(result.value, known);
});
const exceedsCapacity = computed(() =>
  choices.value.some(
    (match) =>
      match.missingIPv6.length > remaining.value ||
      (match.addMAC && remaining.value < 1),
  ),
);

function append(extra: string[]) {
  if (props.disabled || !extra.length || extra.length > remaining.value) return;
  emit("update", [props.valuesText.trim(), ...extra].join("\n"));
}
</script>

<template>
  <div
    v-if="sources.length || ipv4Only || remaining < 0"
    class="space-y-2 text-xs leading-5 text-[var(--text-secondary)]"
  >
    <p v-if="ipv4Only" class="text-[var(--color-warning)]">
      {{ translate("此规则只匹配 IPv4，设备的 IPv6 流量不在保护范围内。") }}
    </p>
    <p
      v-if="openWrtSupported && sources.length > MAX_DEVICE_VALUES"
      role="alert"
      class="text-[var(--color-error)]"
    >
      {{ translate("一次最多查找 128 个设备 IPv4 或 MAC 地址。") }}
    </p>
    <p v-else-if="remaining < 0" role="alert" class="text-[var(--color-error)]">
      {{
        translate(
          "每条设备规则最多 128 项，请移除 {0} 项后再保存。",
          -remaining,
        )
      }}
    </p>
    <div
      v-if="sources.length && supportError"
      class="flex flex-wrap items-center gap-2"
    >
      <p role="alert" class="break-all text-[var(--color-error)]">
        {{ translate("无法检测设备地址查找功能。") }} {{ supportError }}
      </p>
      <Button
        size="sm"
        :disabled="disabled || checkingSupport"
        @click="checkSupport"
      >
        {{ checkingSupport ? translate("正在检测") : translate("重试") }}
      </Button>
    </div>
    <template v-else-if="sources.length && openWrtSupported">
      <Button
        size="sm"
        :disabled="disabled || loading || remaining < 0"
        @click="lookup"
      >
        {{ loading ? translate("正在查找…") : translate("查找同设备 IPv6") }}
      </Button>
      <p v-if="errorMessage" role="alert" class="text-[var(--color-error)]">
        {{ errorMessage }}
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
        <p
          v-if="remaining >= 0 && exceedsCapacity"
          role="alert"
          class="text-[var(--color-warning)]"
        >
          {{
            translate(
              "本条规则还可添加 {0} 项。请先腾出空间或手动选填地址。",
              remaining,
            )
          }}
        </p>
        <div
          v-for="match in choices"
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
              v-if="match.missingIPv6.length"
              size="sm"
              :disabled="disabled || match.missingIPv6.length > remaining"
              @click="append(match.missingIPv6)"
            >
              {{ translate("添加 IPv6") }}
            </Button>
            <Button
              v-if="match.addMAC"
              size="sm"
              :disabled="disabled || remaining < 1"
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
            translate(
              "当前有来源地址直连例外，不能绑定 MAC。可补充 IPv6 地址。",
            )
          }}
        </p>
      </template>
    </template>
  </div>
</template>
