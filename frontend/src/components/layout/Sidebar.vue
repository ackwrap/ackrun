<script setup lang="ts">
import { translate } from "@/services/i18n";
import { computed, ref, watch } from "vue";
import { useRoute } from "vue-router";
import {
  LayoutDashboard,
  Settings,
  Activity,
  RadioTower,
  Network,
  ListChecks,
  ServerCog,
  FileCode,
  ChevronLeft,
  ChevronRight,
  Wrench,
  Route,
  ChevronDown,
  SquareTerminal,
  Waypoints,
  X,
} from "lucide-vue-next";
import CreamSticker from "@/components/ui/CreamSticker.vue";
const props = withDefaults(
  defineProps<{ collapsed: boolean; mobileOpen?: boolean }>(),
  { mobileOpen: false },
);
const emit = defineEmits<{ toggle: []; close: [] }>();
const route = useRoute();
const ackTierPath = "/advanced/acktier";
const activePath = computed(() =>
  route.path === "/control" ? "/" : route.path,
);
const advancedActive = computed(
  () => route.path.startsWith("/advanced") && route.path !== ackTierPath,
);
const advancedOpen = ref(advancedActive.value);
const items = [
  [translate("控制面板"), LayoutDashboard, "/"],
  [translate("异地组网"), Waypoints, ackTierPath],
  [translate("订阅管理"), RadioTower, "/subscriptions"],
  [translate("节点管理"), Network, "/nodes"],
  [translate("规则管理"), ListChecks, "/rules"],
  [translate("DNS 管理"), ServerCog, "/dns"],
  [translate("配置生成"), FileCode, "/config"],
  [translate("日志"), Activity, "/logs"],
  [translate("设置"), Settings, "/settings"],
] as const;
const advancedItems = [
  [translate("节点入口"), Route, "/advanced/routing"],
  [translate("SSH 主机"), SquareTerminal, "/advanced/ssh"],
] as const;

watch(
  () => route.path,
  () => {
    if (advancedActive.value) advancedOpen.value = true;
  },
);

function toggleAdvanced() {
  if (props.collapsed && !props.mobileOpen) {
    emit("toggle");
    advancedOpen.value = true;
    return;
  }
  advancedOpen.value = !advancedOpen.value;
}
</script>
<template>
  <aside
    class="aw-sidebar h-screen shrink-0 flex-col bg-[var(--bg-sidebar)] text-[var(--text-sidebar)] transition-[width] duration-300"
    :data-collapsed="collapsed && !mobileOpen"
    :class="[
      mobileOpen
        ? 'fixed inset-y-0 left-0 z-50 flex w-64 shadow-[var(--shadow-xl)] lg:static lg:z-auto lg:shadow-none'
        : 'hidden lg:flex',
      collapsed ? 'lg:w-16' : 'lg:w-56',
    ]"
  >
    <div
      class="aw-sidebar-brand flex h-[62px] items-center justify-center border-b border-[var(--border-light)]"
    >
      <img src="/favicon.png" alt="AckWrap" class="h-9 w-9" /><b
        v-if="!collapsed || mobileOpen"
        class="ml-3 text-lg text-[var(--text-primary)]"
        >AckWrap</b
      >
      <CreamSticker
        v-if="!collapsed || mobileOpen"
        kind="rabbit"
        class="aw-sidebar-rabbit"
      />
      <button
        v-if="mobileOpen"
        id="close-workspace-navigation"
        type="button"
        class="focus-ring absolute right-2 top-2 grid size-8 place-items-center rounded-[var(--radius-control)] hover:bg-[var(--bg-sidebar-hover)] lg:hidden"
        :aria-label="translate('关闭导航')"
        @click="$emit('close')"
      >
        <X :size="16" aria-hidden="true" />
      </button>
    </div>
    <nav
      id="workspace-navigation"
      :aria-label="translate('主导航')"
      class="aw-sidebar-nav flex-1 space-y-0.5 overflow-y-auto px-4 py-5"
    >
      <RouterLink
        v-for="[label, icon, path] in items"
        :key="path"
        :to="path"
        class="aw-nav-item focus-ring flex h-10 items-center gap-3 rounded-[var(--radius-lg)] border border-transparent px-4"
        :data-active="activePath === path"
        :aria-label="label"
        :aria-current="activePath === path ? 'page' : undefined"
        :class="[
          activePath !== path && 'hover:bg-[var(--bg-sidebar-hover)]',
          collapsed && 'lg:justify-center lg:px-0',
        ]"
        @click="$emit('close')"
      >
        <component :is="icon" :size="18" />
        <span :class="collapsed ? 'lg:hidden' : ''">{{ label }}</span>
      </RouterLink>
      <div>
        <button
          type="button"
          class="aw-nav-item focus-ring flex h-10 w-full items-center gap-3 rounded-[var(--radius-lg)] border border-transparent px-4 text-left"
          :data-active="advancedActive"
          :class="[
            !advancedActive && 'hover:bg-[var(--bg-sidebar-hover)]',
            collapsed && 'lg:justify-center lg:px-0',
          ]"
          :aria-label="translate('高级功能')"
          aria-controls="advanced-navigation"
          :aria-expanded="advancedOpen && (!collapsed || mobileOpen)"
          @click="toggleAdvanced"
        >
          <Wrench :size="18" />
          <span :class="collapsed ? 'lg:hidden' : ''" class="min-w-0 flex-1">{{
            translate("高级功能")
          }}</span>
          <ChevronDown
            v-if="!collapsed || mobileOpen"
            :size="15"
            class="transition-transform"
            :class="advancedOpen && 'rotate-180'"
          />
        </button>
        <div
          id="advanced-navigation"
          v-show="advancedOpen && (!collapsed || mobileOpen)"
          class="mt-1 space-y-1 border-l border-[var(--border-light)] pl-3"
        >
          <RouterLink
            v-for="[label, icon, path] in advancedItems"
            :key="path"
            :to="path"
            :aria-current="$route.path === path ? 'page' : undefined"
            class="focus-ring flex h-9 items-center gap-2.5 rounded-[var(--radius-md)] px-3 text-xs text-[var(--text-secondary)]"
            :class="
              $route.path === path
                ? 'bg-[var(--bg-sidebar-hover)] text-[var(--color-primary-hover)]'
                : 'hover:bg-[var(--bg-sidebar-hover)] hover:text-[var(--text-primary)]'
            "
            @click="$emit('close')"
          >
            <component :is="icon" :size="15" />
            <span>{{ label }}</span>
          </RouterLink>
        </div>
      </div>
    </nav>
    <CreamSticker
      v-if="!collapsed || mobileOpen"
      kind="sidebar-sky"
      class="aw-sidebar-decoration"
    />
    <button
      type="button"
      :aria-label="collapsed ? translate('展开侧栏') : translate('收起侧栏')"
      class="focus-ring m-3 hidden h-8 items-center justify-center rounded-[var(--radius-control)] lg:flex"
      @click="$emit('toggle')"
    >
      <ChevronRight v-if="collapsed" :size="16" /><ChevronLeft
        v-else
        :size="16"
      />
    </button>
  </aside>
</template>
