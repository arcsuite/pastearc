/**
 * PasteArc Main Controller
 * Coordinates Theme Toggle, Precision Cursor Field, Showcase Stage,
 * 20-Feature Pillar Explorer (with URL hash deep-linking for promo videos),
 * Copy-to-Clipboard pills (with WCAG aria-live), and Mobile Navigation Drawer.
 */

import { initCursorField } from "./cursor-field.js";
import { initReleaseSync, initDeviceHandoff } from "./release-sync.js";
import { initInteractiveDemos } from "./interactive-demos.js";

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

function initShowcase() {
  const videoEl = document.getElementById("showcase-video");
  const imgEl = document.getElementById("showcase-img");
  const captionEl = document.getElementById("showcase-caption");
  const shortcutEl = document.getElementById("showcase-shortcut");
  const buttons = document.querySelectorAll(".chapter-btn");
  if (!videoEl || !imgEl || !buttons.length) return;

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
    imgEl.classList.remove("ready");

    videoEl.onloadeddata = () => {
      if (activeKey !== key) return;
      videoEl.classList.add("ready");
    };
    videoEl.onerror = () => {
      if (activeKey !== key) return;
      imgEl.onload = () => {
        if (activeKey !== key) return;
        imgEl.classList.add("ready");
      };
      imgEl.src = `${base}.png`;
    };
    videoEl.src = `${base}.mp4`;
    videoEl.load();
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
    const res = await fetch(`${assetPrefix}data/features.json`);
    if (!res.ok) return;
    const catalog = await res.json();
    const pillarNames = Object.fromEntries(catalog.pillars.map((p) => [p.id, p[lang] || p.en]));

    let activePillar = "all";

    function renderGrid() {
      const items = activePillar === "all"
        ? catalog.features
        : catalog.features.filter((f) => f.pillar === activePillar);

      gridEl.innerHTML = items.map((f) => {
        const copy = f[lang] || f.en;
        return `
          <article class="feature-card" id="${f.id}">
            <div class="feature-card-top">
              <span class="feature-index">${f.num}</span>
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
  initCursorField();
  initShowcase();
  initInteractiveDemos();
  initFeatureExplorer();
  initDeviceHandoff();
  initReleaseSync();
});
