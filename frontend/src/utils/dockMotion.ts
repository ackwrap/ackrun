// Time, travel, horizontal stretch and lift of the glass capsule.
const stops = [
  [0, 0, 0, 0],
  [0.16, 0.38, 0.93, 1],
  [0.32, 0.78, 1, 0.96],
  [0.52, 1.018, 0.45, 0.66],
  [0.73, 1.007, -0.035, -0.08],
  [1, 1, 0, 0],
];

export function dockFrames(
  from: Pick<DOMRect, "width" | "height">,
  width: number,
  height: number,
  dx: number,
  dy: number,
) {
  const stretch = Math.min(width, Math.abs(dx)) * 0.56;
  const lens: Keyframe[] = [];
  const ink: Keyframe[] = [];
  let prev = { offset: 0, x: dx, y: dy, sx: 1, sy: 1 };
  for (const [offset, travel, pull, lift] of stops) {
    const remaining = 1 - travel;
    const x = dx * remaining;
    const y = dy * remaining;
    const sx = 1 + ((from.width - width) * remaining + pull * stretch) / width;
    const sy = 1 + ((from.height - height) * remaining + lift * 5) / height;
    lens.push({
      offset,
      transform: `translate(${x}px,${y}px) scale(${sx},${sy})`,
    });
    // The inverse of a linear scale isn't linear. Sample just the stretches
    // more finely so the tinted text stays aligned between the six stops.
    const delta = Math.max(Math.abs(sx - prev.sx), Math.abs(sy - prev.sy));
    const steps = offset === 0 ? 1 : Math.max(1, Math.ceil(delta / 0.075));
    for (let i = 1; i <= steps; i++) {
      const mix = (a: number, b: number) => a + (b - a) * (i / steps);
      ink.push({
        offset: mix(prev.offset, offset),
        transform:
          `scale(${1 / mix(prev.sx, sx)},${1 / mix(prev.sy, sy)}) ` +
          `translate(${-mix(prev.x, x)}px,${-mix(prev.y, y)}px)`,
      });
    }
    prev = { offset, x, y, sx, sy };
  }
  return { lens, ink };
}
