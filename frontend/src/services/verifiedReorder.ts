import { translate } from "./i18n";

// These endpoints replace the complete order, including hidden and fixed rows.
export async function verifiedReorder<T extends { id: number }>(
  previous: T[],
  ids: number[],
  read: () => Promise<T[]>,
  write: () => Promise<{ success: boolean }>,
  sameRow: (before: T, current: T) => boolean,
): Promise<T[]> {
  const current = await read();
  if (
    !Array.isArray(current) ||
    current.length !== previous.length ||
    previous.some((row, i) => !current[i] || !sameRow(row, current[i]))
  ) {
    throw new Error(translate("列表已更改，已取消排序。请核对最新顺序。"));
  }
  const result = await write();
  const actual = await read();
  if (
    result?.success !== true ||
    !Array.isArray(actual) ||
    actual.length !== ids.length ||
    ids.some((id, i) => actual[i]?.id !== id)
  ) {
    throw new Error(translate("保存请求已完成，但无法核实结果，请重新读取"));
  }
  return actual;
}
