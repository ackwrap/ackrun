<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, onMounted, reactive, ref } from "vue";
import { Copy, KeyRound, Pencil, Plus, Radio, Trash2 } from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import Button from "@/components/ui/Button.vue";
import Card from "@/components/ui/Card.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import Modal from "@/components/ui/Modal.vue";
import Toast from "@/components/ui/Toast.vue";
import { api } from "@/services/api";
import { advancedApi } from "@/services/advancedApi";
import type {
  NodeExposure,
  NodeExposureRequest,
} from "@/services/advancedTypes";
import type { NodeItem } from "@/services/types";
import { writeClipboardText } from "@/utils/clipboard";

interface ExposureForm {
  name: string;
  nodeKey: string;
  listen: string;
  listen_port: number;
  username: string;
  password: string;
  clear_password: boolean;
  enabled: boolean;
}

const items = ref<NodeExposure[]>([]);
const nodes = ref<NodeItem[]>([]);
const loading = ref(true);
const saving = ref(false);
const editing = ref<NodeExposure | null>(null);
const formOpen = ref(false);
const deleting = ref<NodeExposure | null>(null);
const copyingID = ref<number | null>(null);
const message = ref("");
const messageType = ref<"success" | "error" | "info">("success");
const form = reactive<ExposureForm>(emptyForm());

const selectedNode = computed(() =>
  nodes.value.find(
    (node) => nodeKey(node.subscription_id, node.uid) === form.nodeKey,
  ),
);
const nodeGroups = computed(() => {
  const groups = new Map<
    number,
    { subscriptionName: string; nodes: NodeItem[] }
  >();
  for (const node of nodes.value) {
    const group = groups.get(node.subscription_id);
    if (group) {
      group.nodes.push(node);
    } else {
      groups.set(node.subscription_id, {
        subscriptionName:
          node.subscription_name ||
          translate("订阅 #{0}", node.subscription_id),
        nodes: [node],
      });
    }
  }
  return Array.from(groups, ([subscriptionID, group]) => ({
    subscriptionID,
    ...group,
  })).sort((left, right) => right.subscriptionID - left.subscriptionID);
});
const remoteListen = computed(() => !isLoopback(form.listen));

function emptyForm(): ExposureForm {
  return {
    name: "",
    nodeKey: "",
    listen: "127.0.0.1",
    listen_port: 18080,
    username: "",
    password: "",
    clear_password: false,
    enabled: true,
  };
}

function nodeKey(subscriptionID: number, uid: string) {
  return `${subscriptionID}:${uid}`;
}

function show(text: string, type: "success" | "error" | "info" = "success") {
  message.value = text;
  messageType.value = type;
}

function isLoopback(listen: string) {
  const value = listen.trim().toLowerCase();
  return value === "127.0.0.1" || value === "::1";
}

function displayAddress(item: NodeExposure) {
  const listen = item.listen.includes(":") ? `[${item.listen}]` : item.listen;
  return `${item.inbound_type.toUpperCase()} · ${listen}:${item.listen_port}`;
}

async function loadNodes() {
  const result: NodeItem[] = [];
  let offset = 0;
  let total = 0;
  do {
    const page = await api.getNodes({ enabled: true, limit: 200, offset });
    result.push(...page.items);
    total = page.total;
    offset += page.items.length;
  } while (offset < total && offset > 0);
  nodes.value = result;
}

async function load() {
  loading.value = true;
  try {
    const [exposures] = await Promise.all([
      advancedApi.getNodeExposures(),
      loadNodes(),
    ]);
    items.value = exposures;
  } catch (error) {
    show(
      translate(
        "加载失败: {0}",
        error instanceof Error ? error.message : "请求失败",
      ),
      "error",
    );
  } finally {
    loading.value = false;
  }
}

function openCreate() {
  editing.value = null;
  Object.assign(form, emptyForm());
  const firstNode = nodeGroups.value[0]?.nodes[0];
  if (firstNode) {
    form.nodeKey = nodeKey(firstNode.subscription_id, firstNode.uid);
  }
  formOpen.value = true;
}

function openEdit(item: NodeExposure) {
  editing.value = item;
  Object.assign(form, {
    name: item.name,
    nodeKey: nodeKey(item.subscription_id, item.node_uid),
    listen: item.listen,
    listen_port: item.listen_port,
    username: item.username,
    password: "",
    clear_password: false,
    enabled: item.enabled,
  });
  formOpen.value = true;
}

function buildRequest(): NodeExposureRequest {
  const separator = form.nodeKey.indexOf(":");
  const subscriptionID = Number(form.nodeKey.slice(0, separator));
  const uid = form.nodeKey.slice(separator + 1);
  return {
    name: form.name.trim(),
    subscription_id: subscriptionID,
    node_uid: uid,
    inbound_type: "mixed",
    listen: form.listen.trim(),
    listen_port: Number(form.listen_port),
    username: form.clear_password ? "" : form.username.trim(),
    password: form.password,
    clear_password: form.clear_password,
    enabled: form.enabled,
  };
}

async function save() {
  if (saving.value) return;
  if (!form.name.trim() || !form.nodeKey) {
    show(translate("请填写名称并选择目标节点"), "error");
    return;
  }
  saving.value = true;
  try {
    const payload = buildRequest();
    if (editing.value) {
      await advancedApi.updateNodeExposure(editing.value.id, payload);
    } else {
      await advancedApi.createNodeExposure(payload);
    }
    show(
      editing.value ? translate("节点入口已更新") : translate("节点入口已创建"),
    );
    formOpen.value = false;
    await load();
  } catch (error) {
    show(
      translate(
        "保存失败: {0}",
        error instanceof Error ? error.message : "请求失败",
      ),
      "error",
    );
  } finally {
    saving.value = false;
  }
}

async function remove() {
  if (!deleting.value) return;
  const item = deleting.value;
  deleting.value = null;
  try {
    await advancedApi.deleteNodeExposure(item.id);
    show(translate("节点入口已删除"));
    await load();
  } catch (error) {
    show(
      translate(
        "删除失败: {0}",
        error instanceof Error ? error.message : "请求失败",
      ),
      "error",
    );
  }
}

async function copyLink(item: NodeExposure) {
  if (copyingID.value !== null) return;
  copyingID.value = item.id;
  try {
    const { uri } = await advancedApi.getNodeExposureShare(item.id);
    await writeClipboardText(uri);
    show(translate("代理链接已复制"));
  } catch (error) {
    show(
      translate(
        "复制失败: {0}",
        error instanceof Error ? error.message : "请求失败",
      ),
      "error",
    );
  } finally {
    copyingID.value = null;
  }
}

onMounted(load);
</script>

<template>
  <div class="space-y-5">
    <PageHeader :title="translate('节点入口')">
      <template #actions>
        <Button
          variant="primary"
          :disabled="loading || !nodes.length"
          @click="openCreate"
        >
          <template #icon><Plus :size="15" /></template
          >{{ translate("添加入口") }}
        </Button>
      </template>
    </PageHeader>
    <Toast :message="message" :type="messageType" @dismiss="message = ''" />

    <div class="grid gap-4">
      <Card padding="none" spotlight>
        <div
          class="flex items-center justify-between border-b border-[var(--border-light)] px-5 py-4"
        >
          <div>
            <h2 class="text-sm font-semibold">{{ translate("节点入口") }}</h2>
            <p class="mt-1 text-xs text-[var(--text-tertiary)]">
              {{ translate("每个 Mixed 端口固定连接一个节点。") }}
            </p>
          </div>
          <span class="font-mono text-xs text-[var(--text-tertiary)]"
            >{{ items.length }} {{ translate("个入口") }}</span
          >
        </div>

        <div
          v-if="loading"
          class="p-10 text-center text-sm text-[var(--text-secondary)]"
        >
          {{ translate("加载中...") }}
        </div>
        <div v-else-if="!items.length" class="p-10 text-center">
          <Radio :size="30" class="mx-auto text-[var(--text-tertiary)]" />
          <p class="mt-3 text-sm font-medium">
            {{ translate("暂无节点入口") }}
          </p>
          <p class="mt-1 text-xs text-[var(--text-tertiary)]">
            {{ translate("选择节点，分配 Mixed 端口。") }}
          </p>
        </div>
        <div
          v-else
          class="aw-data-table-wrap aw-mobile-table-wrap rounded-none border-0"
        >
          <table class="aw-data-table aw-mobile-table min-w-[820px]">
            <thead>
              <tr>
                <th>{{ translate("名称 / 状态") }}</th>
                <th>{{ translate("目标节点") }}</th>
                <th>{{ translate("代理入口") }}</th>
                <th>{{ translate("认证") }}</th>
                <th class="text-right">{{ translate("操作") }}</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="item in items" :key="item.id">
                <td class="aw-mobile-title">
                  <p class="font-medium text-[var(--text-primary)]">
                    {{ item.name }}
                  </p>
                  <span
                    class="mt-1 inline-flex items-center gap-1.5 text-[11px]"
                    :class="
                      !item.node_exists || !item.node_enabled
                        ? 'text-[var(--color-error)]'
                        : item.enabled
                          ? 'text-[var(--color-success)]'
                          : 'text-[var(--text-tertiary)]'
                    "
                  >
                    <span class="h-1.5 w-1.5 rounded-full bg-current" />
                    {{
                      !item.node_exists || !item.node_enabled
                        ? translate("目标失效")
                        : item.enabled
                          ? translate("已启用")
                          : translate("已停用")
                    }}
                  </span>
                </td>
                <td :data-label="translate('目标节点')" class="aw-mobile-wide">
                  <p
                    class="max-w-60 truncate text-[var(--text-primary)]"
                    :title="item.node_name"
                  >
                    {{ item.node_name || translate("节点不存在") }}
                  </p>
                  <p class="mt-1 text-[11px] text-[var(--text-tertiary)]">
                    {{ item.node_type || "unknown" }} ·
                    {{
                      item.subscription_name ||
                      translate("订阅 #{0}", item.subscription_id)
                    }}
                  </p>
                </td>
                <td
                  :data-label="translate('代理入口')"
                  class="aw-mobile-wide font-mono text-[11px] text-[var(--text-primary)]"
                >
                  {{ displayAddress(item) }}
                </td>
                <td :data-label="translate('认证')">
                  <span
                    v-if="item.username && item.has_password"
                    class="inline-flex items-center gap-1.5"
                  >
                    <KeyRound :size="13" class="text-[var(--color-success)]" />
                    {{ item.username }}
                  </span>
                  <span v-else class="text-[var(--text-tertiary)]">{{
                    translate("无认证")
                  }}</span>
                </td>
                <td class="aw-mobile-actions">
                  <div class="flex justify-end gap-2">
                    <button
                      class="aw-control-action"
                      :title="translate('复制链接')"
                      :disabled="copyingID !== null"
                      @click="copyLink(item)"
                    >
                      <Copy :size="13" />{{
                        copyingID === item.id
                          ? translate("复制中…")
                          : translate("复制链接")
                      }}
                    </button>
                    <button
                      class="aw-control-action"
                      :title="translate('编辑')"
                      @click="openEdit(item)"
                    >
                      <Pencil :size="13" />{{ translate("编辑") }}
                    </button>
                    <button
                      class="aw-control-action aw-action-danger"
                      :title="translate('删除')"
                      @click="deleting = item"
                    >
                      <Trash2 :size="13" />{{ translate("删除") }}
                    </button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </Card>
    </div>

    <Modal
      :open="formOpen"
      :title="editing ? translate('编辑节点入口') : translate('添加节点入口')"
      size="lg"
      @close="formOpen = false"
    >
      <form class="grid gap-4 sm:grid-cols-2" @submit.prevent="save">
        <label class="sm:col-span-2">
          <span class="aw-modal-label text-xs">{{ translate("名称") }}</span>
          <input
            v-model="form.name"
            class="aw-input mt-1 w-full"
            maxlength="100"
            :placeholder="translate('例如：香港节点专线')"
          />
        </label>
        <label class="sm:col-span-2">
          <span class="aw-modal-label text-xs">{{
            translate("目标节点")
          }}</span>
          <select v-model="form.nodeKey" class="aw-input mt-1 w-full">
            <option
              v-if="editing && (!editing.node_exists || !editing.node_enabled)"
              :value="nodeKey(editing.subscription_id, editing.node_uid)"
            >
              {{
                editing.node_exists ? translate("已停用") : translate("已失效")
              }}
              ·
              {{ editing.node_name || editing.node_uid }}
            </option>
            <optgroup
              v-for="group in nodeGroups"
              :key="group.subscriptionID"
              :label="group.subscriptionName"
            >
              <option
                v-for="node in group.nodes"
                :key="`${node.subscription_id}:${node.uid}`"
                :value="nodeKey(node.subscription_id, node.uid)"
              >
                {{ node.name }} · {{ node.type }}
              </option>
            </optgroup>
          </select>
          <p
            v-if="selectedNode"
            class="mt-1 text-[11px] text-[var(--text-tertiary)]"
          >
            {{ translate("绑定") }} {{ selectedNode.subscription_name }}
            {{ translate("中的") }} {{ selectedNode.type }}
            {{ translate("节点") }}
          </p>
        </label>
        <label class="sm:col-span-2">
          <span class="aw-modal-label text-xs">{{
            translate("Mixed 端口")
          }}</span>
          <input
            v-model.number="form.listen_port"
            class="aw-input mt-1 w-full"
            type="number"
            min="1"
            max="65535"
          />
        </label>
        <label class="sm:col-span-2">
          <span class="aw-modal-label text-xs">{{
            translate("监听地址")
          }}</span>
          <input
            v-model="form.listen"
            class="aw-input mt-1 w-full font-mono"
            placeholder="127.0.0.1"
          />
          <p
            v-if="remoteListen"
            class="mt-1 text-[11px] text-[var(--color-warning)]"
          >
            {{ translate("非回环监听必须配置完整认证信息。") }}
          </p>
        </label>
        <label>
          <span class="aw-modal-label text-xs">{{ translate("用户名") }}</span>
          <input
            v-model="form.username"
            class="aw-input mt-1 w-full"
            autocomplete="off"
            :disabled="form.clear_password"
          />
        </label>
        <label>
          <span class="aw-modal-label text-xs">
            {{
              editing?.has_password
                ? translate("新密码（留空不变）")
                : translate("密码")
            }}
          </span>
          <input
            v-model="form.password"
            class="aw-input mt-1 w-full"
            type="password"
            autocomplete="new-password"
            :disabled="form.clear_password"
          />
        </label>
        <label
          v-if="editing?.has_password"
          class="sm:col-span-2 flex items-center gap-2 text-xs text-[var(--text-secondary)]"
        >
          <input v-model="form.clear_password" type="checkbox" />{{
            translate("清除现有认证")
          }}
        </label>
        <label
          class="sm:col-span-2 flex items-center gap-2 rounded-lg border border-[var(--border-default)] p-3 text-sm"
        >
          <input v-model="form.enabled" type="checkbox" />{{
            translate("保存后启用该代理入口")
          }}
        </label>
      </form>
      <template #footer>
        <Button @click="formOpen = false">{{ translate("取消") }}</Button>
        <Button variant="primary" :loading="saving" @click="save">{{
          translate("保存")
        }}</Button>
      </template>
    </Modal>

    <ConfirmDialog
      :open="!!deleting"
      :title="translate('删除节点入口')"
      :message="
        translate(
          '确定删除「{0}」吗？对应代理端口将停止监听。',
          deleting?.name || '',
        )
      "
      :confirm-text="translate('删除')"
      danger
      @confirm="remove"
      @cancel="deleting = null"
    />
  </div>
</template>
