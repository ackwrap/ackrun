<script setup lang="ts">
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
        {{ issue.level === "error" ? "错误" : "提示" }} · {{ issue.message }}
      </li>
    </ul>
    <details v-if="review.diff">
      <summary class="focus-ring cursor-pointer font-medium">
        与当前授权的差异
      </summary>
      <ul class="mt-2 list-disc space-y-1 break-words pl-5">
        <li v-for="member in review.diff.added" :key="member.nodeKey">
          新增成员 {{ member.name }}
        </li>
        <li v-for="member in review.diff.removed" :key="member.nodeKey">
          移除成员 {{ member.name }}
        </li>
        <li
          v-for="{ member, fields } in review.diff.changed"
          :key="member.nodeKey"
        >
          更新成员 {{ member.name }}（{{ fields.join("、") }}）
        </li>
        <li v-if="!review.diff.rulesSame">
          编译规则 {{ review.diff.rulesBefore }} →
          {{ review.diff.rulesAfter }} 条
        </li>
        <li v-if="review.diff.dnsChanged">DNS 配置有变化</li>
        <li v-if="review.diff.stunChanged">STUN 配置有变化</li>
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
          成员、规则、DNS 和 STUN 配置一致
        </li>
      </ul>
    </details>
    <details v-if="review.rules?.length">
      <summary class="focus-ring cursor-pointer font-medium">
        {{ compiledLabel || "中心编译结果" }}（{{ review.rules.length }} 条）
      </summary>
      <div
        role="region"
        :aria-label="compiledLabel || '中心编译规则'"
        tabindex="0"
        class="focus-ring mt-2 overflow-x-auto"
      >
        <table class="table table-sm w-full">
          <thead>
            <tr>
              <th scope="col">动作</th>
              <th scope="col">协议</th>
              <th scope="col">来源</th>
              <th scope="col">目的</th>
              <th scope="col">端口</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="(rule, index) in review.rules" :key="index">
              <th scope="row" class="whitespace-nowrap">
                {{ rule.action === "drop" ? "拒绝" : "放行" }}
              </th>
              <td>{{ rule.proto }}</td>
              <td class="min-w-24 break-words font-mono text-xs">
                {{ rule.src?.join("、") || "任意" }}
              </td>
              <td class="min-w-24 break-words font-mono text-xs">
                {{ rule.dst?.join("、") || "任意" }}
              </td>
              <td class="font-mono text-xs">{{ rule.ports }}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </details>
  </div>
</template>
