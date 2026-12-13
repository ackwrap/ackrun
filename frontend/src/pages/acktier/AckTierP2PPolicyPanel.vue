<script setup lang="ts">
import { computed, onMounted, ref, useId } from "vue";
import { Copy, Plus, RefreshCw } from "lucide-vue-next";
import type { NodeStatus } from "@acktier-openwrt/client.js";
import Button from "@/components/ui/Button.vue";
import Card from "@/components/ui/Card.vue";
import CompactRow from "@/components/ui/CompactRow.vue";
import Modal from "@/components/ui/Modal.vue";
import OrderButtons from "@/components/ui/OrderButtons.vue";
import StatusBadge from "@/components/ui/StatusBadge.vue";
import type { PolicyACL, PolicyRule } from "@/services/acktierPolicyApi";
import { advancedApi } from "@/services/advancedApi";
import type {
  AckTierDecentralizedStatus,
  AckTierP2PInviteResponse,
  AckTierP2PPolicySnapshot,
  AckTierPendingJoin,
} from "@/services/advancedTypes";
import { ApiRequestError } from "@/services/api";
import { translate } from "@/services/i18n";
import { writeClipboardText } from "@/utils/clipboard";
import { errorMessage, formatTime } from "../advanced/advancedUi";

interface P2PPolicyMemberView {
  id?: number | string;
  nodeKey: string;
  name: string;
  ipv4?: string;
  ipv6?: string;
  routes?: string[];
  tags?: string[];
}

const props = defineProps<{
  decentralized?: AckTierDecentralizedStatus | null;
  nodeStatus?: NodeStatus | null;
}>();

const emit = defineEmits<{
  updated: [status: AckTierDecentralizedStatus];
}>();

const uid = useId();
const views = [
  ["acl", "ACL 规则"],
  ["members", "成员与审批"],
  ["invites", "邀请入网"],
] as const;
const view = ref<(typeof views)[number][0]>("acl");

const snapshot = ref<AckTierP2PPolicySnapshot | null>(null);
const draftAcl = ref<PolicyACL>({ acls: [], groups: {}, hosts: {} });
const dirty = ref(false);
const conflictDetected = ref(false);
const loading = ref(false);
const publishing = ref(false);
const memberBusyKey = ref("");
const inviting = ref(false);
const error = ref("");
const notice = ref("");

const dialog = ref<"rule" | "aliases" | "removeRule" | "revokeMember" | null>(
  null,
);
const dialogError = ref("");
const editRuleIndex = ref(-1);
const ruleForm = ref({ action: "accept", proto: "", src: "*", dst: "*:*" });
const groupsJson = ref("{}");
const hostsJson = ref("{}");
const revokeTarget = ref<P2PPolicyMemberView | null>(null);

const dismissedPendingKeys = ref<string[]>([]);

const inviteTtlSeconds = ref(3600);
const inviteAutoApprove = ref(false);
const inviteResult = ref<AckTierP2PInviteResponse | null>(null);

const busy = computed(
  () =>
    loading.value ||
    publishing.value ||
    Boolean(memberBusyKey.value) ||
    inviting.value,
);

const networkId = computed(
  () =>
    snapshot.value?.networkId ||
    props.decentralized?.networkId ||
    props.nodeStatus?.decentralized?.networkId ||
    "",
);

const displayVersion = computed(() => {
  if (snapshot.value?.versionText) return snapshot.value.versionText;
  if (snapshot.value && typeof snapshot.value.version === "number") {
    return String(snapshot.value.version);
  }
  const live =
    props.decentralized?.policyVersion ??
    props.nodeStatus?.decentralized?.policyVersion;
  return live !== undefined ? String(live) : "0";
});

const rules = computed(() => draftAcl.value.acls ?? []);

const selfNodeKey = computed(
  () =>
    props.nodeStatus?.selfNodePublicKey || props.nodeStatus?.selfNodeKey || "",
);

const onlinePeerMap = computed(() => {
  const map = new Map<string, boolean>();
  for (const peer of props.nodeStatus?.peers ?? []) {
    const key =
      peer.nodePublicKey ||
      (typeof peer.nodeKey === "string" ? peer.nodeKey : "");
    if (key) map.set(key, Boolean(peer.online));
  }
  return map;
});

const members = computed<P2PPolicyMemberView[]>(() => {
  const raw = snapshot.value?.policy?.members;
  if (!Array.isArray(raw)) return [];
  return raw
    .filter(
      (item): item is Record<string, unknown> =>
        Boolean(item) && typeof item === "object",
    )
    .map((item) => ({
      id:
        typeof item.id === "number" || typeof item.id === "string"
          ? item.id
          : undefined,
      nodeKey: typeof item.nodeKey === "string" ? item.nodeKey : "",
      name: typeof item.name === "string" ? item.name : "",
      ipv4: typeof item.ipv4 === "string" ? item.ipv4 : undefined,
      ipv6: typeof item.ipv6 === "string" ? item.ipv6 : undefined,
      routes: Array.isArray(item.routes)
        ? item.routes.filter((r): r is string => typeof r === "string")
        : undefined,
      tags: Array.isArray(item.tags)
        ? item.tags.filter((t): t is string => typeof t === "string")
        : undefined,
    }))
    .filter((item) => Boolean(item.nodeKey));
});

const allPendingJoins = computed<AckTierPendingJoin[]>(() => {
  const list =
    props.decentralized?.pendingJoins ??
    props.nodeStatus?.decentralized?.pendingJoins ??
    [];
  return Array.isArray(list) ? list : [];
});

const pendingJoins = computed(() =>
  allPendingJoins.value.filter(
    (item) => !dismissedPendingKeys.value.includes(item.nodeKey),
  ),
);

const hiddenPendingCount = computed(
  () => allPendingJoins.value.length - pendingJoins.value.length,
);

function shortKey(key: string): string {
  const trimmed = key.trim();
  return trimmed.length > 24
    ? `${trimmed.slice(0, 14)}…${trimmed.slice(-6)}`
    : trimmed;
}

function isAdminMember(member: P2PPolicyMemberView): boolean {
  if (selfNodeKey.value) return member.nodeKey === selfNodeKey.value;
  return members.value.length === 1 || member.id === 1 || member.id === "1";
}

function memberStatus(member: P2PPolicyMemberView) {
  if (isAdminMember(member)) {
    return { status: "online", label: translate("在线") } as const;
  }
  const online = onlinePeerMap.value.get(member.nodeKey);
  if (online === true) {
    return { status: "online", label: translate("在线") } as const;
  }
  if (online === false) {
    return { status: "offline", label: translate("离线") } as const;
  }
  return { status: "online", label: translate("已授权") } as const;
}

function extractAclFromPolicy(policy: Record<string, unknown>): PolicyACL {
  const rawAcl =
    policy.acl && typeof policy.acl === "object" && !Array.isArray(policy.acl)
      ? (policy.acl as Record<string, unknown>)
      : {};
  const rawRules = Array.isArray(rawAcl.acls) ? rawAcl.acls : [];
  const acls: PolicyRule[] = rawRules
    .filter(
      (item): item is Record<string, unknown> =>
        Boolean(item) && typeof item === "object",
    )
    .map((item) => ({
      action:
        typeof item.action === "string" &&
        item.action.trim().toLowerCase() === "drop"
          ? "drop"
          : "accept",
      proto: typeof item.proto === "string" ? item.proto.trim() : "",
      src: Array.isArray(item.src)
        ? item.src.filter((s): s is string => typeof s === "string")
        : [],
      dst: Array.isArray(item.dst)
        ? item.dst.filter((d): d is string => typeof d === "string")
        : [],
    }));

  const groups: Record<string, string[]> = {};
  if (
    rawAcl.groups &&
    typeof rawAcl.groups === "object" &&
    !Array.isArray(rawAcl.groups)
  ) {
    for (const [k, v] of Object.entries(
      rawAcl.groups as Record<string, unknown>,
    )) {
      if (Array.isArray(v)) {
        groups[k] = v.filter((s): s is string => typeof s === "string");
      }
    }
  }

  const hosts: Record<string, string> = {};
  if (
    rawAcl.hosts &&
    typeof rawAcl.hosts === "object" &&
    !Array.isArray(rawAcl.hosts)
  ) {
    for (const [k, v] of Object.entries(
      rawAcl.hosts as Record<string, unknown>,
    )) {
      if (typeof v === "string") hosts[k] = v;
    }
  }

  return { acls, groups, hosts };
}

function serializeAcl(acl: PolicyACL): Record<string, unknown> {
  const out: Record<string, unknown> = {
    acls: (acl.acls ?? []).map((rule) => {
      const proto = (rule.proto ?? "").trim();
      return {
        action: rule.action.trim().toLowerCase() === "drop" ? "drop" : "accept",
        ...(proto ? { proto } : {}),
        src: [...rule.src],
        dst: [...rule.dst],
      };
    }),
  };
  if (acl.groups && Object.keys(acl.groups).length > 0) {
    out.groups = JSON.parse(JSON.stringify(acl.groups));
  }
  if (acl.hosts && Object.keys(acl.hosts).length > 0) {
    out.hosts = { ...acl.hosts };
  }
  return out;
}

async function loadPolicy(overwriteDraft = true) {
  if (loading.value) return;
  loading.value = true;
  error.value = "";
  try {
    const next = await advancedApi.getP2PPolicy();
    snapshot.value = next;
    conflictDetected.value = false;
    if (overwriteDraft || !dirty.value) {
      draftAcl.value = extractAclFromPolicy(next.policy ?? {});
      dirty.value = false;
    }
  } catch (cause) {
    error.value = errorMessage(cause);
  } finally {
    loading.value = false;
  }
}

async function handleManualRefresh() {
  if (busy.value) return;
  if (
    dirty.value &&
    !window.confirm(translate("重新加载会放弃当前未保存修改，确认继续？"))
  ) {
    return;
  }
  notice.value = "";
  await loadPolicy(true);
}

function discardDraftChanges() {
  if (busy.value || !snapshot.value) return;
  draftAcl.value = extractAclFromPolicy(snapshot.value.policy ?? {});
  dirty.value = false;
  conflictDetected.value = false;
  error.value = "";
  notice.value = translate("已恢复为当前已发布的 ACL 规则");
}

function parseSelectors(raw: string): string[] {
  return raw
    .split(/[\r\n,]+/)
    .map((item) => item.trim())
    .filter(Boolean);
}

function openRuleModal(index = -1) {
  const existing = rules.value[index];
  editRuleIndex.value = index;
  ruleForm.value = existing
    ? {
        action:
          existing.action.trim().toLowerCase() === "drop" ? "drop" : "accept",
        proto: existing.proto ?? "",
        src: existing.src.join("\n"),
        dst: existing.dst.join("\n"),
      }
    : {
        action: "accept",
        proto: "",
        src: "*",
        dst: "*:*",
      };
  dialogError.value = "";
  dialog.value = "rule";
}

function openAliasesModal() {
  groupsJson.value = JSON.stringify(draftAcl.value.groups ?? {}, null, 2);
  hostsJson.value = JSON.stringify(draftAcl.value.hosts ?? {}, null, 2);
  dialogError.value = "";
  dialog.value = "aliases";
}

function openRemoveRuleModal(index: number) {
  editRuleIndex.value = index;
  dialogError.value = "";
  dialog.value = "removeRule";
}

function closeDialog() {
  if (busy.value) return;
  dialog.value = null;
  dialogError.value = "";
  revokeTarget.value = null;
}

function applyAllowAllPreset() {
  if (busy.value) return;
  draftAcl.value = {
    ...draftAcl.value,
    acls: [
      ...rules.value,
      { action: "accept", proto: "", src: ["*"], dst: ["*:*"] },
    ],
  };
  dirty.value = true;
  notice.value = translate(
    "已加入全网互通规则草稿，请点击「签名并发布策略」生效。",
  );
}

function submitRuleModal() {
  const src = parseSelectors(ruleForm.value.src);
  const dst = parseSelectors(ruleForm.value.dst);
  if (!src.length || !dst.length) {
    dialogError.value = translate("来源和目的都至少需要一项");
    return;
  }
  const normalizedDst = dst.map((entry) => (entry === "*" ? "*:*" : entry));
  const nextRules = [...rules.value];
  const nextRule: PolicyRule = {
    action: ruleForm.value.action === "drop" ? "drop" : "accept",
    proto: ruleForm.value.proto.trim(),
    src,
    dst: normalizedDst,
  };
  if (editRuleIndex.value < 0) nextRules.push(nextRule);
  else nextRules[editRuleIndex.value] = nextRule;
  draftAcl.value = { ...draftAcl.value, acls: nextRules };
  dirty.value = true;
  notice.value = "";
  dialog.value = null;
}

function submitAliasesModal() {
  try {
    const parsedGroups: unknown = JSON.parse(groupsJson.value || "{}");
    const parsedHosts: unknown = JSON.parse(hostsJson.value || "{}");
    if (
      !parsedGroups ||
      typeof parsedGroups !== "object" ||
      Array.isArray(parsedGroups) ||
      !parsedHosts ||
      typeof parsedHosts !== "object" ||
      Array.isArray(parsedHosts)
    ) {
      throw new Error();
    }
    draftAcl.value = {
      ...draftAcl.value,
      groups: parsedGroups as Record<string, string[]>,
      hosts: parsedHosts as Record<string, string>,
    };
    dirty.value = true;
    notice.value = "";
    dialog.value = null;
  } catch {
    dialogError.value = translate("分组和地址别名都必须是 JSON 对象");
  }
}

function moveRule(index: number, offset: number) {
  if (busy.value) return;
  const target = index + offset;
  if (target < 0 || target >= rules.value.length) return;
  const nextRules = [...rules.value];
  const [moved] = nextRules.splice(index, 1);
  if (!moved) return;
  nextRules.splice(target, 0, moved);
  draftAcl.value = { ...draftAcl.value, acls: nextRules };
  dirty.value = true;
}

function confirmRemoveRule() {
  if (editRuleIndex.value < 0 || editRuleIndex.value >= rules.value.length) {
    dialog.value = null;
    return;
  }
  draftAcl.value = {
    ...draftAcl.value,
    acls: rules.value.filter((_, idx) => idx !== editRuleIndex.value),
  };
  dirty.value = true;
  dialog.value = null;
}

async function publishPolicy() {
  const current = snapshot.value;
  if (!current || busy.value) return;
  publishing.value = true;
  error.value = "";
  notice.value = "";
  try {
    const expectedVersion = current.versionText || String(current.version ?? 0);
    const updatedPolicy: Record<string, unknown> = {
      ...current.policy,
      acl: serializeAcl(draftAcl.value),
    };
    const nextDecentralized = await advancedApi.publishP2PPolicy({
      policy: updatedPolicy,
      networkId: current.networkId,
      expectedVersion,
    });
    dirty.value = false;
    conflictDetected.value = false;
    emit("updated", nextDecentralized);
    await loadPolicy(true);
    notice.value = translate(
      "P2P 策略已签名并发布（v{0}）",
      nextDecentralized.policyVersion ??
        snapshot.value?.versionText ??
        expectedVersion,
    );
  } catch (cause) {
    if (
      cause instanceof ApiRequestError &&
      (cause.code === "ACKTIER_P2P_POLICY_CONFLICT" || cause.status === 409)
    ) {
      conflictDetected.value = true;
      error.value = translate(
        "策略版本已被更新（版本冲突），请先重新加载最新策略快照后再发布。",
      );
      if (!dirty.value) {
        await loadPolicy(true);
      }
    } else {
      error.value = errorMessage(cause);
    }
  } finally {
    publishing.value = false;
  }
}

async function approveJoin(item: AckTierPendingJoin) {
  if (busy.value || !item.nodeKey) return;
  memberBusyKey.value = item.nodeKey;
  error.value = "";
  notice.value = "";
  try {
    const updated = await advancedApi.p2pApprove(item.nodeKey);
    emit("updated", updated);
    await loadPolicy(!dirty.value);
    notice.value = translate(
      "已批准 {0} 加入 P2P 组网",
      item.hostname || shortKey(item.nodeKey),
    );
  } catch (cause) {
    error.value = errorMessage(cause);
  } finally {
    memberBusyKey.value = "";
  }
}

function rejectJoin(item: AckTierPendingJoin) {
  if (busy.value || !item.nodeKey) return;
  if (!dismissedPendingKeys.value.includes(item.nodeKey)) {
    dismissedPendingKeys.value = [...dismissedPendingKeys.value, item.nodeKey];
  }
  notice.value = translate(
    "已忽略来自 {0} 的入网请求（未获批节点无组网权限，邀请到期后自动失效）",
    item.hostname || shortKey(item.nodeKey),
  );
}

function restoreDismissedJoins() {
  dismissedPendingKeys.value = [];
}

function openRevokeModal(member: P2PPolicyMemberView) {
  if (busy.value || isAdminMember(member)) return;
  revokeTarget.value = member;
  dialogError.value = "";
  dialog.value = "revokeMember";
}

async function confirmRevokeMember() {
  const target = revokeTarget.value;
  if (!target || busy.value) return;
  memberBusyKey.value = target.nodeKey;
  dialogError.value = "";
  notice.value = "";
  try {
    const updated = await advancedApi.p2pRevoke(target.nodeKey);
    dialog.value = null;
    revokeTarget.value = null;
    emit("updated", updated);
    await loadPolicy(!dirty.value);
    notice.value = translate(
      "已撤销成员 {0} 的组网授权",
      target.name || shortKey(target.nodeKey),
    );
  } catch (cause) {
    dialogError.value = errorMessage(cause);
  } finally {
    memberBusyKey.value = "";
  }
}

async function generateInvite() {
  if (busy.value) return;
  inviting.value = true;
  error.value = "";
  notice.value = "";
  try {
    const ttl = Math.min(
      86400,
      Math.max(60, Math.floor(Number(inviteTtlSeconds.value || 3600))),
    );
    inviteTtlSeconds.value = ttl;
    inviteResult.value = await advancedApi.p2pInvite({
      ttlSeconds: ttl,
      autoApprove: inviteAutoApprove.value,
    });
    notice.value = translate("P2P 邀请码已生成");
  } catch (cause) {
    error.value = errorMessage(cause);
  } finally {
    inviting.value = false;
  }
}

async function copyValue(value: string, label: string) {
  if (!value) return;
  try {
    await writeClipboardText(value);
    notice.value = label;
  } catch (cause) {
    error.value = errorMessage(cause);
  }
}

onMounted(() => {
  void loadPolicy(true);
});
</script>

<template>
  <Card class="min-w-0">
    <section aria-labelledby="acktier-p2p-policy-title" class="space-y-4">
      <div class="flex flex-wrap items-center justify-between gap-2.5">
        <div class="flex min-w-0 flex-wrap items-center gap-2">
          <h2 id="acktier-p2p-policy-title" class="text-sm font-semibold">
            {{ translate("P2P 组网策略") }}
          </h2>
          <StatusBadge
            status="online"
            :label="translate('管理员')"
            :pulse="false"
            size="sm"
          />
          <StatusBadge
            v-if="dirty"
            status="pending"
            :label="translate('草稿未发布')"
            :pulse="false"
            size="sm"
          />
        </div>
        <div class="flex flex-wrap items-center gap-2">
          <Button
            size="sm"
            variant="ghost"
            :disabled="busy"
            :loading="loading"
            @click="handleManualRefresh"
          >
            <template #icon
              ><RefreshCw :size="13" aria-hidden="true"
            /></template>
            {{ translate("刷新") }}
          </Button>
          <Button
            v-if="dirty && snapshot"
            size="sm"
            :disabled="busy"
            @click="discardDraftChanges"
          >
            {{ translate("放弃修改") }}
          </Button>
          <Button
            size="sm"
            variant="primary"
            :disabled="busy || !snapshot"
            :loading="publishing"
            @click="publishPolicy"
          >
            {{ translate("签名并发布策略") }}
          </Button>
        </div>
      </div>

      <dl
        class="grid grid-cols-1 gap-2 rounded-lg border border-[var(--border-light)] bg-[var(--bg-inset)] px-3 py-2 text-xs sm:grid-cols-3"
      >
        <div class="flex min-w-0 items-center justify-between gap-2 sm:block">
          <dt class="text-[var(--text-tertiary)]">
            {{ translate("网络 ID") }}
          </dt>
          <dd
            class="mt-0.5 min-w-0 truncate font-mono text-[var(--text-primary)]"
          >
            <button
              v-if="networkId"
              type="button"
              class="focus-ring inline-flex max-w-full items-center gap-1 truncate rounded-sm hover:text-[var(--color-primary)]"
              :title="networkId"
              @click="copyValue(networkId, translate('网络 ID 已复制'))"
            >
              <span class="truncate">{{ networkId }}</span>
              <Copy :size="11" class="shrink-0" aria-hidden="true" />
            </button>
            <span v-else>—</span>
          </dd>
        </div>
        <div class="flex min-w-0 items-center justify-between gap-2 sm:block">
          <dt class="text-[var(--text-tertiary)]">
            {{ translate("当前策略版本") }}
          </dt>
          <dd class="mt-0.5 font-mono text-[var(--text-primary)]">
            v{{ displayVersion }}
          </dd>
        </div>
        <div class="flex min-w-0 items-center justify-between gap-2 sm:block">
          <dt class="text-[var(--text-tertiary)]">
            {{ translate("有效期至") }}
          </dt>
          <dd class="mt-0.5 truncate text-[var(--text-primary)]">
            {{ snapshot?.expiresAt ? formatTime(snapshot.expiresAt) : "—" }}
          </dd>
        </div>
      </dl>

      <div
        v-if="error"
        role="alert"
        class="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-[var(--color-error)]/30 bg-[var(--color-error-bg)] px-3 py-2 text-xs text-[var(--color-error)]"
      >
        <span class="min-w-0 break-words">{{ error }}</span>
        <Button
          v-if="conflictDetected"
          size="sm"
          :disabled="loading"
          @click="loadPolicy(true)"
        >
          {{ translate("重新加载最新策略") }}
        </Button>
      </div>

      <p
        v-if="notice"
        role="status"
        class="break-words text-xs text-[var(--text-secondary)]"
      >
        {{ notice }}
      </p>

      <div
        role="group"
        :aria-label="translate('P2P 策略管理视图')"
        class="aw-scroll-rail flex flex-nowrap items-center gap-1.5 overflow-x-auto border-b border-[var(--border-light)] pb-2.5"
      >
        <Button
          v-for="[id, label] in views"
          :key="id"
          size="sm"
          class="shrink-0"
          :variant="view === id ? 'primary' : 'ghost'"
          :aria-pressed="view === id"
          @click="view = id"
        >
          <span>{{ translate(label) }}</span>
          <span
            v-if="id === 'acl'"
            class="ml-1 font-mono text-[11px] opacity-80"
          >
            ({{ rules.length }})
          </span>
          <span
            v-else-if="id === 'members'"
            class="ml-1 font-mono text-[11px] opacity-80"
          >
            ({{ members.length }})
          </span>
          <span
            v-if="id === 'members' && pendingJoins.length > 0"
            class="ml-1.5 inline-flex h-4 min-w-4 items-center justify-center rounded-full bg-[var(--color-warning-bg)] px-1 font-mono text-[10px] font-semibold text-[var(--color-warning)]"
          >
            {{ pendingJoins.length }}
          </span>
        </Button>
      </div>

      <!-- View 1: P2P ACL Rules -->
      <div v-if="view === 'acl'" class="space-y-3">
        <div class="flex flex-wrap items-center justify-between gap-2">
          <p class="text-xs text-[var(--text-secondary)]">
            {{
              translate(
                "编辑无中心组网访问控制规则，完成后点击上方「签名并发布策略」广播至全网成员。",
              )
            }}
          </p>
          <div class="flex flex-wrap items-center gap-2">
            <Button
              size="sm"
              :disabled="busy || !snapshot"
              @click="openAliasesModal"
            >
              {{ translate("分组和地址别名") }}
            </Button>
            <Button
              size="sm"
              variant="primary"
              :disabled="busy || !snapshot"
              @click="openRuleModal()"
            >
              <template #icon><Plus :size="13" aria-hidden="true" /></template>
              {{ translate("新增规则") }}
            </Button>
          </div>
        </div>

        <p v-if="loading && !snapshot" role="status" class="text-xs">
          {{ translate("正在读取 P2P 策略…") }}
        </p>

        <div
          v-else-if="!rules.length"
          class="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-[var(--border-light)] bg-[var(--bg-inset)] p-3"
        >
          <p class="text-xs text-[var(--text-secondary)]">
            {{
              translate(
                "当前无 ACL 放行规则，除成员间基础 Ping 外默认拒绝组网流量。",
              )
            }}
          </p>
          <Button
            size="sm"
            :disabled="busy || !snapshot"
            @click="applyAllowAllPreset"
          >
            {{ translate("添加全网互通规则") }}
          </Button>
        </div>

        <div
          v-else
          role="region"
          aria-labelledby="acktier-p2p-acl-caption"
          tabindex="0"
          class="aw-data-table-wrap aw-mobile-table-wrap focus-ring"
        >
          <table
            class="aw-data-table aw-fold-table aw-with-lead aw-with-metric min-w-[38rem]"
          >
            <caption id="acktier-p2p-acl-caption" class="sr-only">
              {{
                translate("P2P ACL 规则列表")
              }}
            </caption>
            <thead>
              <tr>
                <th scope="col" class="aw-mobile-sort">
                  {{ translate("顺序") }}
                </th>
                <th scope="col" class="aw-mobile-name">
                  {{ translate("来源") }}
                </th>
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
                  class="aw-mobile-metric whitespace-nowrap font-mono text-xs"
                >
                  {{ rule.proto || translate("任意") }}
                </td>
                <td
                  :data-label="translate('目的及端口')"
                  class="min-w-28 break-words font-mono text-xs"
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
                <td
                  :data-label="translate('操作')"
                  class="aw-mobile-actions whitespace-nowrap"
                >
                  <div class="flex flex-wrap items-center gap-1.5">
                    <OrderButtons
                      :up-disabled="busy || index === 0"
                      :down-disabled="busy || index === rules.length - 1"
                      @up="moveRule(index, -1)"
                      @down="moveRule(index, 1)"
                    />
                    <Button
                      size="sm"
                      :disabled="busy"
                      @click="openRuleModal(index)"
                    >
                      {{ translate("编辑") }}
                    </Button>
                    <Button
                      size="sm"
                      variant="danger"
                      :disabled="busy"
                      @click="openRemoveRuleModal(index)"
                    >
                      {{ translate("删除") }}
                    </Button>
                  </div>
                </td>
              </CompactRow>
            </tbody>
          </table>
        </div>
      </div>

      <!-- View 2: Pending Join Requests & Authorized Members -->
      <div v-else-if="view === 'members'" class="space-y-5">
        <section
          aria-labelledby="acktier-p2p-pending-title"
          class="space-y-2.5"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h3
              id="acktier-p2p-pending-title"
              class="text-xs font-semibold text-[var(--text-primary)]"
            >
              {{ translate("待审批入网申请") }} ({{ pendingJoins.length }})
            </h3>
            <Button
              v-if="hiddenPendingCount > 0"
              size="sm"
              variant="ghost"
              @click="restoreDismissedJoins"
            >
              {{ translate("恢复已忽略申请 ({0})", hiddenPendingCount) }}
            </Button>
          </div>
          <p
            v-if="!pendingJoins.length"
            class="text-xs text-[var(--text-secondary)]"
          >
            {{ translate("暂无待审批的 P2P 入网申请。") }}
          </p>
          <div
            v-else
            role="region"
            aria-labelledby="acktier-p2p-pending-title"
            tabindex="0"
            class="aw-data-table-wrap aw-mobile-table-wrap focus-ring"
          >
            <table class="aw-data-table aw-fold-table min-w-[36rem]">
              <thead>
                <tr>
                  <th scope="col" class="aw-mobile-name">
                    {{ translate("设备") }}
                  </th>
                  <th scope="col">{{ translate("节点公钥") }}</th>
                  <th scope="col">{{ translate("申请时间") }}</th>
                  <th scope="col" class="aw-mobile-status">
                    {{ translate("状态") }}
                  </th>
                  <th scope="col">{{ translate("操作") }}</th>
                </tr>
              </thead>
              <tbody>
                <CompactRow
                  v-for="item in pendingJoins"
                  :key="item.nodeKey"
                  :label="item.hostname || shortKey(item.nodeKey)"
                >
                  <td :data-label="translate('设备')" class="aw-mobile-name">
                    <div class="aw-row-title-text">
                      {{ item.hostname || translate("未命名设备") }}
                    </div>
                    <span class="aw-row-subtitle font-mono">
                      {{ shortKey(item.nodeKey) }}
                    </span>
                  </td>
                  <td
                    :data-label="translate('节点公钥')"
                    class="font-mono text-xs"
                  >
                    <div class="flex flex-wrap items-center gap-1.5">
                      <code class="break-all">{{
                        shortKey(item.nodeKey)
                      }}</code>
                      <Button
                        size="sm"
                        variant="ghost"
                        :aria-label="
                          translate(
                            '复制 {0} 的节点公钥',
                            item.hostname || '设备',
                          )
                        "
                        @click="
                          copyValue(item.nodeKey, translate('节点公钥已复制'))
                        "
                      >
                        {{ translate("复制公钥") }}
                      </Button>
                    </div>
                  </td>
                  <td :data-label="translate('申请时间')" class="text-xs">
                    {{ formatTime(item.requestedAt) }}
                  </td>
                  <td :data-label="translate('状态')" class="aw-mobile-status">
                    <StatusBadge
                      status="pending"
                      :label="translate('待审批')"
                      :pulse="false"
                      size="sm"
                    />
                  </td>
                  <td
                    :data-label="translate('操作')"
                    class="aw-mobile-actions whitespace-nowrap"
                  >
                    <div class="flex flex-wrap items-center gap-1.5">
                      <Button
                        size="sm"
                        variant="primary"
                        :disabled="busy"
                        :loading="memberBusyKey === item.nodeKey"
                        @click="approveJoin(item)"
                      >
                        {{ translate("批准") }}
                      </Button>
                      <Button
                        size="sm"
                        variant="danger"
                        :disabled="busy"
                        @click="rejectJoin(item)"
                      >
                        {{ translate("拒绝") }}
                      </Button>
                    </div>
                  </td>
                </CompactRow>
              </tbody>
            </table>
          </div>
        </section>

        <section
          aria-labelledby="acktier-p2p-members-title"
          class="space-y-2.5 border-t border-[var(--border-light)] pt-4"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h3
              id="acktier-p2p-members-title"
              class="text-xs font-semibold text-[var(--text-primary)]"
            >
              {{ translate("已授权成员") }} ({{ members.length }})
            </h3>
            <p class="text-xs text-[var(--text-secondary)]">
              {{ translate("新成员须通过「邀请入网」加入并经审批授权。") }}
            </p>
          </div>
          <p
            v-if="!members.length"
            class="text-xs text-[var(--text-secondary)]"
          >
            {{ translate("暂无已授权成员。") }}
          </p>
          <div
            v-else
            role="region"
            aria-labelledby="acktier-p2p-members-title"
            tabindex="0"
            class="aw-data-table-wrap aw-mobile-table-wrap focus-ring"
          >
            <table
              class="aw-data-table aw-fold-table aw-with-metric min-w-[38rem]"
            >
              <thead>
                <tr>
                  <th scope="col" class="aw-mobile-name">
                    {{ translate("成员") }}
                  </th>
                  <th scope="col" class="aw-mobile-status">
                    {{ translate("状态") }}
                  </th>
                  <th scope="col" class="aw-mobile-metric">
                    {{ translate("虚拟地址") }}
                  </th>
                  <th scope="col">{{ translate("节点公钥") }}</th>
                  <th scope="col">{{ translate("标签 / 网段") }}</th>
                  <th scope="col">{{ translate("操作") }}</th>
                </tr>
              </thead>
              <tbody>
                <CompactRow
                  v-for="member in members"
                  :key="member.nodeKey"
                  :label="member.name || shortKey(member.nodeKey)"
                >
                  <td :data-label="translate('成员')" class="aw-mobile-name">
                    <div class="aw-row-title-text flex items-center gap-1.5">
                      <span>{{ member.name || shortKey(member.nodeKey) }}</span>
                      <span
                        v-if="isAdminMember(member)"
                        class="inline-flex shrink-0 rounded-full border border-[var(--button-primary-border)] bg-[var(--color-primary-bg)] px-1.5 py-0.5 text-[10px] font-medium text-[var(--color-primary)]"
                      >
                        {{ translate("管理员") }}
                      </span>
                    </div>
                    <span class="aw-row-subtitle font-mono">
                      {{ member.ipv4 || shortKey(member.nodeKey) }}
                    </span>
                  </td>
                  <td :data-label="translate('状态')" class="aw-mobile-status">
                    <StatusBadge
                      :status="memberStatus(member).status"
                      :label="memberStatus(member).label"
                      :pulse="false"
                      size="sm"
                    />
                  </td>
                  <td
                    :data-label="translate('虚拟地址')"
                    class="aw-mobile-metric font-mono text-xs"
                  >
                    <div v-if="member.ipv4">{{ member.ipv4 }}</div>
                    <div v-if="member.ipv6" class="text-[var(--text-tertiary)]">
                      {{ member.ipv6 }}
                    </div>
                    <span v-if="!member.ipv4 && !member.ipv6">—</span>
                  </td>
                  <td
                    :data-label="translate('节点公钥')"
                    class="font-mono text-xs"
                  >
                    <button
                      type="button"
                      class="focus-ring inline-flex items-center gap-1 rounded-sm hover:text-[var(--color-primary)]"
                      :title="member.nodeKey"
                      @click="
                        copyValue(member.nodeKey, translate('节点公钥已复制'))
                      "
                    >
                      <span>{{ shortKey(member.nodeKey) }}</span>
                      <Copy :size="11" class="shrink-0" aria-hidden="true" />
                    </button>
                  </td>
                  <td
                    :data-label="translate('标签 / 网段')"
                    class="font-mono text-xs"
                  >
                    {{
                      [...(member.tags ?? []), ...(member.routes ?? [])].join(
                        "、",
                      ) || "—"
                    }}
                  </td>
                  <td
                    :data-label="translate('操作')"
                    class="aw-mobile-actions whitespace-nowrap"
                  >
                    <Button
                      v-if="!isAdminMember(member)"
                      size="sm"
                      variant="danger"
                      :disabled="busy"
                      :loading="memberBusyKey === member.nodeKey"
                      @click="openRevokeModal(member)"
                    >
                      {{ translate("撤权") }}
                    </Button>
                    <span v-else class="text-xs text-[var(--text-tertiary)]">
                      {{ translate("本机管理员") }}
                    </span>
                  </td>
                </CompactRow>
              </tbody>
            </table>
          </div>
        </section>
      </div>

      <!-- View 3: Generate Invite Codes -->
      <div v-else class="space-y-4">
        <form
          class="max-w-xl space-y-3 rounded-lg border border-[var(--border-light)] bg-[var(--bg-inset)] p-3.5"
          @submit.prevent="generateInvite"
        >
          <div class="space-y-1">
            <h3 class="text-xs font-semibold text-[var(--text-primary)]">
              {{ translate("签发一次性入网邀请码") }}
            </h3>
            <p class="text-xs text-[var(--text-secondary)]">
              {{
                translate(
                  "生成包含当前网络公钥信任锚的 acktier-p2p:// 邀请链接，供新设备安全加入。",
                )
              }}
            </p>
          </div>
          <div
            class="grid gap-3 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-end"
          >
            <div>
              <label :for="`${uid}-p2p-ttl`" class="block text-xs">
                {{ translate("有效期（秒，60–86400）") }}
              </label>
              <input
                :id="`${uid}-p2p-ttl`"
                v-model.number="inviteTtlSeconds"
                type="number"
                min="60"
                max="86400"
                step="60"
                required
                :disabled="busy"
                class="aw-input mt-1 w-full font-mono"
              />
            </div>
            <div class="flex flex-wrap gap-1.5">
              <Button
                size="sm"
                :disabled="busy"
                @click="inviteTtlSeconds = 900"
              >
                {{ translate("15 分钟") }}
              </Button>
              <Button
                size="sm"
                :disabled="busy"
                @click="inviteTtlSeconds = 3600"
              >
                {{ translate("1 小时") }}
              </Button>
              <Button
                size="sm"
                :disabled="busy"
                @click="inviteTtlSeconds = 21600"
              >
                {{ translate("6 小时") }}
              </Button>
              <Button
                size="sm"
                :disabled="busy"
                @click="inviteTtlSeconds = 86400"
              >
                {{ translate("24 小时") }}
              </Button>
            </div>
          </div>

          <label class="flex items-center gap-2 text-xs">
            <input
              v-model="inviteAutoApprove"
              type="checkbox"
              :disabled="busy"
              class="checkbox checkbox-sm"
            />
            <span>{{ translate("自动批准持此邀请码入网的设备") }}</span>
          </label>

          <div class="flex flex-wrap items-center gap-2">
            <Button
              type="submit"
              size="sm"
              variant="primary"
              :disabled="busy"
              :loading="inviting"
            >
              {{ translate("生成邀请码") }}
            </Button>
          </div>
        </form>

        <div
          v-if="inviteResult?.uri"
          class="max-w-xl space-y-2.5 rounded-lg border border-[var(--border-default)] bg-[var(--bg-surface)] p-3.5"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <span class="text-xs font-semibold text-[var(--text-primary)]">
              {{ translate("最新生成的邀请链接") }}
            </span>
            <div class="flex flex-wrap gap-1.5">
              <Button
                size="sm"
                variant="primary"
                @click="
                  copyValue(inviteResult.uri, translate('邀请链接已复制'))
                "
              >
                {{ translate("复制邀请链接") }}
              </Button>
              <Button size="sm" variant="ghost" @click="inviteResult = null">
                {{ translate("隐藏明文") }}
              </Button>
            </div>
          </div>
          <code
            class="block break-all rounded-md border border-[var(--border-light)] bg-[var(--bg-inset)] p-2.5 font-mono text-xs text-[var(--text-primary)]"
          >
            {{ inviteResult.uri }}
          </code>
          <div
            class="flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-[var(--text-secondary)]"
          >
            <span v-if="inviteResult.joinCode">
              {{ translate("短凭证") }}：
              <button
                type="button"
                class="focus-ring font-mono text-[var(--text-primary)] hover:text-[var(--color-primary)]"
                @click="
                  copyValue(inviteResult.joinCode, translate('短凭证已复制'))
                "
              >
                {{ inviteResult.joinCode }}
              </button>
            </span>
            <span v-if="inviteResult.expiresAt">
              {{ translate("到期时间") }}：{{
                formatTime(inviteResult.expiresAt)
              }}
            </span>
            <StatusBadge
              :status="inviteResult.autoApprove ? 'online' : 'pending'"
              :label="
                inviteResult.autoApprove
                  ? translate('自动批准')
                  : translate('需管理员审批')
              "
              :pulse="false"
              size="sm"
            />
          </div>
        </div>
      </div>

      <!-- Modals for Rule CRUD, Aliases, Delete Rule, and Revoke Member -->
      <Modal
        :open="dialog !== null"
        :title="
          dialog === 'aliases'
            ? translate('分组和地址别名')
            : dialog === 'removeRule'
              ? translate('删除 ACL 规则')
              : dialog === 'revokeMember'
                ? translate('撤销成员授权')
                : editRuleIndex < 0
                  ? translate('新增 ACL 规则')
                  : translate('编辑 ACL 规则')
        "
        :closable="!busy"
        :close-on-backdrop="false"
        @close="closeDialog"
      >
        <form
          class="space-y-3"
          @submit.prevent="
            dialog === 'aliases'
              ? submitAliasesModal()
              : dialog === 'removeRule'
                ? confirmRemoveRule()
                : dialog === 'revokeMember'
                  ? confirmRevokeMember()
                  : submitRuleModal()
          "
        >
          <fieldset v-if="dialog === 'rule'" :disabled="busy" class="space-y-3">
            <div class="grid gap-3 sm:grid-cols-2">
              <label class="block text-sm">
                {{ translate("动作") }}
                <select v-model="ruleForm.action" class="aw-select mt-1 w-full">
                  <option value="accept">{{ translate("放行") }}</option>
                  <option value="drop">{{ translate("拒绝") }}</option>
                </select>
              </label>
              <div>
                <label :for="`${uid}-p2p-proto`" class="block text-sm">
                  {{ translate("协议") }}
                </label>
                <input
                  :id="`${uid}-p2p-proto`"
                  v-model="ruleForm.proto"
                  class="aw-input mt-1 w-full font-mono"
                  :placeholder="translate('任意')"
                />
                <span class="mt-1 block text-xs text-[var(--text-secondary)]">
                  {{ translate("可填 tcp、udp、icmp 或留空表示任意") }}
                </span>
              </div>
            </div>
            <div>
              <label :for="`${uid}-p2p-src`" class="block text-sm">
                {{ translate("来源") }}
              </label>
              <textarea
                :id="`${uid}-p2p-src`"
                v-model="ruleForm.src"
                required
                rows="3"
                class="aw-input mt-1 w-full font-mono"
              />
              <span class="mt-1 block text-xs text-[var(--text-secondary)]">
                {{
                  translate("每行一项，例如 *、group:ops、tag:server 或 CIDR")
                }}
              </span>
            </div>
            <div>
              <label :for="`${uid}-p2p-dst`" class="block text-sm">
                {{ translate("目的及端口") }}
              </label>
              <textarea
                :id="`${uid}-p2p-dst`"
                v-model="ruleForm.dst"
                required
                rows="3"
                class="aw-input mt-1 w-full font-mono"
              />
              <span class="mt-1 block text-xs text-[var(--text-secondary)]">
                {{
                  translate(
                    "每行一项，例如 *:*、tag:server:22,443 或 [fd00::1]:443",
                  )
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
                v-model="groupsJson"
                required
                spellcheck="false"
                rows="4"
                class="aw-input mt-1 w-full font-mono"
              />
              <code class="text-xs text-[var(--text-secondary)]">
                {"group:ops":["tag:admin"]}
              </code>
            </label>
            <label class="block text-sm">
              {{ translate("地址别名 JSON") }}
              <textarea
                v-model="hostsJson"
                required
                spellcheck="false"
                rows="4"
                class="aw-input mt-1 w-full font-mono"
              />
              <code class="text-xs text-[var(--text-secondary)]">
                {"office":"192.168.10.0/24"}
              </code>
            </label>
          </fieldset>

          <p v-else-if="dialog === 'removeRule'" class="text-sm">
            {{
              translate(
                "确定从策略草稿删除第 {0} 条 ACL 规则？",
                editRuleIndex + 1,
              )
            }}
          </p>

          <p v-else-if="dialog === 'revokeMember'" class="break-words text-sm">
            {{
              translate(
                "确认撤销「{0}」的 P2P 组网授权？撤销后将立即签发并广播新策略。",
                revokeTarget?.name || shortKey(revokeTarget?.nodeKey ?? ""),
              )
            }}
          </p>

          <p
            v-if="dialogError"
            role="alert"
            class="break-words text-sm text-[var(--color-error)]"
          >
            {{ dialogError }}
          </p>

          <div class="flex flex-wrap justify-end gap-2">
            <Button :disabled="busy" @click="closeDialog">
              {{ translate("取消") }}
            </Button>
            <Button
              type="submit"
              :variant="
                dialog === 'removeRule' || dialog === 'revokeMember'
                  ? 'danger'
                  : 'primary'
              "
              :loading="busy"
            >
              {{
                dialog === "removeRule"
                  ? translate("删除规则")
                  : dialog === "revokeMember"
                    ? translate("确认撤权")
                    : translate("确认草稿修改")
              }}
            </Button>
          </div>
        </form>
      </Modal>
    </section>
  </Card>
</template>
