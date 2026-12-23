import { request } from "@/services/api";
import { translate } from "@/services/i18n";
import { sameDnsRow } from "./dnsDraft";

export async function requireCurrentDnsRow<T extends { id: number }>(
  list: "servers" | "rules" | "hosts",
  snapshot: T,
  reload: () => void,
) {
  const rows = await request<T[]>(`/dns/${list}`);
  if (
    !Array.isArray(rows) ||
    !sameDnsRow(
      snapshot,
      rows.find((row) => row.id === snapshot.id),
    )
  ) {
    reload();
    throw new Error(
      translate("DNS 条目已更改或删除，操作已取消。请重新打开核对。"),
    );
  }
}
