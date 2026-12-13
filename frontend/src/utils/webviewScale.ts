// Legacy WebViews already return client rects in unzoomed layout pixels.
export function webviewScale() {
  return document.documentElement.currentCSSZoom ?? 1;
}

// Pointer events and innerHeight stay in viewport pixels on both engines.
export function viewportToClientRectScale() {
  const root = document.documentElement;
  if (root.currentCSSZoom != null) return 1;
  return 1 / (parseFloat(getComputedStyle(root).zoom) || 1);
}
