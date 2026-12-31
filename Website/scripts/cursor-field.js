(function () {
  window.PasteArc = window.PasteArc || {};
/**
 * PasteArc Precision Drafting Cursor Field (Zero Glow / Zero Shining)
 * Renders an architectural grid of hairline dots and micro-crosshairs (+).
 * Points within the pointer radius subtly rotate and sharpen in contrast like
 * a precision drafting instrument—never a glowing orb or spotlight.
 * Automatically sleeps at 0% CPU when idle, and disables on touch or reduced-motion.
 */

function initCursorField() {
  const canvas = document.getElementById("cursor-field");
  if (!canvas) return;

  const finePointer = window.matchMedia("(hover: hover) and (pointer: fine)");
  const reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  if (!finePointer.matches || reducedMotion.matches) {
    canvas.style.display = "none";
    return;
  }

  const ctx = canvas.getContext("2d", { alpha: true });
  if (!ctx) return;

  const SPACING = 38;
  const RADIUS = 155;
  const LERP = 0.16;

  let width = 0;
  let height = 0;
  let dpr = Math.min(window.devicePixelRatio || 1, 2);

  let targetX = -9999;
  let targetY = -9999;
  let curX = -9999;
  let curY = -9999;
  let active = false;
  let rafId = null;

  let dotColor = "rgba(17, 19, 24, 0.11)";
  let crossColor = "rgba(17, 19, 24, 0.24)";
  let activeColor = "rgba(0, 87, 217, 0.42)";

  function readColors() {
    const styles = getComputedStyle(document.documentElement);
    dotColor = styles.getPropertyValue("--field-dot").trim() || dotColor;
    crossColor = styles.getPropertyValue("--field-cross").trim() || crossColor;
    activeColor = styles.getPropertyValue("--field-active").trim() || activeColor;
  }

  function resize() {
    dpr = Math.min(window.devicePixelRatio || 1, 2);
    width = window.innerWidth;
    height = window.innerHeight;
    canvas.width = Math.floor(width * dpr);
    canvas.height = Math.floor(height * dpr);
    canvas.style.width = `${width}px`;
    canvas.style.height = `${height}px`;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    readColors();
    drawFrame();
  }

  function drawFrame() {
    ctx.clearRect(0, 0, width, height);

    const cols = Math.ceil(width / SPACING) + 1;
    const rows = Math.ceil(height / SPACING) + 1;
    const offsetX = ((width % SPACING) * 0.5) | 0;
    const offsetY = ((height % SPACING) * 0.5) | 0;

    for (let r = 0; r < rows; r++) {
      const y = offsetY + r * SPACING;
      for (let c = 0; c < cols; c++) {
        const x = offsetX + c * SPACING;
        const isMajor = (r % 4 === 0) && (c % 4 === 0);

        let influence = 0;
        let angle = 0;
        if (active) {
          const dx = curX - x;
          const dy = curY - y;
          const dist = Math.hypot(dx, dy);
          if (dist < RADIUS) {
            // Smooth cubic falloff
            const t = 1 - dist / RADIUS;
            influence = t * t * (3 - 2 * t);
            angle = Math.atan2(dy, dx);
          }
        }

        if (influence > 0.04) {
          // Precision compass tick / rotated micro-crosshair (no glow)
          const arm = (isMajor ? 4.2 : 2.6) + influence * 2.2;
          const shift = influence * 2.5;
          const px = x + Math.cos(angle) * shift;
          const py = y + Math.sin(angle) * shift;

          ctx.save();
          ctx.translate(px, py);
          ctx.rotate(angle * 0.25);
          ctx.strokeStyle = influence > 0.45 ? activeColor : crossColor;
          ctx.lineWidth = isMajor ? 1.15 : 0.9;
          ctx.beginPath();
          ctx.moveTo(-arm, 0);
          ctx.lineTo(arm, 0);
          ctx.moveTo(0, -arm);
          ctx.lineTo(0, arm);
          ctx.stroke();
          ctx.restore();
        } else if (isMajor) {
          // Resting architectural micro-crosshair
          ctx.strokeStyle = dotColor;
          ctx.lineWidth = 0.85;
          ctx.beginPath();
          ctx.moveTo(x - 2.5, y);
          ctx.lineTo(x + 2.5, y);
          ctx.moveTo(x, y - 2.5);
          ctx.lineTo(x, y + 2.5);
          ctx.stroke();
        } else {
          // Resting crisp drafting dot
          ctx.fillStyle = dotColor;
          ctx.fillRect(x - 0.65, y - 0.65, 1.3, 1.3);
        }
      }
    }
  }

  function tick() {
    const dx = targetX - curX;
    const dy = targetY - curY;
    curX += dx * LERP;
    curY += dy * LERP;

    drawFrame();

    if (Math.hypot(dx, dy) > 0.35) {
      rafId = requestAnimationFrame(tick);
    } else {
      curX = targetX;
      curY = targetY;
      drawFrame();
      rafId = null;
    }
  }

  function schedule() {
    if (!rafId) rafId = requestAnimationFrame(tick);
  }

  window.addEventListener("pointermove", (e) => {
    if (!active) {
      curX = e.clientX;
      curY = e.clientY;
    }
    active = true;
    targetX = e.clientX;
    targetY = e.clientY;
    schedule();
  }, { passive: true });

  window.addEventListener("pointerleave", () => {
    active = false;
    targetX = -9999;
    targetY = -9999;
    drawFrame();
  });

  window.addEventListener("resize", resize, { passive: true });

  // Re-read tokens whenever light/dark theme flips
  const observer = new MutationObserver(() => {
    readColors();
    drawFrame();
  });
  observer.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });

  resize();
}

  window.PasteArc.initCursorField = initCursorField;
})();
