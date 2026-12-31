(function () {
  window.PasteArc = window.PasteArc || {};
/**
 * ArcSuite Icon Dot Matrix Cursor Field (Zero Glow / Zero Shining)
 * Inspired directly by the geometric circular dot pattern behind the PasteArc
 * & Arc-family app icons, paired with the icon's cobalt-blue clipboard bars
 * and warm-gold bezel compass ticks.
 * Sleeps at 0% CPU when idle, and disables on touch or prefers-reduced-motion.
 */

function parseRGB(str, fallback) {
  const parts = (str || "").split(",").map((s) => parseFloat(s.trim()));
  if (parts.length === 3 && parts.every((n) => !Number.isNaN(n))) return parts;
  return fallback;
}

function lerp(a, b, t) {
  return a + (b - a) * t;
}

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

  const SPACING = 34;
  const RADIUS = 168;
  const LERP_POS = 0.16;
  const TWO_PI = Math.PI * 2;

  let width = 0;
  let height = 0;
  let dpr = Math.min(window.devicePixelRatio || 1, 2);

  let targetX = -9999;
  let targetY = -9999;
  let curX = -9999;
  let curY = -9999;
  let active = false;
  let rafId = null;

  let baseRGB = [22, 46, 32];
  let baseAlpha = 0.15;
  let blueRGB = [0, 99, 184];
  let goldRGB = [204, 148, 20];

  function readColors() {
    const styles = getComputedStyle(document.documentElement);
    baseRGB = parseRGB(styles.getPropertyValue("--field-dot"), baseRGB);
    const parsedAlpha = parseFloat(styles.getPropertyValue("--field-dot-alpha"));
    if (!Number.isNaN(parsedAlpha)) baseAlpha = parsedAlpha;
    blueRGB = parseRGB(styles.getPropertyValue("--field-active"), blueRGB);
    goldRGB = parseRGB(styles.getPropertyValue("--field-gold"), goldRGB);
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

  function drawRoundedTick(cx, cy, w, h, angle) {
    const r = h * 0.5;
    const hw = w * 0.5;
    const hh = h * 0.5;
    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(angle);
    ctx.beginPath();
    ctx.roundRect(-hw, -hh, w, h, r);
    ctx.fill();
    ctx.restore();
  }

  function drawFrame() {
    ctx.clearRect(0, 0, width, height);

    const cols = Math.ceil(width / SPACING) + 1;
    const rows = Math.ceil(height / SPACING) + 1;
    const offsetX = ((width % SPACING) * 0.5) | 0;
    const offsetY = ((height % SPACING) * 0.5) | 0;

    const restFill = `rgba(${baseRGB[0]}, ${baseRGB[1]}, ${baseRGB[2]}, ${baseAlpha})`;
    const anchorRestFill = `rgba(${baseRGB[0]}, ${baseRGB[1]}, ${baseRGB[2]}, ${(baseAlpha * 1.45).toFixed(3)})`;

    for (let r = 0; r < rows; r++) {
      const y = offsetY + r * SPACING;
      for (let c = 0; c < cols; c++) {
        const x = offsetX + c * SPACING;
        const isAnchor = (r % 4 === 0) && (c % 4 === 0);

        let influence = 0;
        let angle = 0;
        if (active) {
          const dx = curX - x;
          const dy = curY - y;
          const dist = Math.hypot(dx, dy);
          if (dist < RADIUS) {
            const t = 1 - dist / RADIUS;
            influence = t * t * (3 - 2 * t); // smoothstep falloff
            angle = Math.atan2(dy, dx);
          }
        }

        if (influence > 0.03) {
          const accent = isAnchor ? goldRGB : blueRGB;
          const cr = Math.round(lerp(baseRGB[0], accent[0], influence));
          const cg = Math.round(lerp(baseRGB[1], accent[1], influence));
          const cb = Math.round(lerp(baseRGB[2], accent[2], influence));
          const ca = lerp(isAnchor ? baseAlpha * 1.45 : baseAlpha, isAnchor ? 0.72 : 0.52, influence);

          // Gentle magnetic shift away from pointer for tactile depth (no glow)
          const shift = influence * 2.4;
          const px = x - Math.cos(angle) * shift;
          const py = y - Math.sin(angle) * shift;

          ctx.fillStyle = `rgba(${cr}, ${cg}, ${cb}, ${ca.toFixed(3)})`;

          if (isAnchor && influence > 0.25) {
            // Subtle gold compass bezel tick (echoing the PasteArc icon's 4 gold ticks)
            const tickW = lerp(3.4, 7.2, influence);
            const tickH = lerp(2.0, 2.3, influence);
            const snappedAngle = ((r + c) % 8 === 0) ? 0 : Math.PI * 0.5;
            drawRoundedTick(px, py, tickW, tickH, snappedAngle);
          } else {
            // Signature circular Arc-family icon dot scaling crisply under cursor
            const dotRadius = (isAnchor ? 2.0 : 1.45) + influence * (isAnchor ? 1.65 : 1.55);
            ctx.beginPath();
            ctx.arc(px, py, dotRadius, 0, TWO_PI);
            ctx.fill();
          }
        } else {
          // Resting crisp circular dot matching the PasteArc app icon dot matrix
          ctx.fillStyle = isAnchor ? anchorRestFill : restFill;
          ctx.beginPath();
          ctx.arc(x, y, isAnchor ? 1.85 : 1.4, 0, TWO_PI);
          ctx.fill();
        }
      }
    }
  }

  function tick() {
    const dx = targetX - curX;
    const dy = targetY - curY;
    curX += dx * LERP_POS;
    curY += dy * LERP_POS;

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

  const observer = new MutationObserver(() => {
    readColors();
    drawFrame();
  });
  observer.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });

  resize();
}

  window.PasteArc.initCursorField = initCursorField;
})();
