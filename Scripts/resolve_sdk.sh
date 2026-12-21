#!/usr/bin/env bash
# Dynamically resolves a compatible macOS SDK when CommandLineTools' default SDK
# references SwiftUIMacros without bundling the macro plugin.
# Usage: source "${ROOT_DIR}/Scripts/resolve_sdk.sh"

pastearc_resolve_sdk() {
    # Respect an explicitly configured SDKROOT
    if [[ -n "${SDKROOT:-}" ]]; then
        return 0
    fi

    local dev_dir
    dev_dir="$(xcode-select -p 2>/dev/null || true)"
    # Full Xcode installations bundle SwiftUIMacros natively; no override needed
    if [[ "${dev_dir}" != "/Library/Developer/CommandLineTools" ]]; then
        return 0
    fi

    local probe_code='import SwiftUI
struct _PasteArcSDKProbe: View {
    @State private var ok = true
    var body: some View { EmptyView() }
}'

    local default_sdk
    default_sdk="$(xcrun --show-sdk-path 2>/dev/null || true)"
    if [[ -n "${default_sdk}" ]] && printf '%s\n' "${probe_code}" | swiftc -sdk "${default_sdk}" -typecheck - >/dev/null 2>&1; then
        return 0
    fi

    local sdk_dir="${dev_dir}/SDKs"
    if [[ ! -d "${sdk_dir}" ]]; then
        return 0
    fi

    local candidates
    candidates="$(find "${sdk_dir}" -maxdepth 1 -type d -name "MacOSX*.sdk" | sort -Vr)"
    local candidate
    while IFS= read -r candidate; do
        [[ -z "${candidate}" ]] && continue
        # Skip symlinks to avoid probing the same SDK twice
        [[ -L "${candidate}" ]] && continue
        [[ "${candidate}" == "${default_sdk}" ]] && continue
        if printf '%s\n' "${probe_code}" | swiftc -sdk "${candidate}" -typecheck - >/dev/null 2>&1; then
            export SDKROOT="${candidate}"
            echo "  [SDK] Default CLT SDK lacks SwiftUIMacros plugin; selected compatible SDK: $(basename "${candidate}")"
            return 0
        fi
    done <<< "${candidates}"
}

pastearc_resolve_sdk
