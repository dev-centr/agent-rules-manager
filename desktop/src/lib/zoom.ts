import { createSignal } from "solid-js";
import * as api from "~/api";

const ZOOM_KEY = "agent-rules-zoom";
const MIN = 0.5;
const MAX = 2.0;
const STEP = 0.1;

function loadZoom(): number {
  try {
    const n = Number(localStorage.getItem(ZOOM_KEY));
    if (Number.isFinite(n) && n >= MIN && n <= MAX) return Math.round(n * 10) / 10;
  } catch {
    /* ignore */
  }
  return 1.0;
}

const [zoomLevel, setZoomLevel] = createSignal(loadZoom());

export function zoom(): number {
  return zoomLevel();
}

export function applyZoom(next: number) {
  const clamped = Math.min(MAX, Math.max(MIN, Math.round(next * 10) / 10));
  setZoomLevel(clamped);
  try {
    localStorage.setItem(ZOOM_KEY, String(clamped));
  } catch {
    /* ignore */
  }
  void api.setZoom(clamped).catch(() => {});
}

export function zoomIn() {
  applyZoom(zoomLevel() + STEP);
}

export function zoomOut() {
  applyZoom(zoomLevel() - STEP);
}

export function resetZoom() {
  applyZoom(1.0);
}
