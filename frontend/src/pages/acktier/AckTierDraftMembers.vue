<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, ref } from "vue";
import Button from "@/components/ui/Button.vue";
import CompactRow from "@/components/ui/CompactRow.vue";
import Modal from "@/components/ui/Modal.vue";
import type { AckTierCenterRequest } from "@/services/acktierCenterApi";
import type { PolicyMember } from "@/services/acktierPolicyApi";
import { errorMessage } from "../advanced/advancedUi";

const props = defineProps<{
  members: PolicyMember[];
  busy: boolean;
  pending?: AckTierCenterRequest;
  add: (member: PolicyMember) => Promise<void>;
  remove: (key: string) => Promise<void>;
}>();
const emit = defineEmits<{ clearRequest: [] }>();
const adding = ref(false);
const request = ref<AckTierCenterRequest>();
const removing = ref<PolicyMember>();
const error = ref("");
const form = ref({
  nodeKey: "",
  name: "",
  ipv4: "",
  ipv6: "",
  tags: "",
  routes: "",
});
const approvedRoutes = ref<string[]>([]);
const alreadyIncluded = computed(() =>
  props.members.some((member) => member.nodeKey === props.pending?.node_key),
);

function openAdd(item?: AckTierCenterRequest) {
  request.value = item;
  form.value = {
    nodeKey: item?.node_key || "",
    name: "",
    ipv4: "",
    ipv6: "",
    tags: "",
    routes: "",
  };
  approvedRoutes.value = [];
  error.value = "";
  adding.value = true;
}

function openRemove(member: PolicyMember) {
  removing.value = member;
  error.value = "";
}

function close() {
  if (props.busy) return;
  adding.value = false;
  removing.value = undefined;
}

async function addMember() {
  const { nodeKey, name, ipv4, ipv6, tags, routes } = form.value;
  const chosenRoutes = [
    ...new Set([
      ...approvedRoutes.value,
      ...routes.split(/\s+/).filter(Boolean),
    ]),
  ];
  error.value = "";
  try {
    await props.add({
      nodeKey: nodeKey.trim(),
      name: name.trim(),
      ipv4,
      ipv6,
      tags: tags.split(/\s+/).filter(Boolean),
      routes: chosenRoutes,
    });
    if (request.value) emit("clearRequest");
    adding.value = false;
  } catch (cause) {
    error.value = errorMessage(cause);
  }
}

async function removeMember() {
  if (!removing.value) return;
  error.value = "";
  try {
    await props.remove(removing.value.nodeKey);
    removing.value = undefined;
  } catch (cause) {
    error.value = errorMessage(cause);
  }
}
</script>

<template>
  <section aria-labelledby="acktier-draft-members" class="space-y-3">
    <div class="flex flex-wrap items-center justify-between gap-2">
      <h4 id="acktier-draft-members" class="text-sm font-semibold">
        {{ translate("草稿成员") }}
      </h4>
      <Button size="sm" :disabled="busy" @click="openAdd()">{{
        translate("手动添加成员")
      }}</Button>
    </div>
    <div
      v-if="pending"
      class="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-[var(--border-default)] p-3"
    >
      <p class="min-w-0 break-words text-sm">
        {{ pending.hostname || translate("申请设备")
        }}{{
          alreadyIncluded
            ? translate("已在当前草稿中")
            : translate("等待加入当前草稿")
        }}
      </p>
      <div class="flex flex-wrap gap-2">
        <Button
          v-if="!alreadyIncluded"
          size="sm"
          variant="primary"
          :disabled="busy"
          @click="openAdd(pending)"
          >{{ translate("核对并加入") }}</Button
        >
        <Button size="sm" :disabled="busy" @click="emit('clearRequest')">{{
          alreadyIncluded ? translate("关闭") : translate("取消加入")
        }}</Button>
      </div>
    </div>
    <p v-if="!members.length" class="text-sm text-[var(--text-secondary)]">
      {{ translate("草稿暂无成员。") }}
    </p>
    <div
      v-else
      role="region"
      aria-labelledby="acktier-draft-members"
      tabindex="0"
      class="aw-data-table-wrap aw-mobile-table-wrap focus-ring"
    >
      <table class="aw-data-table aw-fold-table min-w-[36rem]">
        <thead>
          <tr>
            <th scope="col" class="aw-mobile-name">{{ translate("成员") }}</th>
            <th scope="col" class="aw-mobile-status">
              {{ translate("虚拟地址") }}
            </th>
            <th scope="col">{{ translate("授权网段") }}</th>
            <th scope="col">{{ translate("标签") }}</th>
            <th scope="col">{{ translate("操作") }}</th>
          </tr>
        </thead>
        <tbody>
          <CompactRow
            v-for="member in members"
            :key="member.nodeKey"
            :label="member.name"
          >
            <td
              :data-label="translate('成员')"
              class="aw-mobile-name min-w-24 break-words"
            >
              <div class="aw-row-title-text">{{ member.name }}</div>
            </td>
            <td
              :data-label="translate('虚拟地址')"
              class="aw-mobile-status min-w-24 break-words font-mono text-xs"
            >
              <div>{{ member.ipv4 || "—" }}</div>
              <div v-if="member.ipv6">{{ member.ipv6 }}</div>
            </td>
            <td
              :data-label="translate('授权网段')"
              class="min-w-24 break-words font-mono text-xs"
            >
              {{ member.routes?.join("、") || "—" }}
            </td>
            <td
              :data-label="translate('标签')"
              class="min-w-24 break-words font-mono text-xs"
            >
              {{ member.tags?.join("、") || "—" }}
            </td>
            <td :data-label="translate('操作')" class="aw-mobile-actions">
              <Button
                size="sm"
                variant="danger"
                :disabled="busy"
                :aria-label="translate('移除 ') + member.name"
                @click="openRemove(member)"
                >{{ translate("移除") }}</Button
              >
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>
    <Modal
      :open="adding || !!removing"
      :title="adding ? translate('添加草稿成员') : translate('移除草稿成员')"
      :closable="!busy"
      :close-on-backdrop="false"
      @close="close"
    >
      <form
        class="space-y-3"
        @submit.prevent="adding ? addMember() : removeMember()"
      >
        <fieldset v-if="adding" :disabled="busy" class="space-y-3">
          <label class="block text-sm">
            {{ translate("节点公钥") }}
            <input
              v-model="form.nodeKey"
              :readonly="!!request"
              required
              spellcheck="false"
              class="aw-input mt-1 w-full font-mono text-xs"
              aria-describedby="acktier-member-key-hint"
            />
            <span
              id="acktier-member-key-hint"
              class="mt-1 block text-xs text-[var(--text-secondary)]"
            >
              {{
                translate(
                  "在目标设备运行 acktier owner node-key 核对节点公钥。",
                )
              }}
            </span>
          </label>
          <label class="block text-sm">
            {{ translate("成员名称") }}
            <input
              v-model="form.name"
              class="aw-input mt-1 w-full"
              :placeholder="translate('留空由中心分配')"
            />
          </label>
          <div class="grid gap-3 sm:grid-cols-2">
            <label class="block text-sm">
              {{ translate("虚拟 IPv4") }}
              <input
                v-model="form.ipv4"
                class="aw-input mt-1 w-full"
                :placeholder="translate('自动分配')"
              />
            </label>
            <label class="block text-sm">
              {{ translate("虚拟 IPv6") }}
              <input
                v-model="form.ipv6"
                class="aw-input mt-1 w-full"
                :placeholder="translate('留空由中心处理')"
              />
            </label>
          </div>
          <label class="block text-sm">
            {{ translate("标签") }}
            <input
              v-model="form.tags"
              class="aw-input mt-1 w-full"
              placeholder="tag:server tag:ops"
            />
          </label>
          <fieldset v-if="request?.routes?.length" class="space-y-1">
            <legend class="mb-1 text-sm">
              {{ translate("批准申报网段") }}
            </legend>
            <label
              v-for="route in request.routes"
              :key="route"
              class="flex items-start gap-2 text-sm"
            >
              <input
                v-model="approvedRoutes"
                type="checkbox"
                :value="route"
                class="checkbox checkbox-sm"
              />
              <span class="break-all font-mono">{{ route }}</span>
            </label>
          </fieldset>
          <label class="block text-sm">
            {{ translate("其他授权网段") }}
            <textarea
              v-model="form.routes"
              rows="2"
              class="aw-input mt-1 w-full font-mono"
              :placeholder="translate('每行一个 CIDR')"
            />
          </label>
        </fieldset>
        <p v-else class="break-words text-sm">
          {{ translate("从草稿移除「") }}{{ removing?.name
          }}{{ translate("」？所有者签发并发布新授权后，成员变更才会生效。") }}
        </p>
        <p
          v-if="error"
          role="alert"
          class="break-words text-sm text-[var(--color-error)]"
        >
          {{ error }}
        </p>
        <div class="flex flex-wrap justify-end gap-2">
          <Button :disabled="busy" @click="close">{{
            translate("取消")
          }}</Button>
          <Button
            type="submit"
            :variant="adding ? 'primary' : 'danger'"
            :loading="busy"
          >
            {{ adding ? translate("加入草稿") : translate("移除成员") }}
          </Button>
        </div>
      </form>
    </Modal>
  </section>
</template>
