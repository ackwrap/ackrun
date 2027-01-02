<script setup lang="ts">
import GlassSelection from "@/components/ui/GlassSelection.vue";
import { translate } from "@/services/i18n";
import {
  computed,
  defineAsyncComponent,
  onBeforeUnmount,
  onMounted,
  reactive,
  ref,
} from "vue";
import {
  Eye,
  EyeOff,
  Fingerprint,
  KeyRound,
  Laptop,
  Plug,
  Pencil,
  Plus,
  Share2,
  ShieldAlert,
  Trash2,
  Upload,
} from "lucide-vue-next";
import PageHeader from "@/components/layout/PageHeader.vue";
import Button from "@/components/ui/Button.vue";
import Card from "@/components/ui/Card.vue";
import ConfirmDialog from "@/components/ui/ConfirmDialog.vue";
import Modal from "@/components/ui/Modal.vue";
import Toast from "@/components/ui/Toast.vue";
import { ApiRequestError } from "@/services/api";
import { advancedApi } from "@/services/advancedApi";
import type { NodeExposure } from "@/services/advancedTypes";
import { sshApi } from "@/services/sshApi";
import type {
  SSHCredential,
  SSHCredentialAuthType,
  SSHCredentialRequest,
  SSHHost,
  SSHHostImportResponse,
  SSHHostKey,
  SSHHostKeyChallenge,
  SSHHostRequest,
  SSHSessionCreateResponse,
} from "@/services/sshTypes";
import { errorMessage, formatTime } from "./advanced/advancedUi";
import SSHHostFormModal from "./ssh/SSHHostFormModal.vue";
import SSHHostDetailsModal from "./ssh/SSHHostDetailsModal.vue";
import SSHSingboxDeployModal from "./ssh/SSHSingboxDeployModal.vue";
import SSHCredentialFormModal from "./ssh/SSHCredentialFormModal.vue";
import SSHCredentialPasswordModal from "./ssh/SSHCredentialPasswordModal.vue";
import SSHHostShareModal from "./ssh/SSHHostShareModal.vue";
import SSHHostTable from "./ssh/SSHHostTable.vue";
import SSHMCPPanel from "./ssh/SSHMCPPanel.vue";
import { useSSHHostDetails } from "./ssh/useSSHHostDetails";

const SSHTerminalModal = defineAsyncComponent(
  () => import("./ssh/SSHTerminalModal.vue"),
);

type PageTab = "hosts" | "credentials" | "mcp";
interface CredentialForm {
  name: string;
  auth_type: SSHCredentialAuthType;
  secret: string;
  passphrase: string;
}
interface HostKeyPrompt {
  host: SSHHost;
  challenge: SSHHostKeyChallenge;
  rotate: boolean;
}

const tab = ref<PageTab>("hosts");
const hosts = ref<SSHHost[]>([]);
const credentials = ref<SSHCredential[]>([]);
const exposures = ref<NodeExposure[]>([]);
const loading = ref(true);
const loadError = ref("");
const saving = ref(false);
const hideHostAddress = ref(false);
const privacySaving = ref(false);
const testingID = ref(0);
const openingShellID = ref(0);
const message = ref("");
const messageType = ref<"success" | "error" | "info">("success");
const editingHost = ref<SSHHost | null>(null);
const hostFormOpen = ref(false);
const deletingHost = ref<SSHHost | null>(null);
const editingCredential = ref<SSHCredential | null>(null);
const viewingCredential = ref<SSHCredential | null>(null);
const credentialFormOpen = ref(false);
const credentialRequestedByHost = ref(false);
const preferredCredentialID = ref(0);
const deletingCredential = ref<SSHCredential | null>(null);
const hostKeyPrompt = ref<HostKeyPrompt | null>(null);
const trustedKey = ref<{ host: SSHHost; key: SSHHostKey } | null>(null);
const removingTrust = ref(false);
let hostKeyGeneration = 0;
const shareOpen = ref(false);
const sharingHosts = ref<SSHHost[]>([]);
const selectedHostIDs = ref<number[]>([]);
const quickShell = ref<{
  host: SSHHost;
  session: SSHSessionCreateResponse;
} | null>(null);
const detailsMode = ref<"details" | "singbox" | null>(null);
const credentialForm = reactive<CredentialForm>(emptyCredentialForm());
const selectedHosts = computed(() => {
  const selected = new Set(selectedHostIDs.value);
  return hosts.value.filter((host) => selected.has(host.id));
});
const maxSharedHosts = 100;
let shellRequestGeneration = 0;
let pageUnmounting = false;
let loadGeneration = 0;

const {
  detailsHost,
  deviceDetails,
  detailsError,
  loadingDetailsID,
  openDetails: openDeviceDetails,
  retryDetails,
  retryDetailsAfterTrust,
  closeDetails,
  disposeDetails,
} = useSSHHostDetails({
  applyHostKeyError,
  notifyError: (text) => show(text, "error"),
});

function emptyCredentialForm(): CredentialForm {
  return { name: "", auth_type: "password", secret: "", passphrase: "" };
}

function show(text: string, type: "success" | "error" | "info" = "success") {
  message.value = text;
  messageType.value = type;
}

function discardHostPresentation() {
  hosts.value = [];
  editingHost.value = null;
  hostFormOpen.value = false;
  deletingHost.value = null;
  sharingHosts.value = [];
  shareOpen.value = false;
  hostKeyPrompt.value = null;
  closeHostKey();
  closeDetails();
}

async function load() {
  const generation = ++loadGeneration;
  closeHostKey();
  loading.value = true;
  try {
    const [hostItems, credentialItems, exposureItems, privacy] =
      await Promise.all([
        sshApi.getHosts(),
        sshApi.getCredentials(),
        advancedApi.getNodeExposures(),
        sshApi.getPrivacySettings(),
      ]);
    if (generation !== loadGeneration || pageUnmounting) return;
    if (
      typeof privacy?.hide_host_address !== "boolean" ||
      !Array.isArray(hostItems) ||
      hostItems.some(
        (host) => (host.host_hidden === true) !== privacy.hide_host_address,
      )
    ) {
      throw new Error(translate("地址隐藏设置与主机列表不一致，请重新加载。"));
    }
    if (privacy.hide_host_address !== hideHostAddress.value)
      discardHostPresentation();
    loadError.value = "";
    hosts.value = hostItems;
    hideHostAddress.value = privacy.hide_host_address;
    const availableHostIDs = new Set(hostItems.map((host) => host.id));
    selectedHostIDs.value = selectedHostIDs.value.filter((id) =>
      availableHostIDs.has(id),
    );
    credentials.value = credentialItems;
    exposures.value = exposureItems;
  } catch (error) {
    if (generation !== loadGeneration || pageUnmounting) return;
    discardHostPresentation();
    loadError.value = translate(
      "加载 SSH 主机管理数据失败：{0}",
      errorMessage(error),
    );
  } finally {
    if (generation === loadGeneration) loading.value = false;
  }
}

async function toggleAddressPrivacy() {
  if (
    privacySaving.value ||
    loading.value ||
    loadError.value ||
    removingTrust.value ||
    testingID.value ||
    openingShellID.value ||
    saving.value
  )
    return;
  discardHostPresentation();
  privacySaving.value = true;
  try {
    const settings = await sshApi.updatePrivacySettings({
      hide_host_address: !hideHostAddress.value,
    });
    hideHostAddress.value = settings.hide_host_address;
  } catch (error) {
    show(
      translate("保存 SSH 地址隐藏设置失败：{0}", errorMessage(error)),
      "error",
    );
  } finally {
    // The write may have reached the service even if its response was lost.
    if (!pageUnmounting) await load();
    privacySaving.value = false;
  }
}

function openCreateHost() {
  editingHost.value = null;
  preferredCredentialID.value = 0;
  hostFormOpen.value = true;
}

function openEditHost(host: SSHHost) {
  editingHost.value = host;
  preferredCredentialID.value = 0;
  hostFormOpen.value = true;
}

async function saveHost(payload: SSHHostRequest) {
  if (saving.value) return;
  saving.value = true;
  try {
    if (editingHost.value) {
      await sshApi.updateHost(editingHost.value.id, payload);
    } else {
      await sshApi.createHost(payload);
    }
    show(
      editingHost.value
        ? translate("SSH 主机已更新")
        : translate("SSH 主机已创建"),
    );
    hostFormOpen.value = false;
    await load();
  } catch (error) {
    show(translate("保存 SSH 主机失败：{0}", errorMessage(error)), "error");
  } finally {
    saving.value = false;
  }
}

async function removeHost() {
  const host = deletingHost.value;
  deletingHost.value = null;
  if (!host) return;
  try {
    await sshApi.deleteHost(host.id);
    show(translate("SSH 主机已删除"));
    await load();
  } catch (error) {
    show(translate("删除 SSH 主机失败：{0}", errorMessage(error)), "error");
  }
}

function applyHostKeyError(host: SSHHost, error: unknown) {
  if (!(error instanceof ApiRequestError)) return false;
  if (!["SSH_HOST_KEY_UNKNOWN", "SSH_HOST_KEY_CHANGED"].includes(error.code)) {
    return false;
  }
  const challenge = error.details as SSHHostKeyChallenge | undefined;
  if (!challenge?.challenge_id || !challenge.fingerprint_sha256) return false;
  hostKeyPrompt.value = {
    host,
    challenge,
    rotate: error.code === "SSH_HOST_KEY_CHANGED",
  };
  return true;
}

async function refreshHost(host: SSHHost) {
  const index = hosts.value.indexOf(host);
  if (pageUnmounting || index < 0) return;
  const generation = loadGeneration;
  const isCurrent = () =>
    !pageUnmounting &&
    generation === loadGeneration &&
    hosts.value[index] === host;
  try {
    // Read the stored check result without unmounting the table.
    const updated = await sshApi.getHost(host.id);
    if (!isCurrent()) return;
    if (
      updated.id !== host.id ||
      (updated.host_hidden === true) !== hideHostAddress.value
    ) {
      await load();
      return;
    }
    hosts.value[index] = updated;
  } catch (error) {
    if (!isCurrent()) return;
    show(
      translate("加载 SSH 主机管理数据失败：{0}", errorMessage(error)),
      "error",
    );
  }
}

async function testHost(host: SSHHost) {
  if (testingID.value || loadingDetailsID.value) return;
  testingID.value = host.id;
  try {
    const result = await sshApi.testHost(host.id);
    show(translate("连接成功，耗时 {0} ms", result.latency_ms));
    await refreshHost(host);
  } catch (error) {
    if (applyHostKeyError(host, error)) return;
    show(translate("SSH 连接测试失败：{0}", errorMessage(error)), "error");
    await refreshHost(host);
  } finally {
    testingID.value = 0;
  }
}

async function trustHostKey() {
  const prompt = hostKeyPrompt.value;
  if (!prompt || saving.value) return;
  saving.value = true;
  try {
    const payload = {
      challenge_id: prompt.challenge.challenge_id,
      fingerprint_sha256: prompt.challenge.fingerprint_sha256,
    };
    if (prompt.rotate) await sshApi.rotateHostKey(prompt.host.id, payload);
    else await sshApi.trustHostKey(prompt.host.id, payload);
    if (pageUnmounting) return;
    // Invalidate older loads so they cannot restore the pending-key snapshot.
    ++loadGeneration;
    const host = hosts.value.find((item) => item.id === prompt.host.id);
    if (host) {
      host.host_key_status = "trusted";
      if (host.last_status === "host_key_pending") {
        host.last_status = "unknown";
        host.last_latency_ms = 0;
        host.last_error_code = "";
        host.last_error_message = "";
      }
    }
    show(
      prompt.rotate
        ? translate("Host Key 已显式轮换")
        : translate("Host Key 已信任"),
    );
    hostKeyPrompt.value = null;
    if (host && !loading.value) await refreshHost(host);
    else await load();
    const refreshed = hosts.value.find((host) => host.id === prompt.host.id);
    retryDetailsAfterTrust(prompt.host.id, refreshed);
  } catch (error) {
    show(
      translate("更新 Host Key 信任失败：{0}", errorMessage(error)),
      "error",
    );
  } finally {
    saving.value = false;
  }
}

function closeHostKey() {
  ++hostKeyGeneration;
  trustedKey.value = null;
}

async function showHostKey(host: SSHHost) {
  if (privacySaving.value || removingTrust.value || loading.value) return;
  const generation = ++hostKeyGeneration;
  trustedKey.value = null;
  try {
    const key = await sshApi.getHostKey(host.id);
    if (generation !== hostKeyGeneration || pageUnmounting) return;
    trustedKey.value = { host, key };
  } catch (error) {
    if (generation !== hostKeyGeneration || pageUnmounting) return;
    show(translate("读取 Host Key 失败：{0}", errorMessage(error)), "error");
  }
}

async function deleteHostKey() {
  const item = trustedKey.value;
  if (!item || removingTrust.value) return;
  removingTrust.value = true;
  try {
    await sshApi.deleteHostKey(item.host.id);
    if (pageUnmounting) return;
    closeHostKey();
    show(translate("Host Key 信任已删除"));
    await load();
  } catch (error) {
    show(
      translate("删除 Host Key 信任失败：{0}", errorMessage(error)),
      "error",
    );
  } finally {
    removingTrust.value = false;
  }
}

async function openShell(host: SSHHost) {
  if (
    testingID.value ||
    openingShellID.value ||
    loadingDetailsID.value ||
    quickShell.value
  )
    return;
  const generation = ++shellRequestGeneration;
  openingShellID.value = host.id;
  try {
    const session = await sshApi.createSession(host.id, 100, 30);
    if (pageUnmounting || generation !== shellRequestGeneration) {
      try {
        await sshApi.closeSession(session.session_id);
      } catch {
        // The session may already have expired or closed with its transport.
      }
      return;
    }
    quickShell.value = { host, session };
  } catch (error) {
    if (pageUnmounting || generation !== shellRequestGeneration) return;
    if (!applyHostKeyError(host, error)) {
      show(translate("创建临时 Shell 失败：{0}", errorMessage(error)), "error");
    }
  } finally {
    if (!pageUnmounting && generation === shellRequestGeneration) {
      openingShellID.value = 0;
    }
  }
}

function openDetails(host: SSHHost) {
  if (testingID.value || loadingDetailsID.value || openingShellID.value) return;
  detailsMode.value = "details";
  openDeviceDetails(host);
}

function openSingboxDeploy(host: SSHHost) {
  if (testingID.value || loadingDetailsID.value || openingShellID.value) return;
  detailsMode.value = "singbox";
  openDeviceDetails(host);
}

function closeDeviceAction() {
  detailsMode.value = null;
  closeDetails();
}

async function closeShell() {
  const current = quickShell.value;
  quickShell.value = null;
  if (!current) return;
  try {
    await sshApi.closeSession(current.session.session_id);
  } catch (error) {
    if (
      !(error instanceof ApiRequestError) ||
      error.code !== "SSH_SESSION_NOT_FOUND"
    ) {
      show(translate("关闭临时 Shell 失败：{0}", errorMessage(error)), "error");
    }
  }
}

function openTerminal(host: SSHHost) {
  const opened = window.open(
    `/ssh-terminal/${encodeURIComponent(host.id)}`,
    "_blank",
  );
  if (opened) opened.opener = null;
  else show(translate("浏览器阻止了新标签页，请允许本站打开弹出窗口"), "error");
}

function openCreateCredential(requestedByHost = false) {
  editingCredential.value = null;
  credentialRequestedByHost.value = requestedByHost;
  Object.assign(credentialForm, emptyCredentialForm());
  credentialFormOpen.value = true;
}

function closeCredentialForm() {
  if (saving.value) return;
  credentialFormOpen.value = false;
  credentialRequestedByHost.value = false;
}

function openEditCredential(item: SSHCredential) {
  editingCredential.value = item;
  credentialRequestedByHost.value = false;
  Object.assign(credentialForm, {
    name: item.name,
    auth_type: item.auth_type,
    secret: "",
    passphrase: "",
  });
  credentialFormOpen.value = true;
}

function credentialPayload(): SSHCredentialRequest {
  return {
    name: credentialForm.name.trim(),
    auth_type: credentialForm.auth_type,
    secret: credentialForm.secret,
    passphrase:
      credentialForm.auth_type === "private_key"
        ? credentialForm.passphrase
        : "",
  };
}

async function saveCredential() {
  if (saving.value) return;
  if (!credentialForm.name.trim())
    return show(translate("请输入凭据名称"), "error");
  if (!editingCredential.value && !credentialForm.secret) {
    return show(translate("请输入凭据秘密"), "error");
  }
  saving.value = true;
  try {
    const requestedByHost = credentialRequestedByHost.value;
    let createdCredential: SSHCredential | null = null;
    if (editingCredential.value) {
      await sshApi.updateCredential(
        editingCredential.value.id,
        credentialPayload(),
      );
    } else {
      createdCredential = await sshApi.createCredential(credentialPayload());
    }
    show(
      editingCredential.value
        ? translate("SSH 凭据已更新")
        : translate("SSH 凭据已创建"),
    );
    await load();
    if (requestedByHost && createdCredential) {
      if (!credentials.value.some((item) => item.id === createdCredential.id)) {
        credentials.value = [...credentials.value, createdCredential];
      }
      preferredCredentialID.value = createdCredential.id;
    }
    credentialRequestedByHost.value = false;
    credentialFormOpen.value = false;
  } catch (error) {
    show(translate("保存 SSH 凭据失败：{0}", errorMessage(error)), "error");
  } finally {
    saving.value = false;
  }
}

async function removeCredential() {
  const item = deletingCredential.value;
  deletingCredential.value = null;
  if (!item) return;
  try {
    await sshApi.deleteCredential(item.id);
    show(translate("SSH 凭据已删除"));
    await load();
  } catch (error) {
    show(translate("删除 SSH 凭据失败：{0}", errorMessage(error)), "error");
  }
}

function importedHost(result: SSHHostImportResponse) {
  shareOpen.value = false;
  selectedHostIDs.value = [];
  show(
    result.converted_to_direct
      ? translate(
          "已导入 {0} 台 SSH 主机，其中 {1} 台已从节点入口改为直连",
          result.host_count,
          result.converted_to_direct_count,
        )
      : translate(
          "已导入 {0} 台 SSH 主机，请测试连接并核验 Host Key",
          result.host_count,
        ),
  );
  void load();
}

function openBatchShare() {
  if (selectedHosts.value.length > maxSharedHosts) {
    show(translate("单次最多分享 {0} 台 SSH 主机", maxSharedHosts), "error");
    return;
  }
  sharingHosts.value = selectedHosts.value;
  shareOpen.value = true;
}

onMounted(load);
onBeforeUnmount(() => {
  pageUnmounting = true;
  shellRequestGeneration++;
  disposeDetails();
  const current = quickShell.value;
  quickShell.value = null;
  if (current)
    void sshApi.closeSession(current.session.session_id).catch(() => {});
});
</script>

<template>
  <div class="space-y-3">
    <PageHeader :title="translate('SSH 主机')">
      <template #actions>
        <div
          class="aw-inset-focus me-auto flex max-w-full items-center gap-1 overflow-x-auto !pb-0 max-sm:[&:lang(en)_svg]:hidden"
          role="tablist"
          :aria-label="translate('SSH 主机')"
        >
          <button
            v-for="item in [
              { id: 'hosts', label: translate('主机'), icon: Laptop },
              { id: 'credentials', label: translate('凭据'), icon: KeyRound },
              { id: 'mcp', label: translate('MCP 配置'), icon: Plug },
            ] as const"
            :key="item.id"
            type="button"
            class="focus-ring inline-flex h-8 items-center gap-1.5 px-2 text-xs font-medium sm:px-3"
            :class="
              tab === item.id
                ? 'text-[var(--color-primary)]'
                : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)]'
            "
            role="tab"
            :aria-selected="tab === item.id"
            @click="tab = item.id"
          >
            <component :is="item.icon" :size="14" />{{ item.label }}
          </button>
          <GlassSelection :active="tab" />
        </div>
        <div
          class="flex max-w-full flex-wrap items-center justify-end gap-2 whitespace-nowrap max-sm:[&>button]:!px-2"
        >
          <Button
            class="shrink-0 max-sm:!w-8 max-sm:!px-0"
            :disabled="
              loading ||
              !!loadError ||
              privacySaving ||
              removingTrust ||
              !!testingID ||
              !!openingShellID ||
              saving
            "
            :loading="privacySaving"
            :aria-pressed="hideHostAddress"
            :aria-label="
              hideHostAddress ? translate('IP 已隐藏') : translate('隐藏 IP')
            "
            :title="translate('同时隐藏 SSH 页面和 MCP 主机信息中的完整地址')"
            @click="toggleAddressPrivacy"
          >
            <template #icon>
              <EyeOff v-if="hideHostAddress" :size="14" />
              <Eye v-else :size="14" />
            </template>
            <span class="hidden sm:inline">{{
              hideHostAddress ? translate("IP 已隐藏") : translate("隐藏 IP")
            }}</span>
          </Button>
          <Button
            v-if="tab === 'hosts'"
            :disabled="loading || privacySaving || !!loadError"
            @click="
              sharingHosts = [];
              shareOpen = true;
            "
          >
            <template #icon><Upload :size="14" /></template
            >{{ translate("导入主机") }}
          </Button>
          <Button
            v-if="tab === 'hosts' && selectedHosts.length"
            @click="openBatchShare"
          >
            <template #icon><Share2 :size="14" /></template>
            {{ translate("分享选中（{0}）", selectedHosts.length) }}
          </Button>
          <Button
            v-if="tab === 'hosts'"
            variant="primary"
            :disabled="loading || privacySaving || !!loadError"
            @click="openCreateHost"
          >
            <template #icon><Plus :size="14" /></template
            >{{ translate("新增主机") }}
          </Button>
          <Button
            v-else-if="tab === 'credentials'"
            :disabled="loading || privacySaving || !!loadError"
            variant="primary"
            @click="openCreateCredential()"
          >
            <template #icon><Plus :size="14" /></template
            >{{ translate("新增凭据") }}
          </Button>
        </div>
      </template>
    </PageHeader>
    <Toast :message="message" :type="messageType" @dismiss="message = ''" />

    <div
      v-if="loadError && tab !== 'mcp'"
      role="alert"
      class="flex flex-wrap items-center gap-2 text-sm text-[var(--color-error)]"
    >
      <span class="min-w-0 break-words">{{ loadError }}</span>
      <Button :loading="loading" @click="load">{{
        translate("重新加载")
      }}</Button>
    </div>
    <SSHHostTable
      v-else-if="tab === 'hosts'"
      v-model:selected-ids="selectedHostIDs"
      :hosts="hosts"
      :loading="loading || privacySaving"
      :testing-id="testingID"
      :opening-shell-id="openingShellID"
      :loading-details-id="loadingDetailsID"
      :details-mode="detailsMode"
      :shell-open="!!quickShell"
      @test="testHost"
      @shell="openShell"
      @terminal="openTerminal"
      @details="openDetails"
      @deploy-singbox="openSingboxDeploy"
      @edit="openEditHost"
      @share="
        sharingHosts = [$event];
        shareOpen = true;
      "
      @delete="deletingHost = $event"
      @show-host-key="showHostKey"
    />

    <SSHMCPPanel v-else-if="tab === 'mcp'" />

    <Card v-else padding="none">
      <div
        v-if="loading"
        class="p-10 text-center text-sm text-[var(--text-secondary)]"
      >
        {{ translate("加载中...") }}
      </div>
      <div
        v-else-if="!credentials.length"
        class="p-12 text-center text-sm text-[var(--text-secondary)]"
      >
        <KeyRound :size="34" class="mx-auto mb-3 text-[var(--text-tertiary)]" />
        {{ translate("暂无 SSH 凭据。密码和私钥由后端加密保存。") }}
      </div>
      <div
        v-else
        class="aw-data-table-wrap aw-mobile-table-wrap rounded-none border-0"
      >
        <table class="aw-data-table aw-mobile-table min-w-[720px]">
          <thead>
            <tr>
              <th>{{ translate("名称") }}</th>
              <th>{{ translate("认证类型") }}</th>
              <th>{{ translate("公钥指纹") }}</th>
              <th>{{ translate("更新时间") }}</th>
              <th class="text-right">{{ translate("操作") }}</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="item in credentials" :key="item.id">
              <td class="aw-mobile-title font-medium">{{ item.name }}</td>
              <td :data-label="translate('认证类型')">
                <div class="flex flex-wrap items-center gap-x-1">
                  <span>{{
                    item.auth_type === "password"
                      ? translate("密码")
                      : translate("私钥")
                  }}</span>
                  <Button
                    v-if="item.auth_type === 'password' && item.has_secret"
                    size="sm"
                    variant="link"
                    aria-haspopup="dialog"
                    :aria-label="translate('查看密码：{0}', item.name)"
                    @click="viewingCredential = item"
                  >
                    <template #icon
                      ><Eye :size="13" aria-hidden="true"
                    /></template>
                    {{ translate("查看密码") }}
                  </Button>
                </div>
              </td>
              <td
                :data-label="translate('公钥指纹')"
                class="aw-mobile-wide max-w-80 truncate font-mono text-xs"
              >
                {{ item.key_fingerprint || "--" }}
              </td>
              <td
                :data-label="translate('更新时间')"
                class="text-xs text-[var(--text-secondary)]"
              >
                {{ formatTime(item.updated_at) }}
              </td>
              <td class="aw-mobile-actions">
                <div class="flex justify-end gap-1">
                  <Button
                    size="sm"
                    variant="ghost"
                    @click="openEditCredential(item)"
                  >
                    <template #icon><Pencil :size="13" /></template
                    >{{ translate("编辑") }}
                  </Button>
                  <Button
                    size="sm"
                    variant="ghost"
                    @click="deletingCredential = item"
                  >
                    <template #icon><Trash2 :size="13" /></template>
                  </Button>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </Card>

    <SSHCredentialPasswordModal
      v-if="viewingCredential"
      :credential="viewingCredential"
      @close="viewingCredential = null"
    />

    <SSHHostFormModal
      :open="hostFormOpen"
      :editing="editingHost"
      :credentials="credentials"
      :preferred-credential-id="preferredCredentialID"
      :exposures="exposures"
      :saving="saving"
      @close="hostFormOpen = false"
      @create-credential="openCreateCredential(true)"
      @invalid="show($event, 'error')"
      @save="saveHost"
    />

    <SSHHostDetailsModal
      :host="detailsMode === 'details' ? detailsHost : null"
      :details="deviceDetails"
      :loading="loadingDetailsID > 0"
      :error="detailsError"
      @close="closeDeviceAction"
      @retry="retryDetails"
    />

    <SSHSingboxDeployModal
      :host="detailsMode === 'singbox' ? detailsHost : null"
      :details="deviceDetails"
      :loading="loadingDetailsID > 0"
      :error="detailsError"
      @close="closeDeviceAction"
      @retry="retryDetails"
    />

    <SSHCredentialFormModal
      v-model:name="credentialForm.name"
      v-model:auth-type="credentialForm.auth_type"
      v-model:secret="credentialForm.secret"
      v-model:passphrase="credentialForm.passphrase"
      :open="credentialFormOpen"
      :editing="editingCredential"
      :saving="saving"
      @close="closeCredentialForm"
      @save="saveCredential"
    />

    <SSHHostShareModal
      :open="shareOpen"
      :hosts="sharingHosts"
      @close="shareOpen = false"
      @imported="importedHost"
    />

    <SSHTerminalModal
      v-if="quickShell"
      open
      :host-name="quickShell.host.name"
      :session="quickShell.session"
      @close="closeShell"
    />

    <Modal
      :open="!!hostKeyPrompt"
      :title="
        hostKeyPrompt?.rotate
          ? translate('Host Key 已变化')
          : translate('首次信任 Host Key')
      "
      size="md"
      :closable="!saving"
      @close="!saving && (hostKeyPrompt = null)"
    >
      <div class="rounded-[var(--radius-lg)] bg-[var(--color-warning-bg)] p-4">
        <div class="flex items-center gap-2 font-medium">
          <ShieldAlert :size="18" class="text-[var(--color-warning)]" />
          {{ hostKeyPrompt?.host.name }}
        </div>
        <p class="mt-3 text-xs text-[var(--text-secondary)]">
          {{
            translate(
              "请通过可信渠道核对 SHA-256 指纹。确认前后端不会发送用户认证信息。",
            )
          }}
        </p>
      </div>
      <dl class="mt-4 space-y-3 text-sm">
        <div>
          <dt class="text-xs text-[var(--text-tertiary)]">
            {{ translate("算法") }}
          </dt>
          <dd class="mt-1 font-mono">
            {{ hostKeyPrompt?.challenge.key_type }}
          </dd>
        </div>
        <div>
          <dt class="text-xs text-[var(--text-tertiary)]">
            {{ translate("当前指纹") }}
          </dt>
          <dd class="mt-1 break-all font-mono text-xs">
            {{ hostKeyPrompt?.challenge.fingerprint_sha256 }}
          </dd>
        </div>
        <div v-if="hostKeyPrompt?.challenge.trusted_fingerprint">
          <dt class="text-xs text-[var(--color-error)]">
            {{ translate("原信任指纹") }}
          </dt>
          <dd class="mt-1 break-all font-mono text-xs">
            {{ hostKeyPrompt.challenge.trusted_fingerprint }}
          </dd>
        </div>
      </dl>
      <template #footer>
        <Button :disabled="saving" @click="hostKeyPrompt = null">{{
          translate("取消")
        }}</Button>
        <Button
          :variant="hostKeyPrompt?.rotate ? 'danger' : 'primary'"
          :loading="saving"
          @click="trustHostKey"
        >
          {{
            hostKeyPrompt?.rotate
              ? translate("确认轮换")
              : translate("确认信任")
          }}
        </Button>
      </template>
    </Modal>

    <Modal
      :open="!!trustedKey"
      :title="translate('已信任 Host Key')"
      size="md"
      :closable="!removingTrust"
      @close="closeHostKey"
    >
      <div class="flex items-center gap-3">
        <Fingerprint :size="24" class="text-[var(--color-success)]" />
        <div>
          <p class="font-medium">{{ trustedKey?.host.name }}</p>
          <p class="text-xs text-[var(--text-tertiary)]">
            {{ trustedKey?.key.key_type }}
          </p>
        </div>
      </div>
      <p
        class="mt-4 break-all rounded-[var(--radius-lg)] bg-[var(--bg-sidebar-hover)] p-3 font-mono text-xs"
      >
        {{ trustedKey?.key.fingerprint_sha256 }}
      </p>
      <p class="mt-3 text-xs text-[var(--text-tertiary)]">
        {{ translate("最近验证：")
        }}{{ formatTime(trustedKey?.key.last_seen_at) }}
      </p>
      <template #footer>
        <Button
          variant="danger"
          :loading="removingTrust"
          @click="deleteHostKey"
          >{{ translate("删除信任") }}</Button
        >
        <Button :disabled="removingTrust" @click="closeHostKey">{{
          translate("关闭")
        }}</Button>
      </template>
    </Modal>

    <ConfirmDialog
      :open="!!deletingHost"
      :title="translate('删除 SSH 主机')"
      :message="
        translate(
          '确认删除 {0}？已保存的 Host Key 将一并删除。',
          deletingHost?.name || '',
        )
      "
      :confirm-text="translate('删除')"
      danger
      @confirm="removeHost"
      @cancel="deletingHost = null"
    />
    <ConfirmDialog
      :open="!!deletingCredential"
      :title="translate('删除 SSH 凭据')"
      :message="
        translate(
          '确认删除 {0}？仍被主机引用时后端会拒绝。',
          deletingCredential?.name || '',
        )
      "
      :confirm-text="translate('删除')"
      danger
      @confirm="removeCredential"
      @cancel="deletingCredential = null"
    />
  </div>
</template>
