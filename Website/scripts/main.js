(function () {
/**
 * PasteArc Main Controller
 * Coordinates Theme Toggle, Precision Cursor Field, Showcase Stage,
 * 20-Feature Pillar Explorer (with URL hash deep-linking for promo videos),
 * Copy-to-Clipboard pills (with WCAG aria-live), and Mobile Navigation Drawer.
 */


const root = document.documentElement;
const lang = root.lang === "fa" ? "fa" : "en";
const assetPrefix = document.body.dataset.assetPrefix || "";

function initTheme() {
  const toggle = document.getElementById("theme-toggle");
  const icon = document.getElementById("theme-icon");

  function applyTheme(theme) {
    root.setAttribute("data-theme", theme);
    if (icon) icon.textContent = theme === "dark" ? "☀" : "☾";
    try {
      localStorage.setItem("pastearc_theme", theme);
    } catch {
      // Ignore private mode
    }
  }

  let saved = null;
  try { saved = localStorage.getItem("pastearc_theme"); } catch {}
  const initial = saved || (window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
  applyTheme(initial);

  toggle?.addEventListener("click", () => {
    const next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
    applyTheme(next);
  });
}

function initMobileMenu() {
  const btn = document.getElementById("mobile-menu-btn");
  const drawer = document.getElementById("mobile-drawer");
  if (!btn || !drawer) return;

  btn.addEventListener("click", () => {
    const open = drawer.classList.toggle("open");
    btn.setAttribute("aria-expanded", open ? "true" : "false");
  });

  drawer.querySelectorAll("a").forEach((a) => {
    a.addEventListener("click", () => {
      drawer.classList.remove("open");
      btn.setAttribute("aria-expanded", "false");
    });
  });
}

function initCopyButtons() {
  document.querySelectorAll("[data-copy-text]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const text = btn.dataset.copyText;
      if (!text) return;
      try {
        await navigator.clipboard.writeText(text);
        const orig = btn.textContent;
        const copiedLabel = btn.dataset.copiedLabel || (lang === "fa" ? "کپی شد ✓" : "Copied ✓");
        btn.textContent = copiedLabel;
        btn.classList.add("copied");
        const live = document.getElementById("a11y-live");
        if (live) live.textContent = copiedLabel;
        setTimeout(() => {
          btn.textContent = orig;
          btn.classList.remove("copied");
        }, 1800);
      } catch {
        // Clipboard denied
      }
    });
  });
}

const FEATURE_ICONS = {
  "caret-revolver": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9 4h6M9 20h6M12 4v16"/><path d="M17.5 8.5a4.5 4.5 0 0 1 0 7"/><circle cx="19" cy="12" r="1.2" fill="currentColor" stroke="none"/></svg>`,
  "shake-wheel": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="2.5"/><path d="M12 3v6.5M12 14.5V21M4.2 7.5l5.6 3.25M14.2 13.25l5.6 3.25M19.8 7.5l-5.6 3.25M9.8 13.25l-5.6 3.25"/></svg>`,
  "air-clip": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"/></svg>`,
  "ghost-air": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="4" y="5" width="12" height="10" rx="2.5" stroke-dasharray="3 2.5"/><rect x="8" y="9" width="12" height="10" rx="2.5"/><path d="M12 14h4"/></svg>`,
  "paste-sequence": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 6h10M4 12h10M4 18h6"/><path d="M17 7v11m0 0-3-3m3 3 3-3"/></svg>`,
  "timeline": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l3 2"/></svg>`,
  "fuzzy-search": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.8-3.8"/><path d="M8.5 11h5M11 8.5v5"/></svg>`,
  "clipboard-views": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="16" rx="2.5"/><path d="M9 4v16M9 12h12"/></svg>`,
  "open-content-lens": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 12s3.5-6.5 9.5-6.5S21.5 12 21.5 12s-3.5 6.5-9.5 6.5S2.5 12 2.5 12Z"/><circle cx="12" cy="12" r="2.75"/></svg>`,
  "groups": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M8 13h8"/></svg>`,
  "new-snippet": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m8 8-4 4 4 4M16 8l4 4-4 4M13.5 5.5l-3 13"/></svg>`,
  "inline-hook": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="5" width="18" height="14" rx="2.5"/><path d="m7.5 10 2.5 2-2.5 2M12.5 14h4"/></svg>`,
  "pin-board": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="3.5" width="7" height="7" rx="1.5"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.5"/><rect x="13.5" y="13.5" width="7" height="7" rx="1.5"/></svg>`,
  "ghost-type": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.5" y="6" width="19" height="12" rx="2.5"/><path d="M6.5 10h.01M10 10h.01M13.5 10h.01M17 10h.01M7.5 14h9"/></svg>`,
  "backup-restore": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="5" rx="1.5"/><path d="M5 9v9a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V9"/><path d="M9.5 14.5 12 12l2.5 2.5M12 12v5"/></svg>`,
  "copy-burn": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3q1.5 3.5 4.2 5.7A6.5 6.5 0 0 1 18.5 14a6.5 6.5 0 1 1-13 0c0-2.1 1-4.1 2.7-5.4.1 1.4.8 2.4 1.8 2.8-.5-2.6.2-5.4 2-8.4Z"/></svg>`,
  "secure-vault": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="4" y="11" width="16" height="9.5" rx="2.5"/><path d="M8 11V7.5a4 4 0 0 1 8 0V11"/><circle cx="12" cy="15.75" r="1.2" fill="currentColor" stroke="none"/></svg>`,
  "presenting-mode": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4M4 4l16 12"/></svg>`,
  "pause-play": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M10 9v6M14 9v6"/></svg>`,
  "ignored-apps": `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3 5 6v6c0 4.5 3 7.8 7 9 4-1.2 7-4.5 7-9V6z"/><path d="m9 9 6 6"/></svg>`,
};

function initShowcase() {
  const frameEl = document.querySelector(".showcase-frame");
  const videoEl = document.getElementById("showcase-video");
  const baseImgEl = document.getElementById("showcase-img");
  const captionEl = document.getElementById("showcase-caption");
  const shortcutEl = document.getElementById("showcase-shortcut");
  const buttons = Array.from(document.querySelectorAll(".chapter-btn"));
  if (!frameEl || !videoEl || !baseImgEl || !buttons.length) return;

  // Pre-mount one stacked <img> per chapter so all 3 WebP assets preload & decode immediately (0ms tab switch).
  const imgByKey = new Map();
  buttons.forEach((btn, idx) => {
    const key = btn.dataset.chapter;
    const src = `${assetPrefix}assets/showcase/${btn.dataset.file}.webp`;
    let img;
    if (idx === 0) {
      img = baseImgEl;
      if (!img.getAttribute("src")?.endsWith(".webp")) img.src = src;
    } else {
      img = document.createElement("img");
      img.className = "showcase-media";
      img.src = src;
      img.alt = btn.querySelector(".chapter-title")?.textContent || baseImgEl.alt;
      img.width = 1920;
      img.height = 1200;
      img.decoding = "async";
      img.fetchPriority = "low";
      frameEl.insertBefore(img, baseImgEl.nextSibling);
    }
    if (typeof img.decode === "function") {
      img.decode().catch(() => {});
    }
    imgByKey.set(key, img);
  });

  let activeKey = buttons[0].dataset.chapter;

  function loadChapter(btn) {
    const key = btn.dataset.chapter;
    const base = `${assetPrefix}assets/showcase/${btn.dataset.file}`;
    activeKey = key;

    buttons.forEach((b) => {
      const isAct = b === btn;
      b.classList.toggle("active", isAct);
      b.setAttribute("aria-selected", isAct ? "true" : "false");
    });

    if (captionEl) captionEl.textContent = btn.dataset.caption || "";
    if (shortcutEl) shortcutEl.textContent = btn.dataset.shortcut || "";

    videoEl.classList.remove("ready");
    imgByKey.forEach((img, k) => {
      img.classList.toggle("ready", k === key);
    });

    if (btn.dataset.hasVideo === "true" && window.location.protocol !== "file:") {
      videoEl.onloadeddata = () => {
        if (activeKey !== key) return;
        videoEl.classList.add("ready");
      };
      videoEl.onerror = () => {};
      videoEl.src = `${base}.mp4`;
      videoEl.load();
    }
  }

  buttons.forEach((btn) => {
    btn.addEventListener("click", () => loadChapter(btn));
  });

  loadChapter(buttons[0]);
}

async function initFeatureExplorer() {
  const tabsEl = document.getElementById("pillar-tabs");
  const gridEl = document.getElementById("feature-grid");
  if (!tabsEl || !gridEl) return;

  try {
    let catalog = window.PASTE_ARC_FEATURES;
    if (!catalog) {
      const res = await fetch(`${assetPrefix}data/features.json`);
      if (!res.ok) return;
      catalog = await res.json();
    }
    const pillarNames = Object.fromEntries(catalog.pillars.map((p) => [p.id, p[lang] || p.en]));

    let activePillar = "all";

    function renderGrid() {
      const items = activePillar === "all"
        ? catalog.features
        : catalog.features.filter((f) => f.pillar === activePillar);

      gridEl.innerHTML = items.map((f) => {
        const copy = f[lang] || f.en;
        const iconSvg = FEATURE_ICONS[f.id] || "";
        return `
          <article class="feature-card" id="${f.id}">
            <div class="feature-card-top">
              <div class="feature-card-lead">
                <span class="feature-icon" aria-hidden="true">${iconSvg}</span>
                <span class="feature-index">${f.num}</span>
              </div>
              <span class="feature-pillar-tag">${pillarNames[f.pillar] || ""}</span>
            </div>
            <h3>${copy.name}</h3>
            <p>${copy.desc}</p>
            <div class="feature-card-foot">
              <span>${f.shortcut}</span>
              <span>${lang === "fa" ? "۱۰۰٪ آفلاین" : "100% Offline"}</span>
            </div>
          </article>
        `;
      }).join("");
    }

    tabsEl.innerHTML = catalog.pillars.map((p) => `
      <button type="button" class="pillar-tab${p.id === "all" ? " active" : ""}" role="tab" aria-selected="${p.id === "all" ? "true" : "false"}" data-pillar="${p.id}">
        ${p[lang] || p.en}
      </button>
    `).join("");

    tabsEl.addEventListener("click", (e) => {
      const btn = e.target.closest(".pillar-tab");
      if (!btn) return;
      activePillar = btn.dataset.pillar;
      tabsEl.querySelectorAll(".pillar-tab").forEach((b) => {
        const act = b === btn;
        b.classList.toggle("active", act);
        b.setAttribute("aria-selected", act ? "true" : "false");
      });
      renderGrid();
    });

    renderGrid();

    // Deep-link anchor support from promo video UTM links (e.g. #shake-wheel)
    if (window.location.hash) {
      const target = document.getElementById(window.location.hash.slice(1));
      if (target) {
        setTimeout(() => target.scrollIntoView({ behavior: "smooth", block: "center" }), 120);
      }
    }
  } catch {
    // Graceful silent fallback
  }
}

document.addEventListener("DOMContentLoaded", () => {
  initTheme();
  initMobileMenu();
  initCopyButtons();
  window.PasteArc?.initCursorField?.();
  initShowcase();
  window.PasteArc?.initInteractiveDemos?.();
  initFeatureExplorer();
  window.PasteArc?.initDeviceHandoff?.();
  window.PasteArc?.initReleaseSync?.();
});

})();
