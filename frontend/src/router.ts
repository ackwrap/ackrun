import { createRouter, createWebHistory } from "vue-router";
import AppLayout from "@/components/layout/AppLayout.vue";

const control = () => import("@/pages/ControlPage.vue");
const pages = {
  "/": ["控制面板", control],
  "/control": ["控制面板", control],
  "/subscriptions": ["订阅管理", () => import("@/pages/SubscriptionsPage.vue")],
  "/nodes": ["节点管理", () => import("@/pages/NodesPage.vue")],
  "/rules": ["规则管理", () => import("@/pages/RulesPage.vue")],
  "/dns": ["DNS 管理", () => import("@/pages/DNSPage.vue")],
  "/config": ["配置生成", () => import("@/pages/ConfigPage.vue")],
  "/logs": ["日志", () => import("@/pages/LogsPage.vue")],
  "/settings": ["设置", () => import("@/pages/SettingsPage.vue")],
  "/advanced/routing": [
    "节点入口",
    () => import("@/pages/MixedBindingsPage.vue"),
  ],
  "/advanced/ssh": ["SSH 主机", () => import("@/pages/SSHHostsPage.vue")],
  "/advanced/acktier": ["异地组网", () => import("@/pages/AckTierPage.vue")],
} as const;

export const createAppRouter = () => createRouter({
  history: createWebHistory(),
  routes: [
    {
      path: "/",
      component: AppLayout,
      children: [
        ...Object.entries(pages).map(([path, [title, component]]) => ({
          path: path === "/" ? "" : path.slice(1),
          component,
          meta: { title },
        })),
        { path: "advanced/node-exposures", redirect: "/advanced/routing" },
        {
          path: "collections",
          redirect: (to) =>
            to.hash === "#collections"
              ? "/rules"
              : { path: "/nodes", hash: "#node-groups" },
        },
        { path: "advanced", redirect: "/advanced/routing" },
      ],
    },
    {
      path: "/ssh-terminal/:hostId",
      component: () => import("@/pages/SSHTerminalWorkspacePage.vue"),
    },
    { path: "/:pathMatch(.*)*", redirect: "/" },
  ],
});
