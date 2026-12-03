#!/usr/bin/env bash
# Build every app x variant, sequentially.
set -euo pipefail
. "$(dirname "$0")/env.sh"
. "$(dirname "$0")/scenarios.sh"

VARIANTS=(baseline lto pgo pgo-bolt lto-pgo bolt lto-pgo-bolt)

for APP in $(cut -d: -f1 "$(dirname "$0")/apps.conf" | grep -v '^#'); do
  for V in "${VARIANTS[@]}"; do
    if [ -x "$ARTIFACTS/$APP/$V/$(app_bin "$APP")" ]; then
      echo "=== $APP/$V exists, skipping (delete artifacts/$APP/$V to rebuild)"
    else
      echo "=== building $APP/$V"
      "$(dirname "$0")/build-variant.sh" "$APP" "$V"
    fi
  done
done

echo "=== artifact sizes ==="
find "$ARTIFACTS" -type f \( -name rg -o -name ruff -o -name tokei -o -name typst \) -exec du -h {} \; | sort
