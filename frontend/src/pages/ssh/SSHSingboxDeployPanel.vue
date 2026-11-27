<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, reactive, ref, watch } from "vue";
import {
  BookOpen,
  CheckCircle2,
  Clipboard,
  ExternalLink,
  Info,
  LoaderCircle,
  RefreshCw,
  Rocket,
  ServerCog,
} from "lucide-vue-next";
import Button from "@/components/ui/Button.vue";
import StatusBadge from "@/components/ui/StatusBadge.vue";
import { sshApi } from "@/services/sshApi";
import type {
  SSHDeviceDetails,
  SSHHost,
  SSHSingboxDeployRequest,
  SSHSingboxDeployResponse,
} from "@/services/sshTypes";
import { writeClipboardText } from "@/utils/clipboard";
import { errorMessage } from "../advanced/advancedUi";
import {
  deployProtocolMap,
  deployProtocolOptions,
  type DeployProtocol,
  validSingboxDomain,
  validSingboxEmail,
  validSingboxIPv4,
  validSingboxIPv6,
} from "./sshSingboxProtocols";

const props = defineProps<{
  host: SSHHost;
  details: SSHDeviceDetails | null;
  detailsError: string;
  detailsLoading: boolean;
}>();
const emit = defineEmits<{
  busy: [value: boolean];
  refresh: [];
}>();

const deploying = ref(false);
const installing = ref(false);
const deployError = ref("");
const notice = ref("");
const noticeError = ref(false);
const result = ref<SSHSingboxDeployResponse | null>(null);
const regenerateConfirmed = ref(false);
const activeStep = ref<1 | 2 | 3>(1);
const protocol = ref<DeployProtocol>("vless-reality");
const form = reactive<SSHSingboxDeployRequest>(emptyForm(props.host));
const steps = [
  translate("检测环境"),
  translate("配置协议"),
  translate("校验并部署"),
] as const;

const detectedStatus = computed(() =>
  props.details?.software?.find((item) => item.key === "sing-box"),
);
const installedVersion = computed(
  () => result.value?.version || detectedStatus.value?.version || "",
);
const clientConfigText = computed(() =>
  result.value ? JSON.stringify(result.value.client_config, null, 2) : "",
);
const protocolMeta = computed(() => deployProtocolMap[protocol.value]);
const environmentReady = computed(
  () => !props.detailsLoading && Boolean(props.details) && !props.detailsError,
);
const installationReady = computed(
  () => environmentReady.value && Boolean(installedVersion.value),
);
const addressValid = computed(() => {
  const value = form.server_address.trim();
  if (/^\d+(?:\.\d+){3}$/.test(value)) return validSingboxIPv4(value);
  return validSingboxDomain(value) || validSingboxIPv6(value);
});
const portValid = computed(
  () =>
    Number.isInteger(form.listen_port) &&
    form.listen_port > 0 &&
    form.listen_port <= 65535 &&
    form.listen_port !== props.host.port,
);
const protocolValid = computed(() => {
  if (protocolMeta.value.tlsMode === "reality") {
    return validSingboxDomain(form.reality_server_name.trim());
  }
  if (protocolMeta.value.tlsMode === "acme") {
    return (
      validSingboxDomain(form.tls_server_name.trim()) &&
      validSingboxEmail(form.acme_email.trim())
    );
  }
  return true;
});
const deploymentReady = computed(
  () =>
    installationReady.value &&
    addressValid.value &&
    portValid.value &&
    protocolValid.value,
);
const protocolStepHint = computed(() => {
  if (!addressValid.value) return translate("请输入有效的客户端连接 IP 或域名");
  if (!portValid.value) return translate("监听端口无效或与 SSH 端口冲突");
  if (!protocolValid.value) return validate();
  return translate("协议参数已通过，可以继续校验并部署。");
});

watch(
  () => props.host.id,
  () => {
    activeStep.value = 1;
    protocol.value = "vless-reality";
    Object.assign(form, emptyForm(props.host));
    deployError.value = "";
    notice.value = "";
    result.value = null;
    regenerateConfirmed.value = false;
  },
);

watch(protocol, (value) => {
  form.protocol = value;
  form.listen_port = deployProtocolMap[value].defaultPort;
  deployError.value = "";
});

function emptyForm(host: SSHHost): SSHSingboxDeployRequest {
  return {
    server_address: host.host_hidden ? "" : host.host,
    protocol: "vless-reality",
    listen_port: 443,
    reality_server_name: "www.microsoft.com",
    tls_server_name: validSingboxDomain(host.host) ? host.host : "",
    acme_email: "",
    replace_existing_config: false,
  };
}

function validate() {
  if (!environmentReady.value) return translate("请先完成远端环境检测");
  if (!installedVersion.value) return translate("请先安装 sing-box");
  if (!addressValid.value) return translate("请输入有效的客户端连接 IP 或域名");
  if (!portValid.value) return translate("监听端口无效或与 SSH 端口冲突");
  if (!protocolValid.value) {
    return protocolMeta.value.tlsMode === "reality"
      ? translate("请填写有效的 Reality 伪装域名")
      : translate("请填写有效的 TLS 证书域名和 ACME 邮箱");
  }
  return "";
}

function nextStep() {
  deployError.value = "";
  if (activeStep.value === 1) {
    if (!installationReady.value) {
      deployError.value = environmentReady.value
        ? translate("请先安装 sing-box")
        : translate("请先完成远端环境检测");
      return;
    }
    activeStep.value = 2;
    return;
  }
  const validationError = validate();
  if (validationError) {
    deployError.value = validationError;
    return;
  }
  activeStep.value = 3;
}

async function install() {
  if (installing.value || !environmentReady.value || installedVersion.value)
    return;
  installing.value = true;
  deployError.value = "";
  notice.value = "";
  emit("busy", true);
  const requestHostID = props.host.id;
  try {
    const response = await sshApi.installSingbox(requestHostID);
    if (props.host.id !== requestHostID) return;
    noticeError.value = false;
    notice.value = translate("{0}，正在重新检测。", response.message);
    emit("refresh");
  } catch (cause) {
    if (props.host.id === requestHostID)
      deployError.value = errorMessage(cause);
  } finally {
    installing.value = false;
    emit("busy", false);
  }
}

function previousStep() {
  if (deploying.value || result.value || activeStep.value === 1) return;
  deployError.value = "";
  activeStep.value = activeStep.value === 3 ? 2 : 1;
}

async function deploy() {
  if (deploying.value || !environmentReady.value) return;
  deployError.value = validate();
  if (deployError.value) return;
  deploying.value = true;
  emit("busy", true);
  result.value = null;
  notice.value = "";
  const requestHostID = props.host.id;
  try {
    const response = await sshApi.deploySingbox(requestHostID, {
      ...form,
      server_address: form.server_address.trim(),
      reality_server_name: form.reality_server_name.trim(),
    });
    if (props.host.id !== requestHostID) return;
    result.value = response;
    regenerateConfirmed.value = false;
    noticeError.value = false;
    notice.value = translate(
      "部署完成。连接信息仅在本次结果中展示，请立即保存。",
    );
  } catch (cause) {
    if (props.host.id === requestHostID)
      deployError.value = errorMessage(cause);
  } finally {
    deploying.value = false;
    emit("busy", false);
  }
}

async function copy(value: string, label: string) {
  try {
    await writeClipboardText(value);
    noticeError.value = false;
    notice.value = translate("{0}已复制", label);
  } catch (cause) {
    noticeError.value = true;
    notice.value = errorMessage(cause);
  }
}
</script>

<template>
  <section>
    <div class="mb-4 flex items-center gap-2">
      <ServerCog :size="19" class="text-[var(--color-primary)]" />
      <h3 class="text-sm font-semibold">
        {{ translate("sing-box 服务端部署") }}
      </h3>
    </div>

    <ol class="wizard-progress" :aria-label="translate('部署步骤')">
      <li
        v-for="(step, index) in steps"
        :key="step"
        class="wizard-step"
        :class="{
          'wizard-step-active': activeStep === index + 1,
          'wizard-step-complete': activeStep > index + 1,
        }"
        :aria-current="activeStep === index + 1 ? 'step' : undefined"
      >
        <span>{{ index + 1 }}</span>
        <strong>{{ step }}</strong>
      </li>
    </ol>

    <section v-if="activeStep === 1" class="step-card">
      <header class="step-header">
        <div class="flex min-w-0 flex-wrap items-baseline gap-x-3 gap-y-1">
          <h4>{{ translate("检测环境") }}</h4>
          <p>{{ translate("检测 sing-box 安装状态与远端部署条件") }}</p>
        </div>
        <Button variant="link" size="sm" @click="emit('refresh')">
          <template #icon><RefreshCw :size="14" /></template
          >{{ translate("重新检测") }}
        </Button>
      </header>
      <div class="environment-row">
        <div class="environment-primary">
          <CheckCircle2
            :size="22"
            :class="
              detailsError
                ? 'text-[var(--color-error)]'
                : environmentReady
                  ? 'text-[var(--color-success)]'
                  : 'text-[var(--color-warning)]'
            "
          />
          <div>
            <strong>{{
              detailsLoading
                ? translate("正在检测")
                : detailsError
                  ? translate("检测失败")
                  : installedVersion
                    ? translate("已安装")
                    : environmentReady
                      ? translate("未安装，请先安装")
                      : translate("等待检测")
            }}</strong>
            <small v-if="detailsLoading">{{
              translate("正在读取远端软件状态")
            }}</small>
            <small v-else-if="installedVersion">{{ installedVersion }}</small>
            <small v-else>{{
              translate("官方 APT 源 · Debian / Ubuntu")
            }}</small>
          </div>
        </div>
        <div class="environment-item">
          <span>{{ translate("服务状态") }}</span>
          <strong>{{
            result
              ? "systemd · active (running)"
              : detailsLoading
                ? translate("正在检测")
                : installedVersion
                  ? translate("配置部署后启用")
                  : translate("安装后保持停用")
          }}</strong>
        </div>
        <div class="environment-item">
          <span>{{ translate("配置保护") }}</span
          ><strong>{{ translate("指纹校验 · 失败回滚") }}</strong>
        </div>
        <div class="environment-item">
          <span>{{ translate("配置文件") }}</span
          ><strong class="font-mono">/etc/sing-box/config.json</strong>
        </div>
      </div>
      <div class="wizard-actions">
        <p>
          {{
            detailsError ||
            (installationReady
              ? translate("sing-box 已安装，可以继续配置协议。")
              : environmentReady
                ? translate("需要先安装官方 sing-box 核心。")
                : translate("等待远端环境检测完成。"))
          }}
        </p>
        <Button
          v-if="!installedVersion"
          variant="primary"
          :loading="installing"
          :disabled="!environmentReady || installing"
          @click="install"
          >{{
            installing
              ? translate("正在安装 sing-box...")
              : translate("安装 sing-box")
          }}</Button
        >
        <Button
          v-else
          variant="primary"
          :disabled="!installationReady"
          @click="nextStep"
          >{{ translate("下一步：配置协议") }}</Button
        >
      </div>
    </section>

    <section v-else-if="activeStep === 2" class="step-card">
      <header class="step-header">
        <div class="flex min-w-0 flex-wrap items-baseline gap-x-3 gap-y-1">
          <h4>{{ translate("配置协议") }}</h4>
          <p>{{ translate("选择部署协议并填写客户端连接所需参数") }}</p>
        </div>
      </header>
      <div class="protocol-fields">
        <label
          >{{ translate("客户端连接地址")
          }}<input
            v-model="form.server_address"
            class="aw-input mt-1 w-full font-mono"
            maxlength="253"
            placeholder="proxy.example.com"
        /></label>
        <label
          >{{ translate("部署协议")
          }}<select v-model="protocol" class="aw-input mt-1 w-full">
            <option
              v-for="item in deployProtocolOptions"
              :key="item.value"
              :value="item.value"
            >
              {{ item.label }}
            </option>
          </select></label
        >
        <label
          >{{ translate("监听端口")
          }}<input
            v-model.number="form.listen_port"
            class="aw-input mt-1 w-full font-mono"
            type="number"
            min="1"
            max="65535"
        /></label>
        <label>
          {{ translate(protocolMeta.parameterLabel) }}
          <input
            v-if="protocolMeta.tlsMode === 'reality'"
            v-model="form.reality_server_name"
            class="aw-input mt-1 w-full font-mono"
            maxlength="253"
          />
          <input
            v-else-if="protocolMeta.tlsMode === 'acme'"
            v-model="form.tls_server_name"
            class="aw-input mt-1 w-full font-mono"
            maxlength="253"
            placeholder="proxy.example.com"
          />
          <input
            v-else
            class="aw-input mt-1 w-full font-mono"
            value="2022-blake3-aes-128-gcm"
            disabled
          />
        </label>
        <label
          >{{ translate(protocolMeta.credentialLabel) }}
          <div class="generated-field mt-1">
            {{ translate(protocolMeta.generatedLabel) }}
          </div></label
        >
      </div>
      <div class="protocol-reference">
        <div class="reference-title">
          <BookOpen :size="16" /><span>{{ translate("配置参考") }}</span>
        </div>
        <ul>
          <li>{{ translate("传输协议：") }}{{ protocolMeta.network }}</li>
          <li>{{ translate("请放行监听端口") }} {{ form.listen_port }}</li>
          <li v-for="item in protocolMeta.references" :key="item">
            {{ translate(item) }}
          </li>
        </ul>
        <label v-if="protocolMeta.tlsMode === 'acme'" class="acme-email-field">
          {{ translate("ACME 联系邮箱（可选）") }}
          <input
            v-model="form.acme_email"
            class="aw-input ml-2 min-w-0 flex-1 font-mono"
            type="email"
            placeholder="ops@example.com"
          />
        </label>
      </div>
      <div class="wizard-actions">
        <p>{{ protocolStepHint }}</p>
        <Button @click="previousStep">{{ translate("上一步") }}</Button>
        <Button
          variant="primary"
          :disabled="!deploymentReady"
          @click="nextStep"
          >{{ translate("下一步：校验并部署") }}</Button
        >
      </div>
    </section>

    <section v-else class="step-card">
      <header class="step-header">
        <div class="flex min-w-0 flex-wrap items-baseline gap-x-3 gap-y-1">
          <h4>{{ translate("校验并部署") }}</h4>
          <p>{{ translate("确认参数后，远端将执行权限、配置与服务检查") }}</p>
        </div>
      </header>
      <div class="check-grid">
        <div class="check-item" :class="{ 'check-passed': environmentReady }">
          <CheckCircle2 :size="20" />
          <div>
            <strong>{{ translate("设备信息读取") }}</strong
            ><small>{{
              environmentReady ? translate("通过") : translate("待检测")
            }}</small>
          </div>
        </div>
        <div class="check-item" :class="{ 'check-passed': addressValid }">
          <CheckCircle2 :size="20" />
          <div>
            <strong>{{ translate("连接地址格式") }}</strong
            ><small>{{
              addressValid ? translate("通过") : translate("待完善")
            }}</small>
          </div>
        </div>
        <div class="check-item" :class="{ 'check-passed': portValid }">
          <CheckCircle2 :size="20" />
          <div>
            <strong>{{ translate("监听端口参数") }}</strong
            ><small>{{
              portValid ? translate("通过") : translate("待完善")
            }}</small>
          </div>
        </div>
        <div class="check-item" :class="{ 'check-passed': protocolValid }">
          <CheckCircle2 :size="20" />
          <div>
            <strong>{{ translate("协议参数") }}</strong
            ><small>{{
              protocolValid ? translate("通过") : translate("待完善")
            }}</small>
          </div>
        </div>
      </div>
      <div class="deploy-actions">
        <div class="min-w-0 flex-1 space-y-3">
          <label class="switch-row">
            <input
              v-model="form.replace_existing_config"
              type="checkbox"
              :disabled="deploying"
            />
            <span class="switch-track"><span /></span>
            <span
              ><strong>{{ translate("允许备份并覆盖未知配置") }}</strong
              ><small>{{
                translate(
                  "Ackwrap 管理的配置始终自动备份；未知或被修改的配置默认拒绝覆盖",
                )
              }}</small></span
            >
          </label>
          <label v-if="installedVersion" class="confirm-row">
            <input
              v-model="regenerateConfirmed"
              type="checkbox"
              :disabled="deploying"
            />
            <span>{{
              translate("我了解重新部署会生成新凭据，并使上次连接信息失效")
            }}</span>
          </label>
        </div>
        <div class="flex flex-wrap justify-end gap-2">
          <Button
            :disabled="deploying || Boolean(result)"
            @click="previousStep"
            >{{ translate("上一步") }}</Button
          >
          <Button
            class="deploy-button"
            variant="primary"
            size="lg"
            :disabled="
              deploying ||
              !deploymentReady ||
              (Boolean(installedVersion) && !regenerateConfirmed)
            "
            @click="deploy"
          >
            <template #icon
              ><LoaderCircle
                v-if="deploying"
                :size="16"
                class="animate-spin" /><Rocket v-else :size="16"
            /></template>
            {{
              deploying
                ? translate("正在校验并启动...")
                : installedVersion
                  ? translate("校验并重新部署")
                  : translate("校验并部署到生产")
            }}
          </Button>
        </div>
      </div>

      <div v-if="result" class="deployment-result">
        <div class="flex items-center gap-2">
          <CheckCircle2 :size="18" class="text-[var(--color-success)]" />
          <h4 class="text-sm font-semibold">
            {{ translate("节点与客户端配置") }}
          </h4>
          <StatusBadge
            status="online"
            :label="translate('部署成功')"
            size="sm"
          />
        </div>
        <p class="text-xs leading-5 text-[var(--text-tertiary)]">
          {{
            translate(
              "连接秘密不会保存到 Ackwrap 数据库。关闭弹窗前请复制分享链接或完整客户端配置。",
            )
          }}
        </p>
        <article
          v-for="node in result.nodes"
          :key="node.type"
          class="result-card"
        >
          <div class="min-w-0 flex-1">
            <div class="flex flex-wrap items-center gap-2">
              <strong class="text-sm">{{ node.name }}</strong
              ><span class="font-mono text-[10px] text-[var(--text-tertiary)]"
                >{{ node.network }} · :{{ node.listen_port }}</span
              >
            </div>
            <p class="mt-1 text-[10px] text-[var(--text-secondary)]">
              {{ translate("连接信息已生成并通过 sing-box 校验") }}
            </p>
          </div>
          <Button
            size="sm"
            variant="ghost"
            @click="copy(node.share_uri, translate('{0} 分享链接', node.name))"
            ><template #icon><Clipboard :size="13" /></template
            >{{ translate("复制链接") }}</Button
          >
          <Button
            size="sm"
            variant="ghost"
            @click="
              copy(
                JSON.stringify(node.client_outbound, null, 2),
                translate('{0} 出站配置', node.name),
              )
            "
            ><template #icon><ExternalLink :size="13" /></template
            >{{ translate("复制出站") }}</Button
          >
        </article>
        <details class="result-config">
          <summary>{{ translate("查看完整 sing-box 客户端配置") }}</summary>
          <div>
            <pre>{{ clientConfigText }}</pre>
            <Button
              class="mt-3"
              size="sm"
              @click="copy(clientConfigText, translate('完整客户端配置'))"
              ><template #icon><Clipboard :size="13" /></template
              >{{ translate("复制完整配置") }}</Button
            >
          </div>
        </details>
        <p class="text-[10px] text-[var(--text-tertiary)]">
          {{ translate("远端配置：") }}{{ result.config_path
          }}<template v-if="result.backup_path">
            {{ translate("· 原配置备份：") }}{{ result.backup_path }}</template
          >
        </p>
      </div>
    </section>

    <p
      class="mt-3 flex items-start gap-2 text-[11px] leading-5 text-[var(--text-tertiary)]"
    >
      <Info :size="14" class="mt-0.5 shrink-0" />
      {{
        translate(
          "实际耗时取决于远端 APT 与证书签发速度；ACME 协议需将域名解析到该服务器并放行 TCP 80。系统不会自动修改 DNS 或防火墙。",
        )
      }}
    </p>

    <p
      v-if="deployError"
      role="alert"
      class="mt-4 rounded-[var(--radius-md)] bg-[var(--color-error-bg)] p-3 text-xs text-[var(--color-error)]"
    >
      {{ deployError }}
    </p>
    <p
      v-if="notice"
      aria-live="polite"
      class="mt-4 rounded-[var(--radius-md)] p-3 text-xs"
      :class="
        noticeError
          ? 'bg-[var(--color-error-bg)] text-[var(--color-error)]'
          : 'bg-[var(--color-success-bg)] text-[var(--color-success)]'
      "
    >
      {{ notice }}
    </p>
  </section>
</template>

<style scoped>
.wizard-progress {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 0.65rem;
  margin-bottom: 0.85rem;
}
.wizard-step {
  display: flex;
  min-width: 0;
  align-items: center;
  gap: 0.6rem;
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  padding: 0.65rem 0.8rem;
  color: var(--text-tertiary);
  background: var(--bg-surface);
}
.wizard-step span {
  display: grid;
  width: 1.75rem;
  height: 1.75rem;
  flex: 0 0 auto;
  place-items: center;
  border-radius: 999px;
  background: var(--button-secondary-bg);
  font-size: 0.8rem;
  font-weight: 700;
}
.wizard-step strong {
  overflow: hidden;
  font-size: 0.75rem;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.wizard-step-active {
  border-color: var(--color-primary);
  color: var(--color-primary);
  background: var(--color-primary-bg);
}
.wizard-step-active span,
.wizard-step-complete span {
  background: var(--color-primary);
  color: var(--button-primary-text);
}
.step-card,
.deployment-result {
  border: 1px solid var(--border-default);
  border-radius: var(--radius-lg);
  background: color-mix(in srgb, var(--bg-surface) 92%, transparent);
}
.step-card {
  padding: 0.9rem 1rem;
}
.wizard-actions {
  display: flex;
  min-height: 3rem;
  align-items: center;
  justify-content: flex-end;
  gap: 0.75rem;
  margin-top: 1rem;
}
.wizard-actions p {
  min-width: 0;
  flex: 1;
  font-size: 0.7rem;
  color: var(--text-tertiary);
}
.step-header {
  display: flex;
  min-height: 2rem;
  align-items: center;
  justify-content: space-between;
  gap: 0.75rem;
}
.step-header h4 {
  font-size: 0.85rem;
  font-weight: 650;
}
.step-header p {
  font-size: 0.68rem;
  color: var(--text-tertiary);
}
.environment-row {
  display: grid;
  gap: 0.75rem;
  margin-top: 0.65rem;
  padding: 0.8rem 1rem;
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  background: color-mix(in srgb, var(--bg-base) 44%, transparent);
}
.environment-primary,
.environment-item {
  min-width: 0;
}
.environment-primary {
  display: flex;
  align-items: center;
  gap: 0.7rem;
}
.environment-primary strong,
.environment-primary small,
.environment-item span,
.environment-item strong {
  display: block;
}
.environment-primary strong,
.environment-item strong {
  overflow: hidden;
  font-size: 0.72rem;
  font-weight: 600;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.environment-primary small,
.environment-item span {
  margin-bottom: 0.15rem;
  font-size: 0.62rem;
  color: var(--text-tertiary);
}
.protocol-fields {
  display: grid;
  gap: 0.75rem;
  margin-top: 0.7rem;
}
.protocol-fields label {
  min-width: 0;
  font-size: 0.65rem;
  color: var(--text-secondary);
}
.generated-field {
  display: flex;
  min-height: 2rem;
  align-items: center;
  justify-content: space-between;
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  padding: 0 0.7rem;
  background: var(--button-secondary-bg);
  color: var(--text-tertiary);
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 0.7rem;
}
.protocol-reference {
  display: grid;
  gap: 0.75rem;
  margin-top: 0.75rem;
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  padding: 0.7rem 0.85rem;
  background: color-mix(in srgb, var(--color-primary) 4%, var(--bg-base));
}
.reference-title {
  display: flex;
  align-items: center;
  gap: 0.4rem;
  color: var(--color-primary);
  font-size: 0.7rem;
  font-weight: 600;
}
.protocol-reference ul {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 0.25rem 1.5rem;
  font-size: 0.64rem;
  color: var(--text-tertiary);
}
.protocol-reference li::before {
  margin-right: 0.4rem;
  content: "•";
}
.acme-email-field {
  display: flex;
  align-items: center;
  gap: 0.5rem;
  font-size: 0.64rem;
  color: var(--text-secondary);
}
.check-grid {
  display: grid;
  gap: 0.5rem;
  margin-top: 0.7rem;
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  padding: 0.75rem 1rem;
  background: color-mix(in srgb, var(--bg-base) 44%, transparent);
}
.check-item {
  display: flex;
  align-items: center;
  gap: 0.55rem;
  color: var(--text-disabled);
}
.check-item strong,
.check-item small {
  display: block;
}
.check-item strong {
  font-size: 0.68rem;
  color: var(--text-secondary);
}
.check-item small {
  margin-top: 0.1rem;
  font-size: 0.62rem;
}
.check-passed {
  color: var(--color-success);
}
.deploy-actions {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 1rem;
  margin-top: 0.7rem;
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  padding: 0.7rem 0.8rem;
  background: color-mix(in srgb, var(--bg-base) 44%, transparent);
}
.switch-row,
.confirm-row {
  display: flex;
  align-items: flex-start;
  gap: 0.55rem;
  font-size: 0.67rem;
  color: var(--text-secondary);
}
.switch-row > input {
  position: absolute;
  opacity: 0;
  pointer-events: none;
}
.switch-track {
  position: relative;
  width: 2.25rem;
  height: 1.2rem;
  flex: 0 0 auto;
  border-radius: 999px;
  background: var(--button-secondary-bg);
  transition: background 160ms ease;
}
.switch-track span {
  position: absolute;
  top: 0.15rem;
  left: 0.15rem;
  width: 0.9rem;
  height: 0.9rem;
  border-radius: 999px;
  background: var(--text-secondary);
  transition:
    transform 160ms ease,
    background 160ms ease;
}
.switch-row > input:checked + .switch-track {
  background: var(--color-primary);
}
.switch-row > input:checked + .switch-track span {
  background: var(--button-primary-text);
  transform: translateX(1.05rem);
}
.switch-row:focus-within .switch-track {
  outline: 2px solid color-mix(in srgb, var(--color-primary) 55%, transparent);
  outline-offset: 2px;
}
.switch-row strong,
.switch-row small {
  display: block;
}
.switch-row strong {
  font-weight: 600;
}
.switch-row small {
  margin-top: 0.15rem;
  color: var(--text-tertiary);
}
.confirm-row {
  color: var(--color-warning);
}
.deploy-button {
  min-width: 15rem;
}
.deployment-result {
  display: grid;
  gap: 0.7rem;
  margin-top: 1rem;
  padding: 1rem;
}
.result-card {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 0.5rem;
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  padding: 0.75rem 1rem;
  background: var(--bg-surface);
}
.result-config {
  border: 1px solid var(--border-default);
  border-radius: var(--radius-md);
  background: var(--bg-surface);
}
.result-config summary {
  cursor: pointer;
  padding: 0.75rem 1rem;
  font-size: 0.7rem;
  font-weight: 600;
}
.result-config > div {
  border-top: 1px solid var(--border-default);
  padding: 0.75rem;
}
.result-config pre {
  max-height: 16rem;
  overflow: auto;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  font-size: 0.62rem;
  line-height: 1.5;
  color: var(--text-secondary);
}
@media (min-width: 720px) {
  .environment-row {
    grid-template-columns: 1.2fr repeat(3, minmax(0, 1fr));
  }
  .protocol-fields {
    grid-template-columns: repeat(5, minmax(0, 1fr));
  }
  .check-grid {
    grid-template-columns: repeat(4, minmax(0, 1fr));
  }
}
@media (max-width: 719px) {
  .wizard-progress {
    gap: 0.35rem;
  }
  .wizard-step {
    justify-content: center;
    padding: 0.55rem;
  }
  .wizard-step strong {
    display: none;
  }
  .step-card {
    padding: 0.8rem;
  }
  .protocol-reference ul {
    grid-template-columns: 1fr;
  }
  .deploy-button {
    width: 100%;
    min-width: 0;
  }
  .wizard-actions {
    align-items: stretch;
    flex-direction: column;
  }
  .wizard-actions > * {
    width: 100%;
  }
}
</style>
