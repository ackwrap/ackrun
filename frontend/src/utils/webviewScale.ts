// Client rects and pointer coordinates include root zoom; CSS lengths do not.
export function webviewScale() {
  return parseFloat(getComputedStyle(document.documentElement).zoom) || 1;
}
