import { translate } from "@/services/i18n";
import type { GeoRuleSet } from "@/services/types";

export const pendingSet = (r: GeoRuleSet) =>
  r.status === "queued" || r.status === "syncing";
export const failedSet = (r: GeoRuleSet) =>
  r.status === "failed" || r.status === "stale";
export function setStatus(r: GeoRuleSet) {
  if (failedSet(r)) {
    const reason = translate(
      (
        {
          timeout: "请求超时",
          missing: "找不到分类",
          database: "数据库未就绪",
          invalid: "校验失败",
          storage: "写入失败",
        } as Record<string, string>
      )[r.error || ""] || "下载失败",
    );
    return r.status === "stale" ? reason + " · " + translate("旧版") : reason;
  }
  if (r.status === "queued") return translate("排队中");
  if (r.status === "ready") return translate("已就绪");
  return r.progress != null && r.progress >= 0
    ? r.progress + "%"
    : translate("准备中");
}

export function geoSummary(sets: GeoRuleSet[]) {
  const active = sets.find((r) => r.status === "syncing");
  const failed = sets.filter(failedSet).length;
  if (!active && failed) return translate("{0} 项更新失败", failed);
  const label = active
    ? setStatus(active)
    : translate(sets.some(pendingSet) ? "排队中" : "分类");
  return (
    label +
    " " +
    sets.filter((r) => r.status === "ready" || r.status === "stale").length +
    "/" +
    sets.length
  );
}
