#!/usr/bin/env bash
# Build every app x variant, sequentially.
# Skip logic (unified build generation, 2026-12-04):
#   a cell skips only if its artifact exists AND passes the cheap
#   85-artifact-gate.sh re-check (static relocs / BOLT lineage + recorded
#   sha256; BOLT cells additionally require the recorded PARENT_SHA256 to
#   match the current parent artifact — stale-child protection).
#   Delete artifacts/<app>/<variant> to force a rebuild.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

VARIANTS=(baseline lto pgo pgo-bolt lto-pgo bolt lto-pgo-bolt)

for APP in $(cut -d: -f1 "$(dirname "$0")/apps.conf" | grep -v '^#'); do
  for V in "${VARIANTS[@]}"; do
    BIN_NAME=$(app_bin "$APP")
    if [ -x "$ARTIFACTS/$APP/$V/$BIN_NAME" ]; then
      if REASON=$("$(dirname "$0")/85-artifact-gate.sh" check "$APP" "$V" 2>&1); then
        echo "=== $APP/$V exists + 85-check PASS, skipping (delete artifacts/$APP/$V to rebuild)"
      else
        echo "=== $APP/$V exists but 85-check FAILED - rebuilding: $REASON"
        "$(dirname "$0")/build-variant.sh" "$APP" "$V"
      fi
    else
      echo "=== building $APP/$V"
      "$(dirname "$0")/build-variant.sh" "$APP" "$V"
    fi
  done
done

echo "=== artifact sizes ==="
find "$ARTIFACTS" -type f \( -name rg -o -name ruff -o -name tokei -o -name typst \) -exec du -h {} \; | sort
