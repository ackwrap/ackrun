<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed } from "vue";
import { ChevronDown, ChevronUp, Loader2, Zap } from "lucide-vue-next";
import type { ProxyGroup, ProxyMap } from "@/services/clash";
import {
  activityInitial,
  groupHealthSummary,
  isBuiltinProxyName,
  isProxyGroup,
  latencyTier,
  latestProxyDelay,
  proxyProtocolLabel,
  resolveProxyName,
  type LatencyTier,
} from "@/utils/controlActivity";
import { proxyGroupFlagStyle, proxyGroupRegion } from "@/utils/proxyGroupFlags";
import { formatSpeed } from "@/utils/traffic";

const props = defineProps<{
  group: ProxyGroup;
  proxies: ProxyMap;
  proxyRates: Record<string, number>;
  expanded: boolean;
  isRunning: boolean;
  testingGroup: boolean;
  testingNodes: Record<string, boolean>;
  savingNode: string;
  searchQuery?: string;
}>();

const emit = defineEmits<{
  toggle: [groupName: string];
  select: [groupName: string, memberName: string];
  testGroup: [groupName: string];
  testNode: [groupName: string, memberName: string];
}>();

const region = computed(() => proxyGroupRegion(props.group.name));
const manual = computed(() => props.group.type.toLowerCase() === "selector");
const health = computed(() => groupHealthSummary(props.group, props.proxies));
const groupDelay = computed(() =>
  latestProxyDelay(props.group.name, props.proxies),
);
const groupDelayTier = computed(() => latencyTier(groupDelay.value));
const resolvedNow = computed(() => {
  if (!props.group.now) return "";
  return resolveProxyName(props.group.now, props.proxies);
});
const groupRate = computed(() => props.proxyRates[props.group.name] || 0);

const visibleMembers = computed(() => {
  const keyword = (props.searchQuery || "").trim().toLowerCase();
  if (!keyword) return props.group.all;
  if (props.group.name.toLowerCase().includes(keyword)) return props.group.all;
  return props.group.all.filter((name) => {
    const resolved = resolveProxyName(name, props.proxies);
    return (
      name.toLowerCase().includes(keyword) ||
      resolved.toLowerCase().includes(keyword)
    );
  });
});

function tierBadgeClass(tier: LatencyTier): string {
  switch (tier) {
    case "good":
      return "aw-latency-good";
    case "mid":
      return "aw-latency-mid";
    case "bad":
      return "aw-latency-bad";
    default:
      return "aw-latency-none";
  }
}

function memberCardData(name: string) {
  const proxy = props.proxies[name];
  const delay = latestProxyDelay(name, props.proxies);
  const tier = latencyTier(delay);
  const selected = props.group.now === name;
  const isGroup = Boolean(proxy && isProxyGroup(proxy));
  const builtin = isBuiltinProxyName(name);
  const testing = Boolean(props.testingNodes[name] || props.testingGroup);
  const protocol = proxyProtocolLabel(proxy, name);
  const resolved = isGroup ? resolveProxyName(name, props.proxies) : "";
  return {
    name,
    delay,
    tier,
    selected,
    isGroup,
    builtin,
    testing,
    protocol,
    resolved: resolved && resolved !== name ? resolved : "",
  };
}
</script>

<template>
  <article
    :data-group-name="group.name"
    class="aw-workbench-card flex flex-col rounded-[var(--radius-lg)] border border-[var(--border-card)] bg-[var(--bg-surface)] p-3.5 shadow-[var(--shadow-card)] transition-colors"
    :class="{ 'aw-workbench-card-expanded': expanded }"
  >
    <div class="flex items-start justify-between gap-2.5">
      <button
        type="button"
        class="focus-ring flex min-w-0 flex-1 items-start gap-2.5 rounded-[var(--radius-md)] text-left"
        :aria-expanded="expanded"
        @click="emit('toggle', group.name)"
      >
        <span
          class="mt-0.5 flex size-7 shrink-0 items-center justify-center"
          aria-hidden="true"
        >
          <span
            v-if="region"
            class="aw-proxy-flag size-6 shrink-0"
            :data-region="region"
            :style="proxyGroupFlagStyle(region)"
          />
          <span
            v-else
            class="grid size-6 place-items-center rounded-[var(--radius-md)] bg-[var(--bg-inset)] text-xs font-bold text-[var(--text-secondary)]"
          >
            {{ activityInitial(group.name) }}
          </span>
        </span>
        <span class="min-w-0 flex-1">
          <span class="flex flex-wrap items-baseline gap-x-2 gap-y-0.5">
            <span
              class="truncate text-sm font-semibold text-[var(--text-primary)]"
              >{{ group.name }}</span
            >
            <span
              class="text-[11px] font-medium tracking-wide text-[var(--text-tertiary)] uppercase tabular-nums"
            >
              {{ group.type }} · {{ health.available }}/{{ health.total }}
            </span>
          </span>
          <span
            class="mt-1 flex min-w-0 items-center gap-1.5 text-xs text-[var(--text-secondary)]"
            :title="
              resolvedNow && resolvedNow !== group.now
                ? `${group.now} › ${resolvedNow}`
                : group.now || translate('尚未选择节点')
            "
          >
            <span
              class="inline-block size-1.5 shrink-0 rounded-full"
              :class="
                group.now
                  ? 'bg-[var(--color-primary)]'
                  : 'bg-[var(--text-disabled)]'
              "
            />
            <span class="truncate">{{
              group.now || translate("尚未选择节点")
            }}</span>
            <span
              v-if="resolvedNow && resolvedNow !== group.now"
              class="truncate text-[var(--text-tertiary)]"
            >
              › {{ resolvedNow }}
            </span>
          </span>
        </span>
      </button>

      <div class="flex shrink-0 flex-col items-end gap-1">
        <div class="flex items-center gap-1.5">
          <button
            type="button"
            class="aw-latency-pill focus-ring inline-flex h-6 items-center gap-1 rounded-full px-2 text-[11px] font-medium tabular-nums transition-colors"
            :class="tierBadgeClass(groupDelayTier)"
            :disabled="!isRunning || testingGroup"
            :title="translate('测速当前策略组')"
            :aria-label="translate('测速当前策略组')"
            @click.stop="emit('testGroup', group.name)"
          >
            <Loader2 v-if="testingGroup" :size="12" class="animate-spin" />
            <Zap v-else-if="groupDelay === null" :size="12" />
            <span>{{
              groupDelay !== null ? `${groupDelay} ms` : translate("测速")
            }}</span>
          </button>
          <button
            type="button"
            class="focus-ring flex size-6 items-center justify-center rounded-full text-[var(--text-tertiary)] hover:bg-[var(--bg-inset)] hover:text-[var(--text-primary)]"
            :aria-label="
              expanded ? translate('收起节点列表') : translate('展开节点列表')
            "
            @click="emit('toggle', group.name)"
          >
            <ChevronUp v-if="expanded" :size="15" />
            <ChevronDown v-else :size="15" />
          </button>
        </div>
        <span class="text-[11px] tabular-nums text-[var(--text-tertiary)]">
          {{ formatSpeed(groupRate) }}
        </span>
      </div>
    </div>

    <!-- 折叠态健康度点阵 / 比例色条 -->
    <div
      v-if="!expanded && health.total > 0"
      class="mt-2.5 cursor-pointer"
      @click="emit('toggle', group.name)"
    >
      <div
        v-if="health.dots.length <= 36"
        class="flex flex-wrap items-center gap-1"
      >
        <span
          v-for="dot in health.dots"
          :key="dot.name"
          class="aw-health-dot inline-block size-2 rounded-[3px] transition-transform"
          :class="[
            tierBadgeClass(dot.tier),
            { 'aw-health-dot-selected': dot.selected },
          ]"
          :title="
            dot.delay !== null ? `${dot.name}: ${dot.delay} ms` : dot.name
          "
        />
      </div>
      <div
        v-else
        class="flex h-1.5 w-full overflow-hidden rounded-full bg-[var(--bg-inset)]"
      >
        <span
          v-for="seg in health.segments"
          :key="seg.tier"
          class="aw-health-segment h-full"
          :class="tierBadgeClass(seg.tier)"
          :style="{ width: `${seg.percent}%` }"
        />
      </div>
    </div>

    <!-- 展开态多列节点小卡片网格 -->
    <div
      v-if="expanded"
      class="mt-3 border-t border-[var(--border-light)] pt-3"
    >
      <div v-if="!manual" class="mb-2 text-[11px] text-[var(--text-tertiary)]">
        {{ translate("该策略组自动选择节点，点击延迟标签可单独测速。") }}
      </div>
      <div v-if="visibleMembers.length" class="aw-node-grid grid gap-2">
        <div
          v-for="member in visibleMembers.map(memberCardData)"
          :key="member.name"
          role="button"
          tabindex="0"
          class="aw-node-tile focus-ring flex min-w-0 flex-col justify-between gap-2 rounded-[var(--radius-md)] border p-2.5 text-left transition-colors"
          :class="[
            member.selected
              ? 'aw-node-tile-selected'
              : 'border-[var(--border-light)] bg-[var(--proxy-node-bg)] hover:bg-[var(--proxy-node-hover)]',
            manual && isRunning && !savingNode
              ? 'cursor-pointer'
              : 'cursor-default',
          ]"
          :aria-pressed="member.selected"
          @click="
            manual && isRunning && !savingNode
              ? emit('select', group.name, member.name)
              : undefined
          "
          @keydown.enter.prevent="
            if (
              $event.target === $event.currentTarget &&
              manual &&
              isRunning &&
              !savingNode
            )
              emit('select', group.name, member.name);
          "
          @keydown.space.prevent="
            if (
              $event.target === $event.currentTarget &&
              manual &&
              isRunning &&
              !savingNode
            )
              emit('select', group.name, member.name);
          "
        >
          <div class="min-w-0">
            <div
              class="truncate text-xs font-medium"
              :title="
                member.resolved
                  ? `${member.name} › ${member.resolved}`
                  : member.name
              "
            >
              {{ member.name }}
            </div>
            <div
              v-if="member.resolved"
              class="mt-0.5 truncate text-[10px] opacity-75"
              :title="member.resolved"
            >
              › {{ member.resolved }}
            </div>
          </div>

          <div class="flex items-center justify-between gap-1.5">
            <span class="truncate text-[11px] opacity-75">
              {{ member.protocol }}
            </span>
            <button
              v-if="!member.builtin"
              type="button"
              class="aw-node-delay focus-ring inline-flex h-5 shrink-0 items-center gap-1 rounded-full px-1.5 text-[11px] font-medium tabular-nums transition-colors"
              :class="tierBadgeClass(member.tier)"
              :disabled="!isRunning || member.testing"
              :title="translate('测速节点 {0}', member.name)"
              :aria-label="translate('测速节点 {0}', member.name)"
              @click.stop="emit('testNode', group.name, member.name)"
            >
              <Loader2 v-if="member.testing" :size="11" class="animate-spin" />
              <template v-else-if="member.delay !== null">
                {{ member.delay }}
              </template>
              <Zap v-else :size="11" />
            </button>
          </div>
        </div>
      </div>
      <p v-else class="py-4 text-center text-xs text-[var(--text-tertiary)]">
        {{ translate("没有匹配的节点") }}
      </p>
    </div>
  </article>
</template>

<style scoped>
.aw-node-grid {
  grid-template-columns: repeat(auto-fill, minmax(148px, 1fr));
}

.aw-workbench-card-expanded {
  border-color: var(--card-hover-border);
}

.aw-node-tile-selected {
  background: var(--button-primary-bg);
  color: var(--button-primary-text);
  border-color: var(--button-primary-border);
}

.aw-latency-good {
  background: var(--latency-good-bg);
  color: var(--latency-good-text);
}

.aw-latency-mid {
  background: var(--latency-mid-bg);
  color: var(--latency-mid-text);
}

.aw-latency-bad {
  background: var(--latency-bad-bg);
  color: var(--latency-bad-text);
}

.aw-latency-none {
  background: var(--bg-inset);
  color: var(--text-tertiary);
}

.aw-node-tile-selected .aw-node-delay.aw-latency-none {
  background: rgba(0, 0, 0, 0.14);
  color: inherit;
}

.aw-health-dot.aw-latency-good {
  background: var(--latency-good-text);
}

.aw-health-dot.aw-latency-mid {
  background: var(--latency-mid-text);
}

.aw-health-dot.aw-latency-bad {
  background: var(--latency-bad-text);
}

.aw-health-dot.aw-latency-none {
  background: var(--text-disabled);
  opacity: 0.45;
}

.aw-health-dot-selected {
  outline: 2px solid var(--color-primary);
  outline-offset: 1px;
}

.aw-health-segment.aw-latency-good {
  background: var(--latency-good-text);
}

.aw-health-segment.aw-latency-mid {
  background: var(--latency-mid-text);
}

.aw-health-segment.aw-latency-bad {
  background: var(--latency-bad-text);
}

.aw-health-segment.aw-latency-none {
  background: var(--text-disabled);
  opacity: 0.35;
}
</style>
