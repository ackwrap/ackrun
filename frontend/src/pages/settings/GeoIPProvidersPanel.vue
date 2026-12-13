<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onMounted, ref } from "vue";
import { Edit, MapPin, Plus, Star, Trash2 } from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import Modal from "@/components/ui/Modal.vue";
import { useNarrowViewport } from "@/composables/useNarrowViewport";
import { api } from "@/services/api";
import type {
  GeoIPFieldMapping,
  GeoIPProvider,
  GeoIPProviderTemplate,
} from "@/services/types";

const emit = defineEmits<{
  notify: [message: string, type?: "success" | "error" | "info"];
}>();
const isNarrowViewport = useNarrowViewport();
const providers = ref<GeoIPProvider[]>([]);
const templates = ref<GeoIPProviderTemplate[]>([]);
const loading = ref(true);
const editing = ref<GeoIPProvider | null>(null);
const deleting = ref<GeoIPProvider | null>(null);
const formName = ref("");
const formTemplate = ref("ip.sb");
const formURL = ref("");
const formIPParameter = ref("");
const formMapping = ref("{}");
const formEnabled = ref(true);
const formDefault = ref(false);
const customForm = computed(
  () => formTemplate.value === "custom" || !!editing.value?.id,
);
const input =
  "aw-input w-full outline-none focus:border-[var(--color-primary)]";

async function load() {
  loading.value = true;
  try {
    const response = await api.getGeoIPProviders();
    providers.value = response.items;
    templates.value = response.templates;
  } catch (error: any) {
    emit(
      "notify",
      translate("加载 GeoIP Provider 失败: {0}", error.message),
      "error",
    );
  } finally {
    loading.value = false;
  }
}

function applyTemplate(key: string) {
  const template = templates.value.find((item) => item.key === key);
  if (!template) return;
  formName.value = template.key === "custom" ? "" : template.name;
  formURL.value = template.url || "";
  formIPParameter.value = template.ip_parameter || "";
  formMapping.value = JSON.stringify(template.mapping || {}, null, 2);
}

function openCreate() {
  editing.value = {} as GeoIPProvider;
  formTemplate.value = templates.value[0]?.key || "custom";
  formEnabled.value = true;
  formDefault.value = false;
  applyTemplate(formTemplate.value);
}

function openEdit(item: GeoIPProvider) {
  if (item.builtin) return;
  editing.value = item;
  formName.value = item.name;
  formTemplate.value = item.template || "custom";
  formURL.value = item.url || "";
  formIPParameter.value = item.ip_parameter || "";
  formMapping.value = JSON.stringify(item.mapping || {}, null, 2);
  formEnabled.value = item.enabled;
  formDefault.value = item.is_default;
}

function requestFor(
  item: GeoIPProvider,
  changes: Partial<{ enabled: boolean; is_default: boolean }> = {},
) {
  return {
    name: item.name,
    template: item.template,
    url: item.url,
    ip_parameter: item.ip_parameter,
    mapping: item.mapping,
    enabled: changes.enabled ?? item.enabled,
    is_default: changes.is_default ?? item.is_default,
  };
}

async function saveProvider() {
  let mapping: GeoIPFieldMapping;
  try {
    mapping = JSON.parse(formMapping.value || "{}");
  } catch {
    emit("notify", translate("JSON 字段映射格式无效"), "error");
    return;
  }
  try {
    const body = {
      name: formName.value,
      template: formTemplate.value,
      url: formURL.value,
      ip_parameter: formIPParameter.value,
      mapping,
      enabled: formEnabled.value,
      is_default: formDefault.value,
    };
    if (editing.value?.id)
      await api.updateGeoIPProvider(editing.value.id, body);
    else await api.createGeoIPProvider(body);
    editing.value = null;
    emit("notify", translate("GeoIP Provider 已保存"));
    await load();
  } catch (error: any) {
    emit("notify", translate("保存失败: {0}", error.message), "error");
  }
}

async function toggle(item: GeoIPProvider) {
  try {
    await api.updateGeoIPProvider(
      item.id,
      requestFor(item, { enabled: !item.enabled }),
    );
    await load();
  } catch (error: any) {
    emit("notify", translate("更新失败: {0}", error.message), "error");
  }
}

async function makeDefault(item: GeoIPProvider) {
  try {
    await api.updateGeoIPProvider(
      item.id,
      requestFor(item, { enabled: true, is_default: true }),
    );
    emit("notify", translate("默认 GeoIP Provider 已切换为 {0}", item.name));
    await load();
  } catch (error: any) {
    emit("notify", translate("切换失败: {0}", error.message), "error");
  }
}

async function removeProvider() {
  if (!deleting.value) return;
  try {
    await api.deleteGeoIPProvider(deleting.value.id);
    deleting.value = null;
    emit("notify", translate("GeoIP Provider 已删除"));
    await load();
  } catch (error: any) {
    emit("notify", translate("删除失败: {0}", error.message), "error");
  }
}

onMounted(load);
</script>

<template>
  <section
    class="flex h-full flex-col rounded-[var(--radius-xl)] border border-[var(--border-default)] bg-[var(--bg-surface)] p-5 shadow-[var(--shadow-card)]"
  >
    <div class="mb-4 flex items-center justify-between gap-3">
      <div class="flex items-center gap-2">
        <MapPin :size="18" class="text-[var(--color-primary)]" />
        <h2 class="font-semibold">GeoIP Provider</h2>
      </div>
      <Button size="sm" variant="secondary" @click="openCreate"
        ><Plus :size="14" />{{ translate("添加 Provider") }}</Button
      >
    </div>
    <p class="mb-3 text-xs text-[var(--text-secondary)]">
      {{
        translate(
          "出口 IP 与路由追踪页面从这里读取已启用接口；自定义接口由后端直连请求，不经过当前代理节点。",
        )
      }}
    </p>
    <ul
      v-if="isNarrowViewport"
      class="divide-y divide-[var(--border-light)] border-t border-[var(--border-light)]"
    >
      <li
        v-if="loading && !providers.length"
        class="py-3 text-center text-sm text-[var(--text-secondary)]"
      >
        {{ translate("加载中...") }}
      </li>
      <li
        v-for="provider in providers"
        :key="provider.id"
        class="flex items-center gap-1 py-1.5 last:pb-0"
      >
        <div class="min-w-0 flex-1 [overflow-wrap:anywhere]">
          <div
            class="line-clamp-2 text-sm font-semibold"
            :title="provider.name"
          >
            {{ provider.name }}
          </div>
          <div class="text-[13px] leading-5 text-[var(--text-secondary)]">
            {{ provider.builtin ? translate("内置") : provider.template }}
            <span
              v-if="provider.is_default"
              class="text-[var(--color-primary)]"
            >
              · {{ translate("默认") }}
            </span>
          </div>
        </div>
        <template v-if="!provider.builtin">
          <button
            class="focus-ring grid size-10 shrink-0 place-items-center rounded-full text-[var(--text-secondary)]"
            :aria-label="`${translate('编辑')} ${provider.name}`"
            @click="openEdit(provider)"
          >
            <Edit :size="17" />
          </button>
          <button
            class="focus-ring grid size-10 shrink-0 place-items-center rounded-full text-[var(--color-error)]"
            :aria-label="`${translate('删除')} ${provider.name}`"
            @click="deleting = provider"
          >
            <Trash2 :size="17" />
          </button>
        </template>
        <button
          class="focus-ring grid size-10 shrink-0 place-items-center rounded-full"
          :class="
            provider.is_default
              ? 'text-[var(--color-primary)]'
              : 'text-[var(--text-tertiary)]'
          "
          :aria-label="`${provider.name} · ${translate('设为默认')}`"
          :aria-pressed="provider.is_default"
          :aria-disabled="provider.is_default"
          @click="!provider.is_default && makeDefault(provider)"
        >
          <Star
            :size="19"
            :fill="provider.is_default ? 'currentColor' : 'none'"
          />
        </button>
        <label class="grid h-11 shrink-0 place-items-center pl-1">
          <input
            type="checkbox"
            role="switch"
            class="aw-switch focus-ring"
            :aria-label="`${provider.name} · ${translate('启用')}`"
            :checked="provider.enabled"
            @click.prevent="toggle(provider)"
          />
        </label>
      </li>
    </ul>
    <div
      v-else
      class="aw-data-table-wrap aw-mobile-table-wrap min-h-[170px] flex-1"
    >
      <table
        class="aw-data-table aw-mobile-table aw-mobile-compact-row h-full min-w-[700px]"
      >
        <thead>
          <tr>
            <th>{{ translate("名称") }}</th>
            <th>{{ translate("类型") }}</th>
            <th>{{ translate("状态") }}</th>
            <th>{{ translate("默认") }}</th>
            <th>{{ translate("操作") }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-if="loading">
            <td colspan="5" class="text-center">
              {{ translate("加载中...") }}
            </td>
          </tr>
          <tr v-for="provider in providers" v-else :key="provider.id">
            <td class="aw-mobile-name">{{ provider.name }}</td>
            <td
              :data-label="translate('类型')"
              class="aw-mobile-inline aw-mobile-meta-a"
            >
              {{ provider.builtin ? translate("内置") : provider.template }}
            </td>
            <td :data-label="translate('状态')" class="aw-mobile-status">
              <button
                class="aw-action-button aw-action-neutral"
                @click="toggle(provider)"
              >
                {{ provider.enabled ? translate("停用") : translate("启用") }}
              </button>
            </td>
            <td
              :data-label="translate('默认')"
              class="aw-mobile-nolabel aw-mobile-meta-b"
            >
              <button
                class="aw-action-button aw-action-neutral"
                :disabled="provider.is_default"
                @click="makeDefault(provider)"
              >
                {{
                  provider.is_default
                    ? translate("当前默认")
                    : translate("设为默认")
                }}
              </button>
            </td>
            <td class="aw-mobile-actions">
              <div class="flex gap-1">
                <button
                  class="aw-action-button aw-action-neutral"
                  :title="translate('编辑')"
                  :disabled="provider.builtin"
                  @click="openEdit(provider)"
                >
                  <Edit :size="13" />
                </button>
                <button
                  class="aw-action-button aw-action-danger"
                  :title="translate('删除')"
                  :disabled="provider.builtin"
                  @click="deleting = provider"
                >
                  <Trash2 :size="13" />
                </button>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
  </section>

  <Modal
    :open="!!editing"
    :title="
      editing?.id
        ? translate('编辑 GeoIP Provider')
        : translate('添加 GeoIP Provider')
    "
    size="lg"
    @close="editing = null"
  >
    <div class="grid gap-4">
      <label class="text-sm"
        >{{ translate("预置模板")
        }}<select
          v-model="formTemplate"
          :class="input"
          :disabled="!!editing?.id"
          @change="applyTemplate(formTemplate)"
        >
          <option
            v-for="template in templates"
            :key="template.key"
            :value="template.key"
          >
            {{ template.name }}
          </option>
        </select></label
      >
      <label class="text-sm"
        >{{ translate("名称") }}<input v-model.trim="formName" :class="input"
      /></label>
      <template v-if="customForm">
        <label class="text-sm"
          >HTTPS URL<input
            v-model.trim="formURL"
            :class="input"
            placeholder="https://api.example.com/geo/{ip}"
        /></label>
        <label class="text-sm"
          >{{ translate("IP 查询参数名")
          }}<input
            v-model.trim="formIPParameter"
            :class="input"
            :placeholder="translate('URL 含 {ip} 时可留空')"
        /></label>
        <label class="text-sm"
          >{{ translate("JSON 字段映射")
          }}<textarea
            v-model="formMapping"
            :class="input"
            class="min-h-52 font-mono text-xs"
            spellcheck="false"
          />
        </label>
      </template>
      <div class="flex flex-wrap gap-5 text-sm">
        <label class="flex items-center gap-2"
          ><input v-model="formEnabled" type="checkbox" />{{
            translate("启用")
          }}</label
        ><label class="flex items-center gap-2"
          ><input v-model="formDefault" type="checkbox" />{{
            translate("设为默认")
          }}</label
        >
      </div>
      <p class="text-xs text-[var(--text-tertiary)]">
        {{
          translate(
            "字段路径使用点号，例如 data.country；数组下标使用数字，例如 data.0.location。至少配置 country 或 country_code。",
          )
        }}
      </p>
    </div>
    <template #footer
      ><Button variant="secondary" @click="editing = null">{{
        translate("取消")
      }}</Button
      ><Button @click="saveProvider">{{ translate("保存") }}</Button></template
    >
  </Modal>
  <ConfirmDialog
    :open="!!deleting"
    :title="translate('删除 GeoIP Provider')"
    :message="translate('确定删除“{0}”吗？', deleting?.name || '')"
    @confirm="removeProvider"
    @cancel="deleting = null"
  />
</template>
