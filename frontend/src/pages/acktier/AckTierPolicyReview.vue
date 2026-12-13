<script setup lang="ts">
import CompactRow from "@/components/ui/CompactRow.vue";
import { translate } from "@/services/i18n";
import type { PolicyReview } from "@/services/acktierPolicyApi";

defineProps<{ review: PolicyReview; compiledLabel?: string }>();
</script>

<template>
  <div class="space-y-3 text-sm">
    <ul v-if="review.issues?.length" class="list-disc space-y-1 pl-5">
      <li
        v-for="(issue, index) in review.issues"
        :key="index"
        :class="
          issue.level === 'error'
            ? 'text-[var(--color-error)]'
            : 'text-[var(--text-secondary)]'
        "
        class="break-words"
      >
        {{ issue.level === "error" ? translate("错误") : translate("提示") }} ·
        {{ issue.message }}
      </li>
    </ul>
    <details v-if="review.diff">
      <summary class="focus-ring cursor-pointer font-medium">
        {{ translate("与当前授权的差异") }}
      </summary>
      <ul class="mt-2 list-disc space-y-1 break-words pl-5">
        <li v-for="member in review.diff.added" :key="member.nodeKey">
          {{ translate("新增成员") }} {{ member.name }}
        </li>
        <li v-for="member in review.diff.removed" :key="member.nodeKey">
          {{ translate("移除成员") }} {{ member.name }}
        </li>
        <li
          v-for="{ member, fields } in review.diff.changed"
          :key="member.nodeKey"
        >
          {{ translate("更新成员") }} {{ member.name }}（{{
            fields.join("、")
          }}）
        </li>
        <li v-if="!review.diff.rulesSame">
          {{ translate("编译规则") }} {{ review.diff.rulesBefore }} →
          {{ review.diff.rulesAfter }} {{ translate("条") }}
        </li>
        <li v-if="review.diff.dnsChanged">{{ translate("DNS 配置有变化") }}</li>
        <li v-if="review.diff.stunChanged">
          {{ translate("STUN 配置有变化") }}
        </li>
        <li
          v-if="
            !review.diff.added?.length &&
            !review.diff.removed?.length &&
            !review.diff.changed?.length &&
            review.diff.rulesSame &&
            !review.diff.dnsChanged &&
            !review.diff.stunChanged
          "
        >
          {{ translate("成员、规则、DNS 和 STUN 配置一致") }}
        </li>
      </ul>
    </details>
    <details v-if="review.rules?.length">
      <summary class="focus-ring cursor-pointer font-medium">
        {{ compiledLabel || translate("中心编译结果") }}（{{
          review.rules.length
        }}
        {{ translate("条）") }}
      </summary>
      <div
        role="region"
        :aria-label="compiledLabel || translate('中心编译规则')"
        tabindex="0"
        class="aw-data-table-wrap aw-mobile-table-wrap focus-ring mt-2"
      >
        <table class="aw-data-table aw-fold-table aw-with-metric min-w-[36rem]">
          <thead>
            <tr>
              <th scope="col" class="aw-mobile-name">
                {{ translate("来源") }}
              </th>
              <th scope="col" class="aw-mobile-metric">
                {{ translate("协议") }}
              </th>
              <th scope="col">{{ translate("目的") }}</th>
              <th scope="col">{{ translate("端口") }}</th>
              <th scope="col" class="aw-mobile-status">
                {{ translate("动作") }}
              </th>
            </tr>
          </thead>
          <tbody>
            <CompactRow
              v-for="(rule, index) in review.rules"
              :key="index"
              :label="`${translate('规则')} #${index + 1}`"
            >
              <td
                :data-label="translate('来源')"
                class="aw-mobile-name min-w-24 break-words font-mono text-xs"
              >
                <div class="aw-row-title-text">
                  {{ rule.src?.join("、") || translate("任意") }}
                </div>
                <span class="aw-row-subtitle font-mono">
                  → {{ rule.dst?.join("、") || translate("任意") }}:{{
                    rule.ports
                  }}
                </span>
              </td>
              <td :data-label="translate('协议')" class="aw-mobile-metric">
                {{ rule.proto }}
              </td>
              <td
                :data-label="translate('目的')"
                class="min-w-24 break-words font-mono text-xs"
              >
                {{ rule.dst?.join("、") || translate("任意") }}
              </td>
              <td :data-label="translate('端口')" class="font-mono text-xs">
                {{ rule.ports }}
              </td>
              <td
                :data-label="translate('动作')"
                class="aw-mobile-status whitespace-nowrap"
              >
                {{
                  rule.action === "drop" ? translate("拒绝") : translate("放行")
                }}
              </td>
            </CompactRow>
          </tbody>
        </table>
      </div>
    </details>
  </div>
</template>
