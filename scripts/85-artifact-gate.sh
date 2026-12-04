#!/usr/bin/env bash
# 85-artifact-gate.sh — the ONLY code that lands an artifact into
# artifacts/<app>/<variant>/<bin>.
#
# usage: 85-artifact-gate.sh install <app> <variant> <candidate-path>
#        85-artifact-gate.sh check  <app> <variant>
#
# install: verifies the candidate, then ATOMICALLY renames it into the
#          artifact slot, then records ARTIFACT_SHA256 into
#          profiles/<app>/<variant>/build.info. A failed check means the
#          candidate does NOT land (loud nonzero exit).
# check:   the same static verification against the already-landed artifact
#          (cheap re-check for 40-build-all.sh). GATE_BIN/GATE_PARENT
#          overrides point it at nonstandard trees (fallback runbook).
#
# Checks:
#   non-BOLT artifacts: a static reloc section named EXACTLY `.rela.text`
#     must exist in `readelf -S` (not just any `.rela.*`).
#   BOLT outputs: reloc check skipped; instead
#     |.bolt.org.text| == parent `.text` size EXACTLY (readelf -S on both)
#     — the BOLT input lineage fingerprint.
#   linker provenance: profiles/<app>/<variant>/build.info must carry a
#     recorded LINKER_PROBE (candidates must come from build-variant.sh).
#   the binary must execute `--version` with exit 0.
#
# Exit codes: 0 pass; 1 check failed (candidate did not land); 2 usage;
#             3 environment/contract broken.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/scenarios.sh"
. "$SCRIPT_DIR/gate-lib.sh"

MODE="${1:?usage: 85-artifact-gate.sh install|check <app> <variant> [candidate-path]}"
APP="${2:?app}"
VARIANT="${3:?variant}"
case "$MODE" in
  install) CAND="${4:?install needs a candidate path}" ;;
  check)   CAND="${GATE_BIN:-$ARTIFACTS/$APP/$VARIANT/$(app_bin "$APP")}" ;;
  *) echo "usage: 85-artifact-gate.sh install|check <app> <variant> [candidate-path]" >&2; exit 2 ;;
esac

BIN=$(app_bin "$APP")
BUILD_INFO="$PROFILES/$APP/$VARIANT/build.info"

# overrides must survive the gate's cd into scenario cwds -> absolutize
case "${GATE_BIN:-}" in "") ;; *) GATE_BIN=$(readlink -f -- "$GATE_BIN") ;; esac
case "${GATE_PARENT:-}" in "") ;; *) GATE_PARENT=$(readlink -f -- "$GATE_PARENT") ;; esac

# BOLT-ness is a property of the three BOLT cell names; `check` mode accepts
# non-registry names (archived-tree studies) and classifies them non-BOLT.
if PARENT_V=$(gate_parent_variant "$VARIANT"); then
  IS_BOLT=1
else
  IS_BOLT=0
  PARENT_V=""
fi

gate85_fail() { # <reason...>
  echo "85-FAIL [$APP/$VARIANT] $*" >&2
  exit 1
}

# 1. the candidate must be a real file
[ -f "$CAND" ] || gate85_fail "candidate not found: $CAND"

# 2. it must execute
if ! "$CAND" --version >/dev/null 2>&1; then
  gate85_fail "candidate does not execute (--version nonzero): $CAND"
fi

# 3. section checks
if [ "$IS_BOLT" = 1 ]; then
  # BOLT lineage fingerprint: the output preserves the input's .text
  # size-exactly as .bolt.org.text. Parent = the mapped parent cell's
  # artifact (GATE_PARENT overrides for archived-tree studies).
  PARENT_BIN="${GATE_PARENT:-$ARTIFACTS/$APP/$PARENT_V/$BIN}"
  [ -f "$PARENT_BIN" ] || gate85_fail "parent artifact not found: $PARENT_BIN (parent cell: $PARENT_V)"
  BORG=$(gate_elf_section_size "$CAND" .bolt.org.text)
  PTEXT=$(gate_elf_section_size "$PARENT_BIN" .text)
  [ -n "$BORG" ] || gate85_fail "candidate has no .bolt.org.text section - not a BOLT output: $CAND"
  [ -n "$PTEXT" ] || gate85_fail "parent has no .text section: $PARENT_BIN"
  if [ "$BORG" != "$PTEXT" ]; then
    gate85_fail "BOLT lineage mismatch: |.bolt.org.text|=$BORG != parent $PARENT_V |.text|=$PTEXT (parent file: $PARENT_BIN; provenance drift - candidate was not built from this parent)"
  fi
else
  # Static relocs: the artifact must carry --emit-relocs output, and the
  # section must be named exactly .rela.text (any .rela.* is not enough).
  if [ -z "$(readelf -SW "$CAND" 2>/dev/null | awk '$2==".rela.text"')" ]; then
    gate85_fail "no .rela.text section in readelf -S (artifact must link with --emit-relocs): $CAND"
  fi
fi

# 4. linker provenance: the candidate's cell must have a build.info with a
# recorded probe (written by build-variant.sh before it calls this gate).
if [ ! -f "$BUILD_INFO" ]; then
  gate85_fail "no build.info at $BUILD_INFO - candidates must come from build-variant.sh (unified build generation contract)"
fi
PROBE=$(gate_stamp_field "$BUILD_INFO" LINKER_PROBE)
[ -n "$PROBE" ] || gate85_fail "build.info has no LINKER_PROBE recorded: $BUILD_INFO"

# 5. (check mode only) the landed artifact's sha256 must match the recorded
# ARTIFACT_SHA256, and BOLT cells must not be stale children (recorded
# PARENT_SHA256 must equal the parent artifact's current sha256).
if [ "$MODE" = check ]; then
  RECORDED=$(gate_stamp_field "$BUILD_INFO" ARTIFACT_SHA256)
  CURRENT=$(gate_sha "$CAND")
  [ -n "$RECORDED" ] || gate85_fail "build.info has no ARTIFACT_SHA256 recorded (artifact never landed through this gate): $BUILD_INFO"
  [ "$RECORDED" = "$CURRENT" ] || gate85_fail "ARTIFACT_SHA256 mismatch: build.info=$RECORDED current=$CURRENT (artifact changed after landing)"
  if [ "$IS_BOLT" = 1 ] && [ -z "${GATE_PARENT:-}" ]; then
    PSHA=$(gate_stamp_field "$BUILD_INFO" PARENT_SHA256)
    PARENT_BIN="$ARTIFACTS/$APP/$PARENT_V/$BIN"
    if [ -f "$PARENT_BIN" ]; then
      [ -n "$PSHA" ] || gate85_fail "build.info has no PARENT_SHA256 recorded: $BUILD_INFO"
      [ "$PSHA" = "$(gate_sha "$PARENT_BIN")" ] || gate85_fail "stale BOLT child: recorded PARENT_SHA256=$PSHA but parent artifact sha256=$(gate_sha "$PARENT_BIN") (parent was rebuilt after this BOLT cell)"
    fi
  fi
fi

# 6. land it
if [ "$MODE" = install ]; then
  DEST_DIR="$ARTIFACTS/$APP/$VARIANT"
  mkdir -p "$DEST_DIR"
  DEST="$DEST_DIR/$BIN"
  # same-filesystem atomic rename (candidate is written next to the slot by
  # build-variant.sh, or in apps/<app>/target for cargo builds on the same fs)
  mv -f "$CAND" "$DEST"
  # record the landed sha256 in build.info (write or update)
  SHA=$(gate_sha "$DEST")
  if grep -q '^ARTIFACT_SHA256=' "$BUILD_INFO"; then
    sed -i "s/^ARTIFACT_SHA256=.*/ARTIFACT_SHA256=$SHA/" "$BUILD_INFO"
  else
    echo "ARTIFACT_SHA256=$SHA" >> "$BUILD_INFO"
  fi
  echo "85-PASS [$APP/$VARIANT] landed: $DEST (sha256=$SHA)"
else
  echo "85-CHECK-PASS [$APP/$VARIANT]: $CAND (sha256=$(gate_sha "$CAND"))"
fi
