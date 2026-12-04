export type AccessRaceTone = "checking" | "good" | "mid" | "bad" | "offline";

export interface AccessRaceMotion {
  distance: number;
  travelMs: number;
  roadMs: number;
}

const DEFAULT_MOTION: Record<
  Exclude<AccessRaceTone, "checking">,
  AccessRaceMotion
> = {
  good: { distance: 1, travelMs: 460, roadMs: 720 },
  mid: { distance: 0.5, travelMs: 680, roadMs: 1250 },
  bad: { distance: 0.25, travelMs: 960, roadMs: 2400 },
  offline: { distance: 0, travelMs: 1400, roadMs: 0 },
};

/** Map finite latency (ms) monotonically to normalized track progress (0.06..1.0). */
export function accessRaceDistance(latencyMs: number): number {
  const ms = Math.max(0, latencyMs);
  if (ms <= 100) {
    return 1 - 0.22 * (ms / 100);
  }
  if (ms <= 300) {
    return 0.78 - 0.36 * ((ms - 100) / 200);
  }
  return 0.06 + 0.36 / (1 + (ms - 300) / 320);
}

/** Resolve continuous runner distance and durations from tone and optional latency. */
export function resolveAccessRaceMotion(
  tone: AccessRaceTone,
  latencyMs?: number | null,
): AccessRaceMotion | null {
  if (tone === "checking") {
    return null;
  }
  if (tone === "offline") {
    return DEFAULT_MOTION.offline;
  }
  if (
    typeof latencyMs !== "number" ||
    !Number.isFinite(latencyMs) ||
    latencyMs < 0
  ) {
    return DEFAULT_MOTION[tone];
  }
  const distance = accessRaceDistance(latencyMs);
  return {
    distance,
    travelMs: Math.round(400 + (1 - distance) * 560),
    roadMs: Math.round(2500 - distance * 1850),
  };
}
