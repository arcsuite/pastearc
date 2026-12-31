(function () {
  window.PasteArc = window.PasteArc || {};
/**
 * PasteArc Live Release Sync & Device-Aware Conversion Funnel
 * 1. Fetches latest version, direct .dmg URL, and GitHub stars from arcsuite/pastearc
 *    with 10-minute sessionStorage caching and zero-failure static fallback.
 * 2. Detects mobile/tablet visitors (iOS / Android) arriving from Reels/Shorts/X and
 *    surfaces a native Share / AirDrop / Copy Link handoff card instead of a dead .dmg button.
 */

const REPO = "arcsuite/pastearc";
const FALLBACK_RELEASE_URL = `https://github.com/${REPO}/releases/latest`;
const CACHE_KEY = "pastearc_release_cache_v1";
const CACHE_TTL_MS = 10 * 60 * 1000;

function initDeviceHandoff() {
  const ua = navigator.userAgent || "";
  const isMobileOrTablet = /iPhone|iPad|iPod|Android|Mobile/i.test(ua) ||
    (navigator.maxTouchPoints > 1 && /Macintosh/i.test(ua));

  const handoffCard = document.getElementById("mobile-handoff");
  const shareBtn = document.getElementById("mobile-share-btn");
  const copyLinkBtn = document.getElementById("mobile-copy-link");

  if (!handoffCard) return;
  if (isMobileOrTablet) {
    handoffCard.classList.add("visible");
  }

  if (shareBtn) {
    if (typeof navigator.share === "function") {
      shareBtn.addEventListener("click", async () => {
        try {
          await navigator.share({
            title: "PasteArc — Free Offline Clipboard Studio for macOS",
            text: "Native Swift 6 clipboard studio for Apple Silicon (GPLv3). Open on your Mac to install:",
            url: window.location.href
          });
        } catch {
          // User canceled native share sheet
        }
      });
    } else {
      shareBtn.style.display = "none";
    }
  }

  if (copyLinkBtn) {
    copyLinkBtn.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(window.location.href);
        const orig = copyLinkBtn.textContent;
        copyLinkBtn.textContent = copyLinkBtn.dataset.copied || "Copied!";
        copyLinkBtn.classList.add("copied");
        announce(copyLinkBtn.dataset.copied || "Link copied for your Mac.");
        setTimeout(() => {
          copyLinkBtn.textContent = orig;
          copyLinkBtn.classList.remove("copied");
        }, 2000);
      } catch {
        // Fallback ignored cleanly
      }
    });
  }
}

async function initReleaseSync() {
  let cached = null;
  try {
    const raw = sessionStorage.getItem(CACHE_KEY);
    if (raw) {
      const parsed = JSON.parse(raw);
      if (Date.now() - parsed.ts < CACHE_TTL_MS) cached = parsed;
    }
  } catch {
    // Ignore storage restriction
  }

  if (cached) {
    applyReleaseData(cached);
    return;
  }

  try {
    const [relRes, repoRes] = await Promise.all([
      fetch(`https://api.github.com/repos/${REPO}/releases/latest`, { headers: { Accept: "application/vnd.github+json" } }),
      fetch(`https://api.github.com/repos/${REPO}`, { headers: { Accept: "application/vnd.github+json" } })
    ]);

    const data = {
      ts: Date.now(),
      version: "v1.1.0",
      dmgUrl: FALLBACK_RELEASE_URL,
      dmgSize: "",
      stars: null
    };

    if (relRes.ok) {
      const rel = await relRes.json();
      if (rel.tag_name) data.version = rel.tag_name;
      const dmg = Array.isArray(rel.assets)
        ? rel.assets.find((a) => /\.dmg$/i.test(a.name || ""))
        : null;
      if (dmg && dmg.browser_download_url) {
        data.dmgUrl = dmg.browser_download_url;
        if (dmg.size) data.dmgSize = `${(dmg.size / (1024 * 1024)).toFixed(1)} MB`;
      } else if (rel.html_url) {
        data.dmgUrl = rel.html_url;
      }
    }

    if (repoRes.ok) {
      const repo = await repoRes.json();
      if (typeof repo.stargazers_count === "number") {
        data.stars = repo.stargazers_count;
      }
    }

    try {
      sessionStorage.setItem(CACHE_KEY, JSON.stringify(data));
    } catch {
      // Ignore quota
    }
    applyReleaseData(data);
  } catch {
    // Network offline or rate-limited: keep clean static v1.1.0 fallback
  }
}

function applyReleaseData(data) {
  document.querySelectorAll("[data-release-version]").forEach((el) => {
    el.textContent = data.version;
  });

  document.querySelectorAll("[data-release-download]").forEach((el) => {
    if (el.tagName === "A") el.href = data.dmgUrl;
  });

  if (data.dmgSize) {
    document.querySelectorAll("[data-release-size]").forEach((el) => {
      el.textContent = data.dmgSize;
    });
  }

  if (typeof data.stars === "number" && data.stars > 0) {
    document.querySelectorAll("[data-github-stars]").forEach((el) => {
      el.textContent = `★ ${data.stars}`;
    });
  }
}

function announce(msg) {
  const live = document.getElementById("a11y-live");
  if (live) live.textContent = msg;
}

  window.PasteArc.initReleaseSync = initReleaseSync;
  window.PasteArc.initDeviceHandoff = initDeviceHandoff;
})();
