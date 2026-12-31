#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

echo "================================================================"
echo "PasteArc Automated Quality Gate (Architecture + Hygiene + Stress)"
echo "================================================================"

echo "[1/4] Verifying Architecture Layer Boundaries & Code Hygiene..."
python3 - <<'PY'
import os, re, sys

root = os.getcwd()
errors = []

def check_forbidden_imports(module_dir, forbidden):
    base = os.path.join(root, "Sources", module_dir)
    for dp, _, fns in os.walk(base):
        for fn in fns:
            if not fn.endswith(".swift"):
                continue
            p = os.path.join(dp, fn)
            txt = open(p, encoding="utf-8", errors="ignore").read()
            for mod in forbidden:
                if re.search(rf'^\s*(@preconcurrency\s+)?import\s+{mod}\b', txt, re.M):
                    errors.append(f"Boundary violation: {module_dir}/{fn} imports forbidden module '{mod}'")

# CoreModels: Pure domain layer (zero UI or engine coupling)
check_forbidden_imports("CoreModels", ["AppKit", "SwiftUI", "StorageEngine", "AppCore", "PlatformServices", "DesignSystem"])
# DesignSystem: Pure UI foundation (zero domain/storage/app coupling)
check_forbidden_imports("DesignSystem", ["CoreModels", "StorageEngine", "AppCore", "PlatformServices", "ClipboardEngine", "PasteDispatch"])
# PlatformServices: Never depends on PasteArcApp
check_forbidden_imports("PlatformServices", ["PasteArcApp"])

# Check for orphan .swift files directly under Sources/ or outside Package.swift targets
declared_targets = {
    "CoreModels", "PrivacyShield", "StorageEngine", "ClipboardEngine",
    "ContentIntelligence", "PasteDispatch", "AppCore", "DesignSystem",
    "PlatformServices", "PasteArcApp", "ReliabilityVerifier"
}
for entry in os.listdir(os.path.join(root, "Sources")):
    if entry.startswith("."):
        continue
    if entry not in declared_targets:
        errors.append(f"Undeclared/orphan entry in Sources/: {entry}")

# Production code hygiene checks (excluding ReliabilityVerifier CLI tool)
hygiene_counts = {"try!": 0, "print(": 0, "todo_fixme": 0}
for target in declared_targets - {"ReliabilityVerifier"}:
    base = os.path.join(root, "Sources", target)
    for dp, _, fns in os.walk(base):
        for fn in fns:
            if not fn.endswith(".swift"):
                continue
            p = os.path.join(dp, fn)
            rel = os.path.relpath(p, root)
            for lineno, line in enumerate(open(p, encoding="utf-8", errors="ignore"), 1):
                stripped = line.strip()
                if not stripped.startswith("//"):
                    if re.search(r'\btry!', line):
                        hygiene_counts["try!"] += 1
                        errors.append(f"Hygiene violation (try!): {rel}:{lineno}")
                    if re.search(r'(?<![A-Za-z0-9_.])print\s*\(', line):
                        hygiene_counts["print("] += 1
                        errors.append(f"Hygiene violation (production print): {rel}:{lineno}")
                if re.search(r'//\s*(TODO|FIXME|HACK)\b', line):
                    hygiene_counts["todo_fixme"] += 1
                    errors.append(f"Hygiene violation (TODO/FIXME/HACK): {rel}:{lineno}")

# Verify required release & legal documentation exists
required_docs = [
    "LICENSE",
    "README.md",
    "SECURITY.md",
    "CONTRIBUTING.md",
    "CHANGELOG.md",
    "Docs/USER_GUIDE.md",
    "Docs/RELEASE_RUNBOOK.md",
    "Docs/PRIVACY_POLICY.md",
    "Docs/THIRD_PARTY_NOTICES.md",
]
for doc in required_docs:
    if not os.path.isfile(os.path.join(root, doc)):
        errors.append(f"Missing required release document: {doc}")

# Coupling & Shared-Resource Ratchet (non-invasive anti-regression guardrails for PasteArcApp)
coord_path = os.path.join(root, "Sources", "PasteArcApp", "Coordinator", "AppCoordinator.swift")
coord_lines = sum(1 for _ in open(coord_path, encoding="utf-8", errors="ignore"))
MAX_COORDINATOR_LINES = 890
if coord_lines > MAX_COORDINATOR_LINES:
    errors.append(
        f"Coupling ratchet: AppCoordinator.swift grew to {coord_lines} lines (ceiling: {MAX_COORDINATOR_LINES}). "
        "Extract new logic into Sources/AppCore instead."
    )

panel_path = os.path.join(root, "Sources", "PasteArcApp", "Features", "MainStage", "FloatingPanelController.swift")
panel_lines = sum(1 for _ in open(panel_path, encoding="utf-8", errors="ignore"))
MAX_FLOATING_PANEL_LINES = 320
if panel_lines > MAX_FLOATING_PANEL_LINES:
    errors.append(
        f"Coupling ratchet: FloatingPanelController.swift grew to {panel_lines} lines (ceiling: {MAX_FLOATING_PANEL_LINES}). "
        "Extract pure geometry into Sources/AppCore/StageGeometryCore.swift or SRP extensions instead."
    )

radial_path = os.path.join(root, "Sources", "PasteArcApp", "Features", "ShakeWheel", "RadialMorphPanelController.swift")
radial_lines = sum(1 for _ in open(radial_path, encoding="utf-8", errors="ignore"))
MAX_RADIAL_PANEL_LINES = 500
if radial_lines > MAX_RADIAL_PANEL_LINES:
    errors.append(
        f"Coupling ratchet: RadialMorphPanelController.swift grew to {radial_lines} lines (ceiling: {MAX_RADIAL_PANEL_LINES}). "
        "Extract new Shake Wheel logic into Sources/AppCore or SRP extensions instead."
    )

revolver_path = os.path.join(root, "Sources", "PasteArcApp", "Features", "Revolver", "InlineGhostPanelController.swift")
revolver_lines = sum(1 for _ in open(revolver_path, encoding="utf-8", errors="ignore"))
MAX_REVOLVER_PANEL_LINES = 425
if revolver_lines > MAX_REVOLVER_PANEL_LINES:
    errors.append(
        f"Coupling ratchet: InlineGhostPanelController.swift grew to {revolver_lines} lines (ceiling: {MAX_REVOLVER_PANEL_LINES}). "
        "Extract new Revolver logic into Sources/AppCore or SRP extensions instead."
    )

tap_count = 0
workspace_obs_count = 0
raw_pb_writes = 0
app_base = os.path.join(root, "Sources", "PasteArcApp")
for dp, _, fns in os.walk(app_base):
    for fn in fns:
        if not fn.endswith(".swift"):
            continue
        p = os.path.join(dp, fn)
        rel = os.path.relpath(p, root)
        txt = open(p, encoding="utf-8", errors="ignore").read()
        tap_count += len(re.findall(r'CGEvent\.tapCreate\s*\(', txt))
        workspace_obs_count += len(re.findall(r'NSWorkspace\.didActivateApplicationNotification', txt))
        for m in re.finditer(r'NSPasteboard\.general\.(setData|setString|clearContents|writeObjects|declareTypes)\s*\(', txt):
            raw_pb_writes += 1
            errors.append(f"Coupling ratchet: Direct NSPasteboard.general.{m.group(1)} in {rel} — route through PasteboardCoordinator.shared")

if tap_count > 2:
    errors.append(f"Coupling ratchet: {tap_count} CGEvent.tapCreate sites in PasteArcApp (ceiling: 2)")
if workspace_obs_count > 4:
    errors.append(f"Coupling ratchet: {workspace_obs_count} NSWorkspace.didActivateApplicationNotification observers in PasteArcApp (ceiling: 4)")

if errors:
    for e in errors:
        print("FAIL:", e, file=sys.stderr)
    sys.exit(1)
print("  Architecture boundaries: PASS (11 modules verified, 0 violations)")
print("  Production hygiene:      PASS (0 try!, 0 print, 0 TODO/FIXME/HACK)")
print(f"  Coupling ratchet:        PASS (AppCoordinator {coord_lines}/{MAX_COORDINATOR_LINES}, FloatingPanel {panel_lines}/{MAX_FLOATING_PANEL_LINES}, RadialMorph {radial_lines}/{MAX_RADIAL_PANEL_LINES}, Revolver {revolver_lines}/{MAX_REVOLVER_PANEL_LINES} lines; {tap_count}/2 CGEventTaps, {workspace_obs_count}/4 workspace observers, {raw_pb_writes} raw PB writes)")
print("  Release & legal docs:    PASS (6/6 required documents present)")
PY

echo "[2/4] Building Release Binaries (arm64, -DDIRECT_DISTRIBUTION)..."
source "${ROOT_DIR}/Scripts/resolve_sdk.sh"
swift build -c release --disable-sandbox --arch arm64 --disable-index-store \
    --scratch-path /tmp/pastearc-release-build \
    -Xswiftc -DDIRECT_DISTRIBUTION \
    --cache-path /tmp/pastearc-spm-cache \
    --config-path /tmp/pastearc-spm-config \
    --security-path /tmp/pastearc-spm-security

echo "[3/4] Running Reliability, Chaos & 10,000-Clip Stress Verifier..."
/tmp/pastearc-release-build/release/PasteArcReliabilityVerifier --stress

echo "[4/4] Running SwiftPM Unit Tests (when full Xcode XCTest is available)..."
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
if [[ "${DEV_DIR}" == *".app/Contents/Developer"* ]]; then
    swift test --disable-sandbox --scratch-path /tmp/pastearc-test-build \
        --cache-path /tmp/pastearc-spm-cache \
        --config-path /tmp/pastearc-spm-config \
        --security-path /tmp/pastearc-spm-security
else
    echo "  Skipped XCTest (CommandLineTools active at ${DEV_DIR}; full XCTest runs automatically on Xcode/CI runners)."
fi

echo "================================================================"
echo "ALL QUALITY GATES PASSED"
echo "================================================================"
