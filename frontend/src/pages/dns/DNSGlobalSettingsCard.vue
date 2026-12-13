<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, ref } from "vue";
import { ChevronDown, Save, ServerCog } from "lucide-vue-next";
import CardTexture from "@/components/ui/CardTexture.vue";
import { useNarrowViewport } from "@/composables/useNarrowViewport";
import { vSpotlight } from "@/directives/spotlight";

interface GlobalSettings {
  enabled: boolean;
  final: string;
  proxy_final: string;
  strategy: string;
  disable_cache: boolean;
  disable_expire: boolean;
  independent_cache: boolean;
  independent_cache_supported: boolean;
  reverse_mapping: boolean;
  cache_capacity: number;
  client_subnet: string;
  fakeip_enabled: boolean;
  fakeip_inet4_range: string;
  fakeip_inet6_range: string;
}

interface ServerOption {
  tag: string;
  enabled: boolean;
  server_type: string;
  address: string;
}

const global = defineModel<GlobalSettings>({ required: true });
const props = defineProps<{
  servers: ServerOption[];
  strategies: Record<string, string>;
  busy: boolean;
}>();
defineEmits<{ save: [] }>();

const remoteTypes = new Set(["udp", "tcp", "tls", "https", "quic", "h3"]);
const finalServers = computed(() =>
  props.servers.filter(
    (server) => server.enabled && server.server_type !== "fakeip",
  ),
);
const proxyFinalServers = computed(() =>
  props.servers.filter(
    (server) => server.enabled && remoteTypes.has(server.server_type),
  ),
);
const proxyFinalUnavailable = computed(
  () =>
    !!global.value.proxy_final &&
    !proxyFinalServers.value.some(
      (server) => server.tag === global.value.proxy_final,
    ),
);
const narrowMobile = useNarrowViewport();
const expanded = ref(false);
</script>

<template>
  <section
    v-spotlight
    class="aw-textured rounded-xl border border-[var(--border-default)] bg-[var(--bg-surface)]"
    :class="narrowMobile ? 'px-3.5 py-2.5' : 'p-5'"
  >
    <CardTexture variant="circuit" />
    <button
      v-if="narrowMobile"
      type="button"
      class="focus-ring flex w-full items-center gap-2 text-left"
      :aria-expanded="expanded"
      @click="expanded = !expanded"
    >
      <ServerCog :size="16" class="shrink-0 text-[var(--text-primary)]" />
      <span
        class="min-w-0 flex-1 truncate text-sm font-semibold text-[var(--text-primary)]"
      >
        {{ translate("全局设置") }}
      </span>
      <span
        class="rounded-full bg-[var(--button-secondary-bg)] px-2 py-0.5 text-[11px] font-medium"
        :class="
          global.enabled
            ? 'text-[var(--color-success)]'
            : 'text-[var(--text-tertiary)]'
        "
      >
        {{ global.enabled ? translate("启用") : translate("停用") }}
      </span>
      <span
        v-if="global.final"
        class="max-w-24 truncate text-xs text-[var(--text-secondary)]"
      >
        {{ global.final }}
      </span>
      <ChevronDown
        :size="16"
        class="shrink-0 text-[var(--text-secondary)] transition-transform"
        :class="expanded && 'rotate-180'"
      />
    </button>
    <div v-else class="flex justify-between">
      <h3><ServerCog class="inline" /> {{ translate("全局设置") }}</h3>
      <label
        ><input v-model="global.enabled" type="checkbox" />
        {{ translate("启用 DNS 管理") }}</label
      >
    </div>
    <div
      v-show="!narrowMobile || expanded"
      :class="
        narrowMobile
          ? 'mt-2.5 border-t border-[var(--border-light)] pt-2.5'
          : ''
      "
    >
      <label
        v-if="narrowMobile"
        class="mb-2.5 inline-flex items-center gap-2 text-xs"
      >
        <input v-model="global.enabled" type="checkbox" />
        {{ translate("启用 DNS 管理") }}
      </label>
      <div
        class="mt-4 grid gap-3 md:grid-cols-2 xl:grid-cols-3"
        :class="narrowMobile && '!mt-0'"
      >
        <label
          >{{ translate("默认 Server")
          }}<select v-model="global.final">
            <option value="">{{ translate("请选择") }}</option>
            <option
              v-for="server in finalServers"
              :key="server.tag"
              :value="server.tag"
            >
              {{ server.tag }}
            </option>
          </select></label
        >
        <label
          >{{ translate("代理 DNS Final")
          }}<select v-model="global.proxy_final">
            <option value="">{{ translate("自动选择（兼容旧配置）") }}</option>
            <option
              v-if="proxyFinalUnavailable"
              :value="global.proxy_final"
              disabled
            >
              {{ global.proxy_final }}{{ translate("（不可用）") }}
            </option>
            <option
              v-for="server in proxyFinalServers"
              :key="server.tag"
              :value="server.tag"
            >
              {{ server.tag }} · {{ server.server_type }} · {{ server.address }}
            </option>
          </select></label
        >
        <label
          >{{ translate("IP 返回策略")
          }}<select v-model="global.strategy">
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
          >{{ translate("缓存容量")
          }}<input v-model.number="global.cache_capacity" type="number"
        /></label>
        <label>Client Subnet<input v-model="global.client_subnet" /></label>
        <button
          class="aw-action-button aw-action-success self-end justify-self-end px-4"
          :disabled="busy"
          @click="$emit('save')"
        >
          <Save :size="13" />{{ translate("保存全局设置") }}
        </button>
      </div>
      <p class="mt-2 text-xs text-[var(--text-tertiary)]">
        {{
          translate(
            "代理 DNS Final 用于规则或全局代理模式下未命中显式 DNS 规则的真实查询。 未设置 proxy detour 的远程 Server 会由 Ackwrap 强制通过 proxy 发送。",
          )
        }}
      </p>
      <p
        v-if="proxyFinalUnavailable"
        class="mt-2 text-xs text-[var(--color-warning)]"
      >
        {{ translate("当前代理 DNS Final 已失效，请重新选择后保存。") }}
      </p>
      <div class="mt-3 flex flex-wrap gap-4">
        <label
          ><input v-model="global.disable_cache" type="checkbox" />
          disable_cache</label
        >
        <label
          ><input v-model="global.disable_expire" type="checkbox" />
          disable_expire</label
        >
        <label v-if="global.independent_cache_supported"
          ><input v-model="global.independent_cache" type="checkbox" />
          independent_cache</label
        >
        <label
          ><input
            v-model="global.reverse_mapping"
            type="checkbox"
            :disabled="!global.fakeip_enabled"
          />
          reverse_mapping</label
        >
      </div>
      <p
        v-if="!global.fakeip_enabled"
        class="mt-2 text-xs text-[var(--text-tertiary)]"
      >
        {{
          translate(
            "redir-host 模式自动开启 reverse_mapping，为真实 IP 连接提供域名分流信息。",
          )
        }}
      </p>
      <p
        v-if="!global.independent_cache_supported"
        class="mt-2 text-xs text-[var(--text-tertiary)]"
      >
        {{
          translate(
            "当前核心已按 DNS transport 隔离缓存，无需 independent_cache。",
          )
        }}
      </p>
    </div>
  </section>
</template>
