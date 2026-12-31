(function () {
  window.PasteArc = window.PasteArc || {};
/**
 * PasteArc Interactive Browser Micro-Demos
 * Lets visitors feel Caret Revolver & 120Hz Shake Wheel right inside the page
 * using either mouse clicks or keyboard navigation (ArrowUp/ArrowDown/Enter).
 */

const REVOLVER_CLIPS = [
  { code: "brew install --cask arcsuite/tap/pastearc", tag: "Terminal" },
  { code: "https://github.com/arcsuite/pastearc", tag: "Safari" },
  { code: "SELECT * FROM clips_fts WHERE clips_fts MATCH 'swift*'", tag: "SQLite" },
  { code: "#0057D9", tag: "Figma" }
];

const WHEEL_TRANSFORMS = {
  cleanUrl: {
    label: "Strip URL Trackers",
    output: "https://github.com/arcsuite/pastearc  (removed utm_source, fbclid, ref)"
  },
  sha256: {
    label: "Offline SHA-256",
    output: "sha256: 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
  },
  json: {
    label: "Format JSON",
    output: '{\n  "app": "PasteArc",\n  "telemetryBytes": 0,\n  "assertions": "1031 / 1031"\n}'
  },
  ocr: {
    label: "Vision OCR",
    output: "Extracted 100% locally via Apple Vision Framework — 0 bytes sent."
  },
  pinAir: {
    label: "Pin to Air",
    output: "Floating above all Spaces · Ghost Click-Through ON · Hold Option to Peek"
  },
  copyBurn: {
    label: "Copy Burn (30s)",
    output: "Ephemeral fuse armed — auto-vaporizes from history & pasteboard after paste."
  }
};

function initInteractiveDemos() {
  initRevolverDemo();
  initWheelDemo();
}

function initRevolverDemo() {
  const listEl = document.getElementById("revolver-demo-list");
  const pastedEl = document.getElementById("revolver-demo-pasted");
  if (!listEl || !pastedEl) return;

  let activeIdx = 0;

  function render() {
    listEl.querySelectorAll(".revolver-item").forEach((btn, i) => {
      const isActive = i === activeIdx;
      btn.classList.toggle("active", isActive);
      btn.setAttribute("aria-selected", isActive ? "true" : "false");
    });
    pastedEl.textContent = REVOLVER_CLIPS[activeIdx].code;
  }

  listEl.innerHTML = REVOLVER_CLIPS.map((clip, i) => `
    <button type="button" class="revolver-item${i === 0 ? " active" : ""}" role="option" aria-selected="${i === 0 ? "true" : "false"}" data-idx="${i}">
      <code>${escapeHtml(clip.code)}</code>
      <span class="revolver-item-tag">${clip.tag}</span>
    </button>
  `).join("");

  listEl.addEventListener("click", (e) => {
    const btn = e.target.closest(".revolver-item");
    if (!btn) return;
    activeIdx = Number(btn.dataset.idx);
    render();
  });

  listEl.addEventListener("keydown", (e) => {
    if (e.key === "ArrowDown") {
      e.preventDefault();
      activeIdx = (activeIdx + 1) % REVOLVER_CLIPS.length;
      render();
      listEl.children[activeIdx]?.focus();
    } else if (e.key === "ArrowUp") {
      e.preventDefault();
      activeIdx = (activeIdx - 1 + REVOLVER_CLIPS.length) % REVOLVER_CLIPS.length;
      render();
      listEl.children[activeIdx]?.focus();
    }
  });

  render();
}

function initWheelDemo() {
  const ring = document.getElementById("wheel-demo-ring");
  const out = document.getElementById("wheel-demo-output");
  if (!ring || !out) return;

  function selectSlice(key) {
    const spec = WHEEL_TRANSFORMS[key];
    if (!spec) return;
    ring.querySelectorAll(".wheel-slice").forEach((btn) => {
      const active = btn.dataset.slice === key;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-pressed", active ? "true" : "false");
    });
    out.textContent = spec.output;
  }

  ring.addEventListener("click", (e) => {
    const btn = e.target.closest(".wheel-slice");
    if (!btn) return;
    selectSlice(btn.dataset.slice);
  });

  selectSlice("cleanUrl");
}

function escapeHtml(str) {
  return str.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

  window.PasteArc.initInteractiveDemos = initInteractiveDemos;
})();
