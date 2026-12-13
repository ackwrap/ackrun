<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, ref } from "vue";
import Button from "@/components/ui/Button.vue";
import CompactRow from "@/components/ui/CompactRow.vue";
import Modal from "@/components/ui/Modal.vue";
import OrderButtons from "@/components/ui/OrderButtons.vue";
import StatusBadge from "@/components/ui/StatusBadge.vue";
import type { PolicyACL, PolicyRule } from "@/services/acktierPolicyApi";
import { errorMessage } from "../advanced/advancedUi";

const props = defineProps<{
  acl: PolicyACL;
  busy: boolean;
  save: (acl: PolicyACL) => Promise<void>;
}>();

const rules = computed(() => props.acl.acls ?? []);
const dialog = ref<"rule" | "aliases" | "remove">();
const editIndex = ref(-1);
const form = ref({ action: "accept", proto: "", src: "", dst: "" });
const groups = ref("");
const hosts = ref("");
const error = ref("");
const title = computed(() => {
  if (dialog.value === "aliases") return translate("分组和地址别名");
  if (dialog.value === "remove") return translate("删除 ACL 规则");
  return editIndex.value < 0
    ? translate("新增 ACL 规则")
    : translate("编辑 ACL 规则");
});

function editRule(index = -1) {
  const rule = rules.value[index];
  editIndex.value = index;
  form.value = {
    action: rule?.action.trim().toLowerCase() || "accept",
    proto: rule?.proto ?? "",
    src: rule?.src?.join("\n") ?? "",
    dst: rule?.dst?.join("\n") ?? "",
  };
  error.value = "";
  dialog.value = "rule";
}

function editAliases() {
  groups.value = JSON.stringify(props.acl.groups ?? {}, null, 2);
  hosts.value = JSON.stringify(props.acl.hosts ?? {}, null, 2);
  error.value = "";
  dialog.value = "aliases";
}

function confirmRemove(index: number) {
  editIndex.value = index;
  error.value = "";
  dialog.value = "remove";
}

function close() {
  if (props.busy) return;
  dialog.value = undefined;
  error.value = "";
}

function selectors(text: string) {
  return text
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean);
}

async function save(next: PolicyACL) {
  error.value = "";
  try {
    await props.save(next);
    dialog.value = undefined;
  } catch (cause) {
    error.value = errorMessage(cause);
  }
}

async function submitRule() {
  const src = selectors(form.value.src);
  const dst = selectors(form.value.dst);
  if (!src.length || !dst.length) {
    error.value = translate("来源和目的都至少需要一项");
    return;
  }
  const next = [...rules.value];
  const rule: PolicyRule = {
    action: form.value.action,
    proto: form.value.proto.trim(),
    src,
    dst,
  };
  if (editIndex.value < 0) next.push(rule);
  else next[editIndex.value] = rule;
  await save({ ...props.acl, acls: next });
}

async function submitAliases() {
  try {
    const groupMap = JSON.parse(groups.value);
    const hostMap = JSON.parse(hosts.value);
    if (
      [groupMap, hostMap].some(
        (value) => !value || typeof value !== "object" || Array.isArray(value),
      )
    ) {
      throw new Error();
    }
    await save({ ...props.acl, groups: groupMap, hosts: hostMap });
  } catch {
    error.value = translate("分组和地址别名都必须是 JSON 对象");
  }
}

async function move(index: number, offset: number) {
  const next = [...rules.value];
  const [rule] = next.splice(index, 1);
  if (!rule) return;
  next.splice(index + offset, 0, rule);
  await save({ ...props.acl, acls: next });
}

function remove() {
  return save({
    ...props.acl,
    acls: rules.value.filter((_, index) => index !== editIndex.value),
  });
}
</script>

<template>
  <section aria-labelledby="acktier-acl-rules" class="space-y-3">
    <div class="flex flex-wrap items-center justify-between gap-2">
      <h4 id="acktier-acl-rules" class="text-sm font-semibold">
        {{ translate("ACL 规则") }}
      </h4>
      <div class="flex flex-wrap gap-2">
        <Button size="sm" :disabled="busy" @click="editAliases">{{
          translate("分组和地址别名")
        }}</Button>
        <Button
          size="sm"
          variant="primary"
          :disabled="busy"
          @click="editRule()"
        >
          {{ translate("新增规则") }}
        </Button>
      </div>
    </div>
    <p
      v-if="error && !dialog"
      role="alert"
      class="break-words text-sm text-[var(--color-error)]"
    >
      {{ error }}
    </p>
    <p v-if="!rules.length" class="text-sm text-[var(--text-secondary)]">
      {{ translate("草稿没有放行规则，中心编译后将拒绝组网流量。") }}
    </p>
    <div
      v-else
      role="region"
      aria-labelledby="acktier-acl-rules"
      tabindex="0"
      class="aw-data-table-wrap aw-mobile-table-wrap focus-ring"
    >
      <table
        class="aw-data-table aw-fold-table aw-with-lead aw-with-metric min-w-[42rem]"
      >
        <thead>
          <tr>
            <th scope="col" class="aw-mobile-sort">{{ translate("顺序") }}</th>
            <th scope="col" class="aw-mobile-name">{{ translate("来源") }}</th>
            <th scope="col" class="aw-mobile-metric">
              {{ translate("协议") }}
            </th>
            <th scope="col">{{ translate("目的及端口") }}</th>
            <th scope="col" class="aw-mobile-status">
              {{ translate("动作") }}
            </th>
            <th scope="col">{{ translate("操作") }}</th>
          </tr>
        </thead>
        <tbody>
          <CompactRow
            v-for="(rule, index) in rules"
            :key="index"
            :label="`${translate('规则')} #${index + 1}`"
          >
            <td
              :data-label="translate('顺序')"
              class="aw-mobile-sort font-mono"
            >
              {{ index + 1 }}
            </td>
            <td
              :data-label="translate('来源')"
              class="aw-mobile-name min-w-24 break-words font-mono text-xs"
            >
              <div class="aw-row-title-text">
                {{ rule.src?.join("、") || "—" }}
              </div>
              <span class="aw-row-subtitle font-mono">
                → {{ rule.dst?.join("、") || "—" }}
              </span>
            </td>
            <td
              :data-label="translate('协议')"
              class="aw-mobile-metric whitespace-nowrap"
            >
              {{ rule.proto || translate("任意") }}
            </td>
            <td
              :data-label="translate('目的及端口')"
              class="min-w-24 break-words font-mono text-xs"
            >
              {{ rule.dst?.join("、") || "—" }}
            </td>
            <td
              :data-label="translate('动作')"
              class="aw-mobile-status whitespace-nowrap"
            >
              <StatusBadge
                :status="
                  rule.action.trim().toLowerCase() === 'drop'
                    ? 'error'
                    : 'online'
                "
                :label="
                  rule.action.trim().toLowerCase() === 'drop'
                    ? translate('拒绝')
                    : translate('放行')
                "
                :pulse="false"
                size="sm"
              />
            </td>
            <td :data-label="translate('操作')" class="aw-mobile-actions">
              <div
                class="flex flex-wrap items-center gap-1.5 whitespace-nowrap"
              >
                <OrderButtons
                  :up-disabled="busy || index === 0"
                  :down-disabled="busy || index === rules.length - 1"
                  @up="move(index, -1)"
                  @down="move(index, 1)"
                />
                <Button size="sm" :disabled="busy" @click="editRule(index)">{{
                  translate("编辑")
                }}</Button>
                <Button
                  size="sm"
                  variant="danger"
                  :disabled="busy"
                  @click="confirmRemove(index)"
                  >{{ translate("删除") }}</Button
                >
              </div>
            </td>
          </CompactRow>
        </tbody>
      </table>
    </div>
    <Modal
      :open="!!dialog"
      :title="title"
      :closable="!busy"
      :close-on-backdrop="false"
      @close="close"
    >
      <form
        class="space-y-3"
        @submit.prevent="
          dialog === 'aliases'
            ? submitAliases()
            : dialog === 'remove'
              ? remove()
              : submitRule()
        "
      >
        <fieldset v-if="dialog === 'rule'" :disabled="busy" class="space-y-3">
          <div class="grid gap-3 sm:grid-cols-2">
            <label class="block text-sm">
              {{ translate("动作") }}
              <select v-model="form.action" class="aw-select mt-1 w-full">
                <option value="accept">{{ translate("放行") }}</option>
                <option value="drop">{{ translate("拒绝") }}</option>
              </select>
            </label>
            <div>
              <label for="acktier-acl-proto" class="block text-sm">{{
                translate("协议")
              }}</label>
              <input
                id="acktier-acl-proto"
                v-model="form.proto"
                class="aw-input mt-1 w-full"
                :placeholder="translate('任意')"
                aria-describedby="acktier-acl-proto-hint"
              />
              <span
                id="acktier-acl-proto-hint"
                class="mt-1 block text-xs text-[var(--text-secondary)]"
              >
                {{ translate("可填 tcp、udp、icmp 或协议号") }}
              </span>
            </div>
          </div>
          <div>
            <label for="acktier-acl-src" class="block text-sm">{{
              translate("来源")
            }}</label>
            <textarea
              id="acktier-acl-src"
              v-model="form.src"
              required
              rows="3"
              class="aw-input mt-1 w-full font-mono"
              aria-describedby="acktier-acl-src-hint"
            />
            <span
              id="acktier-acl-src-hint"
              class="mt-1 block text-xs text-[var(--text-secondary)]"
            >
              {{ translate("每行一项，例如 *、group:ops、tag:server 或 CIDR") }}
            </span>
          </div>
          <div>
            <label for="acktier-acl-dst" class="block text-sm">{{
              translate("目的及端口")
            }}</label>
            <textarea
              id="acktier-acl-dst"
              v-model="form.dst"
              required
              rows="3"
              class="aw-input mt-1 w-full font-mono"
              aria-describedby="acktier-acl-dst-hint"
            />
            <span
              id="acktier-acl-dst-hint"
              class="mt-1 block text-xs text-[var(--text-secondary)]"
            >
              {{
                translate("每行一项，例如 tag:server:22,443 或 [fd00::1]:443")
              }}
            </span>
          </div>
        </fieldset>
        <fieldset
          v-else-if="dialog === 'aliases'"
          :disabled="busy"
          class="space-y-3"
        >
          <label class="block text-sm">
            {{ translate("分组 JSON") }}
            <textarea
              v-model="groups"
              required
              spellcheck="false"
              rows="4"
              class="aw-input mt-1 w-full font-mono"
              aria-describedby="acktier-acl-group-hint"
            />
            <code
              id="acktier-acl-group-hint"
              class="text-xs text-[var(--text-secondary)]"
              >{"group:ops":["tag:admin"]}</code
            >
          </label>
          <label class="block text-sm">
            {{ translate("地址别名 JSON") }}
            <textarea
              v-model="hosts"
              required
              spellcheck="false"
              rows="4"
              class="aw-input mt-1 w-full font-mono"
              aria-describedby="acktier-acl-host-hint"
            />
            <code
              id="acktier-acl-host-hint"
              class="text-xs text-[var(--text-secondary)]"
              >{"office":"192.168.10.0/24"}</code
            >
          </label>
        </fieldset>
        <p v-else class="text-sm">
          {{ translate("确定删除草稿中的第") }} {{ editIndex + 1 }}
          {{ translate("条规则？") }}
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
            :variant="dialog === 'remove' ? 'danger' : 'primary'"
            :loading="busy"
          >
            {{
              dialog === "remove"
                ? translate("删除规则")
                : translate("保存 ACL")
            }}
          </Button>
        </div>
      </form>
    </Modal>
  </section>
</template>
