# PasteArc — 20 Flagship Promotional Videos Production Master Plan

> Realistic, native macOS product cinematography (zero synthetic neon hype) aligned directly with PasteArc's 4-pillar website architecture, Cloudflare R2 media delivery, and Mobile-to-Mac conversion funnel.

## 1. Global Production Standards
- **Capture Hygiene:** Hide desktop icons, enable macOS Focus Mode (zero notification popups), clean menu bar, authentic native apps (Xcode, Terminal, Figma, Safari, Numbers, Mail, Zoom/Meet).
- **Dual-Cut Per Feature:**
  1. **Social Cut (`25s` · `9:16` `1080×1920` @ `60fps` CFR):** `0–3s` hook, `3–18s` realistic workflow, `18–25s` payoff + crisp native UI foley (`AAC-LC 48kHz, 128 kbps, -14 LUFS`).
  2. **Website Loop Cut (`10–15s` · `16:9` `1600×900` @ `60fps` muted):** Target **< 3.0 MB** (`VP9 .webm` primary + `H.264 .mp4` `+faststart` fallback + `WebP` peak-action poster `< 80 KB`).
- **9:16 Safe Zones (Reels / Shorts / X):** Keep top `250px`, bottom `420px`, and right `160px` completely clear. Keep all core UI action inside `X: 60–920px, Y: 250–1500px`.

## 2. The 20 Flagship Scripts (4 Pillars × 5 Features)

### Pillar I — Spatial Speed & Cursor Flow
1. **Caret Revolver (`#caret-revolver`)**
   - *Hook (0–3s):* "Stop leaving your text cursor just to grab what you copied two minutes ago."
   - *Workflow (3–18s):* Typing a PR review in Safari/Xcode; trigger Caret Revolver beside the blinking caret, cycle 4 recent clips inline, press Enter to paste with zero panel jumping.
   - *Payoff (18–25s):* "Zero eye travel. Every recent clip revolves at your caret."
2. **120Hz Shake Wheel (`#shake-wheel`)**
   - *Hook:* "Wiggle your cursor. Watch a 120Hz radial clipboard lock onto your hand."
   - *Workflow:* Drag a URL/image/JSON between Figma and Xcode, gently shake—120Hz Shake Wheel blooms under pointer (shoot at `120fps`, add brief `0.5×` slow-mo beat on spring settle for social cut). Flick to run offline OCR or strip URL trackers.
   - *Payoff:* "Trackpad flick in, transformed clip out—zero shortcut gymnastics."
3. **Air Clip / Pin to Air (`#air-clip`)**
   - *Hook:* "Copy a reference once. Float it above every window while you work."
   - *Workflow:* Copy invoice total from Preview, Pin to Air, switch Spaces (`Ctrl+→`) to Numbers/Safari—floating card stays persistently visible above full-screen apps.
   - *Payoff:* "Your working reference stays airborne across every app and Space."
4. **Ghost Air (`#ghost-air`)**
   - *Hook:* "Reference floating on screen—without ever blocking a single click underneath."
   - *Workflow:* Enable Ghost Air over Xcode/editor; cursor clicks and selects code directly *through* the translucent card. Hold `Option` (Option-Peek) to snap opaque, release to melt back.
   - *Payoff:* "Always visible when you look. Invisible to your cursor until you hold Option."
5. **Paste Sequence (`#paste-sequence`)**
   - *Hook:* "Copy five fields once. Paste them in order without switching apps five times."
   - *Workflow:* Copy Name, Email, Role, Org ID, Address back-to-back; switch to Safari form once and tap `⌘V` five times as PasteArc auto-advances `1/5 → 5/5`.
   - *Payoff:* "One window switch. Five ordered pastes. Done in four seconds."

### Pillar II — Capture, Recall & Visual Context
6. **Timeline (`#timeline`)** — Scrub chronological Today / Yesterday / Earlier clusters with source app badges to recover yesterday's `curl` command.
7. **Fuzzy Search — FTS5 + Multilingual (`#fuzzy-search`)** — Type a typo (`dploy prd`) then switch to Persian/non-Latin text; sub-3ms FTS5 narrows 10,000 clips instantaneously.
8. **Clipboard Views (`#clipboard-views`)** — Toggle seamlessly between dense code list, preview cards, and visual screenshot grid.
9. **Open Content Lens (`#open-content-lens`)** — Expand minified JSON or high-res screenshot in a crisp floating inspector without polluting any open file.
10. **Groups (`#groups`)** — Filter `UI Tokens`, `Client A`, and `Release Notes` collections cleanly.

### Pillar III — Reusable Power & Frictionless Input
11. **New Snippet (`#new-snippet`)** — Capture a recurring PR/support reply once and insert everywhere with zero formatting drift.
12. **Inline Hook (`#inline-hook`)** — Clean tracking parameters or transform raw text directly at the caret before pasting.
13. **Pin Board (`#pin-board`)** — Copy 10 transient items to prove history churns while 20 daily essentials stay permanently parked.
14. **Ghost Type (`#ghost-type`)** — Attempt `⌘V` into a paste-blocked banking/VM input; trigger Ghost Type to synthesize clean keystrokes straight in.
15. **Backup & Restore (`#backup-restore`)** — 1-click local archive export in Settings → restore cleanly on a fresh state with all Pin Boards, Groups, and Snippets intact.

### Pillar IV — Privacy, Ephemerality & Live Control
16. **Copy Burn (`#copy-burn`)** — Copy a 2FA code or API token with a live self-destruct fuse; paste into Terminal and watch it vaporize from history and system pasteboard.
17. **Secure Vault (`#secure-vault`)** — RAM-only password/token storage; zero disk write, purged instantly on lock or quit.
18. **Presenting Mode (`#presenting-mode`)** — Split-screen: Presenter's Mac on left (PasteArc visible) vs. Zoom/Meet viewer feed on right (completely invisible).
19. **Pause & Play (`#pause-play`)** — 1-click menu bar pause while copying sensitive data; zero entries captured until resumed.
20. **Ignored Apps (`#ignored-apps`)** — Exclude 1Password/Bitwarden in Privacy settings; `⌘V` still works normally while zero passwords enter history.

## 3. Cloudflare R2 Encoding Commands (`< 3 MB` Web Loops)
```bash
# H.264 MP4 universal fallback (15s @ 60fps, ~2.4 MB)
ffmpeg -i master.mov -t 15 -vf "scale=1600:-2,fps=60" -an \
  -c:v libx264 -preset slow -profile:v high -level 4.2 -pix_fmt yuv420p \
  -crf 24 -maxrate 1450k -bufsize 2900k -g 120 -movflags +faststart \
  pastearc-feature.v1.mp4

# VP9 WebM primary (Chromium/Firefox, ~1.6 MB)
ffmpeg -i master.mov -t 15 -vf "scale=1600:-2,fps=60" -an \
  -c:v libvpx-vp9 -b:v 1100k -maxrate 1300k -bufsize 2200k \
  -crf 31 -row-mt 1 -tile-columns 2 -g 120 \
  pastearc-feature.v1.webm

# Peak-action WebP poster (< 80 KB)
ffmpeg -i master.mov -ss 00:00:06.5 -frames:v 1 -vf "scale=1600:-2" \
  -c:v libwebp -quality 82 -preset picture \
  pastearc-feature.v1.webp
```

## 4. Social-to-Website Deep-Link Funnel
- Tag every bio/comment link with UTM + feature hash so the website scrolls straight to that feature card:
  `?utm_source=reels&utm_medium=social&utm_campaign=flagship20#shake-wheel`
- Mobile visitors automatically receive the **Share / AirDrop to Mac** + **Copy Link** handoff card built into `Website/scripts/release-sync.js`.
