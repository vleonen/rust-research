#!/usr/bin/env bash
# Build one app in one optimization variant.
#   usage: build-variant.sh <app> <variant>
#   variants: baseline | lto | pgo | pgo-bolt | lto-pgo | bolt | lto-pgo-bolt
#   DRY_RUN=1 prints the exact cargo env + RUSTFLAGS + commands and executes
#   nothing (state writes skipped).
#
# Unified build generation (2026-12-04):
#   EVERY artifact links with the research toolchain's own ld.lld and
#   --emit-relocs and stays unstripped (ARTIFACT_LINK_FLAGS; STRIP=none only
#   on baseline/lto — D10, 2026-12-04) and lands ONLY through
#   85-artifact-gate.sh. PGO binding is gated, not forced:
#   86-binding-gate.sh stamps binding.pass. BOLT cells are layout passes over
#   their parent's gated artifact (no cargo invocation, no -src intermediates)
#   and are stamped by 87-bolt-parity-gate.sh.
#   The old primer generate->use recipe is REMOVED here; the documented
#   recovery runbook is `git show 518f871:scripts/build-variant.sh`
#   (lines 93-189).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/env.sh"
. "$SCRIPT_DIR/scenarios.sh"
. "$SCRIPT_DIR/gate-lib.sh"

APP="${1:?app}"; VARIANT="${2:?variant}"
case "$VARIANT" in
  baseline|lto|pgo|pgo-bolt|lto-pgo|bolt|lto-pgo-bolt) ;;
  *) echo "unknown variant $VARIANT" >&2; exit 2;;
esac

# the plain aarch64/x86 rustc (research toolchain); used for ALL app variants
RUSTC_BIN="$RUST_SRC/build/$RSEARCH_TARGET_TRIPLE/stage1/bin/rustc"
BIN=$(app_bin "$APP")
WS="$APPS/$APP"
OUT="$ARTIFACTS/$APP/$VARIANT"
P="$PROFILES/$APP"
BUILD_INFO="$P/$VARIANT/build.info"
DRY="${DRY_RUN:-}"
dry() { [ -n "$DRY" ]; }

# Universal artifact link flags (2026-12-04): -B pins the linker to OUR
# ld.lld (LLVM 21.1.8) and --emit-relocs rides EVERY artifact (BOLT input
# requirement). cbuild adds CARGO_PROFILE_RELEASE_STRIP=none for baseline/lto
# artifact passes only (D10: on pgo use passes cargo's default symtab is a
# binding precondition — bz-vl U8b probe evidence). Binary sizes are
# therefore not comparable with the archived
# pre-unified tree (artifacts-pre-llc-2026-12-04/).
ARTIFACT_LINK_FLAGS="-Clink-arg=-B$LLVM_BIN -Clink-arg=-fuse-ld=lld -Clink-arg=-Wl,--emit-relocs"
case "$LLVM_BIN" in
  *[[:space:]]*)
    echo "ABORT: LLVM_BIN contains whitespace: \"$LLVM_BIN\" (-B would split into two args)" >&2
    exit 3;;
esac

# typst's historical bare lld flag for INSTRUMENTED passes only — preserved
# byte-for-byte from the pre-unified era (no -B pin, no relocs on generate
# passes). Artifact passes carry the linker pin via ARTIFACT_LINK_FLAGS.
LINKER_FLAGS=""
[ "$APP" = "typst" ] && LINKER_FLAGS=" -Clink-arg=-fuse-ld=lld"

# One-time linker provenance probe; recorded into build.info per cell.
if dry; then
  echo "DRY: linker probe (not executed): cc -B$LLVM_BIN -fuse-ld=lld -Wl,--version"
  LINKER_PROBE_LINE="(dry-run: cc -B$LLVM_BIN -fuse-ld=lld -Wl,--version)"
else
  # the gcc driver prints its own banner first; the linker's version line
  # starts with "LLD"
  LINKER_PROBE_LINE="$(cc -B"$LLVM_BIN" -fuse-ld=lld -Wl,--version 2>&1 | grep '^LLD' | head -n 1 || true)"
  case "$LINKER_PROBE_LINE" in
    LLD*) echo "--- [$APP/$VARIANT] linker probe: $LINKER_PROBE_LINE";;
    *) echo "ABORT: [$APP/$VARIANT] linker probe did not report LLD via -B$LLVM_BIN (got: \"${LINKER_PROBE_LINE:-<empty>}\") - refusing to build" >&2
       exit 3;;
  esac
fi

write_build_info() { # <kind> <cargo-env> <rustflags> [extra KEY=VALUE...]
  if dry; then
    echo "DRY: would write $BUILD_INFO (CELL_KIND=$1 CARGO_ENV=$2 RUSTFLAGS=$3 ${*:4})"
    return 0
  fi
  mkdir -p "$P/$VARIANT"
  {
    echo "CELL_KIND=$1"
    echo "CARGO_ENV=$2"
    echo "RUSTFLAGS=$3"
    echo "RUSTC_VERSION=$("$RUSTC_BIN" --version)"
    echo "LINKER_PROBE=$LINKER_PROBE_LINE"
    shift 3
    local kv
    for kv in "$@"; do echo "$kv"; done
    echo "ARTIFACT_SHA256="
  } > "$BUILD_INFO"
}

cbuild() { # $1 = kind: instrumented | artifact ; $2 = pass RUSTFLAGS
           # cargo env vars may be set as prefix assignments by the caller
  local KIND="$1" FLAGS="${2:-}"
  local STRIP_ENV="" FINAL_FLAGS=""
  case "$KIND" in
    instrumented) FINAL_FLAGS="$FLAGS$LINKER_FLAGS" ;;
    artifact)     FINAL_FLAGS="${FLAGS:+$FLAGS }$ARTIFACT_LINK_FLAGS"
                  # D10 amendment (2026-12-04, bz-vl): STRIP=none is
                  # conditional by variant. U8b probe evidence: STRIP=none on
                  # the pgo use pass breaks binding (control inert 1.0735,
                  # P1/P2 inert 1.072-1.074 with either link flag; P3 without
                  # STRIP binds 0.846 with relocs+lld kept). cargo defaults
                  # keep symtab and no app manifest strips; BOLT-readiness is
                  # carried by --emit-relocs. baseline/lto KEEP the override;
                  # instrumented passes are unchanged (STRIP_ENV stays empty).
                  case "$VARIANT" in
                    baseline|lto) STRIP_ENV="CARGO_PROFILE_RELEASE_STRIP=none" ;;
                    *)            STRIP_ENV="" ;;
                  esac ;;
    *) echo "ABORT: [$APP/$VARIANT] cbuild kind must be instrumented|artifact (got: $KIND)" >&2; exit 3;;
  esac
  # Rule 1, machine-checked: a generate flag NEVER rides with --emit-relocs
  # and NEVER under the artifact kind (hard abort, not a silent skip).
  if printf '%s' "$FLAGS" | grep -q -- '-Cprofile-generate='; then
    case "$KIND" in
      artifact) echo "ABORT: [$APP/$VARIANT] -Cprofile-generate under artifact kind" >&2; exit 3;;
    esac
    case "$FLAGS" in
      *--emit-relocs*) echo "ABORT: [$APP/$VARIANT] -Cprofile-generate together with --emit-relocs" >&2; exit 3;;
    esac
  fi
  # caller-supplied cargo env, printed verbatim for the DRY_RUN differential
  local ENVSTR="" v names
  names=$(compgen -A variable | grep '^CARGO_PROFILE_' | sort || true)
  for v in $names; do ENVSTR="$ENVSTR $v=${!v}"; done
  echo "--- [$APP/$VARIANT] cargo build --release (kind=$KIND${STRIP_ENV:+ $STRIP_ENV} rustflags: ${FLAGS:-none})"
  if dry; then
    echo "DRY: env$ENVSTR ${STRIP_ENV:+$STRIP_ENV }RUSTC=$RUSTC_BIN RUSTFLAGS='$FINAL_FLAGS' cargo build --release --bin $BIN --ignore-rust-version (log: logs/cargo-$APP-$VARIANT.log)"
    return 0
  fi
  # full output to a per-cell log: cbuild must never swallow cargo errors
  # (the | tail -n 3 form hid a fatal link error for two matrix runs)
  # NB: the cargo env vars go through env(1). A bare unquoted $STRIP_ENV in
  # command position expands AFTER bash's assignment-prefix scan, so the
  # string would become the command word ("command not found").
  mkdir -p "$RSEARCH_ROOT/logs"
  if ! env RUSTC="$RUSTC_BIN" RUSTFLAGS="$FINAL_FLAGS" $STRIP_ENV \
      cargo build --release --bin "$BIN" --ignore-rust-version \
      > "$RSEARCH_ROOT/logs/cargo-$APP-$VARIANT.log" 2>&1; then
    echo "--- [$APP/$VARIANT] cargo build FAILED - last 40 lines of logs/cargo-$APP-$VARIANT.log:" >&2
    tail -n 40 "$RSEARCH_ROOT/logs/cargo-$APP-$VARIANT.log" >&2
    return 1
  fi
  tail -n 3 "$RSEARCH_ROOT/logs/cargo-$APP-$VARIANT.log"
  # Instrumented (-Cprofile-generate) builds must NOT reach the artifact dir:
  # a crash after this point would otherwise leave an instrumented binary that
  # 40-build-all.sh skips and 50-bench.sh measures as if it were the real
  # build (the Dec-2026 ruff incident on opi6; see results/arm64-incidents.md).
  case "${FLAGS}" in
    *-Cprofile-generate=*) echo "--- [$APP/$VARIANT] instrumented build - no artifact copy"; return 0;;
  esac
  # artifact kind lands via the 85 gate (the ONLY code that lands an artifact)
  "$SCRIPT_DIR/85-artifact-gate.sh" install "$APP" "$VARIANT" "target/release/$BIN"
}

if dry; then :; else mkdir -p "$OUT"; fi
cd "$WS"

case "$VARIANT" in
  baseline)
    write_build_info cargo "CARGO_PROFILE_RELEASE_STRIP=none" "$ARTIFACT_LINK_FLAGS"
    cbuild artifact ""
    ;;
  lto)
    write_build_info cargo \
      "CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 CARGO_PROFILE_RELEASE_STRIP=none" \
      "$ARTIFACT_LINK_FLAGS"
    CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
      cbuild artifact ""
    ;;
  pgo|lto-pgo)
    if ! dry; then mkdir -p "$P/raw"; rm -f "$P/raw"/*.profraw; fi

    echo "--- [$APP/$VARIANT] instrumented build"
    if [ "$VARIANT" = lto-pgo ]; then
      CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
        cbuild instrumented "-Cprofile-generate=$P/raw"
    else
      cbuild instrumented "-Cprofile-generate=$P/raw"
    fi

    echo "--- [$APP/$VARIANT] training"
    if dry; then
      echo "DRY: env LLVM_PROFILE_FILE=$P/raw/%p-%m.profraw $SCRIPT_DIR/train.sh $APP   (5 reps, train.sh default)"
    else
      env LLVM_PROFILE_FILE="$P/raw/%p-%m.profraw" "$SCRIPT_DIR/train.sh" "$APP"
    fi

    if dry; then
      echo "DRY: $LLVM_BIN/llvm-profdata merge -o $P/app.profdata $P/raw/*.profraw"
    else
      echo "--- [$APP/$VARIANT] merging profraw"
      "$LLVM_BIN/llvm-profdata" merge -o "$P/app.profdata" "$P/raw"/*.profraw
    fi

    echo "--- [$APP/$VARIANT] profile-use build"
    if [ "$VARIANT" = lto-pgo ]; then
      write_build_info cargo \
        "CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1" \
        "-Cprofile-use=$P/app.profdata $ARTIFACT_LINK_FLAGS"
      CARGO_PROFILE_RELEASE_LTO=fat CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
        cbuild artifact "-Cprofile-use=$P/app.profdata"
    else
      write_build_info cargo "" \
        "-Cprofile-use=$P/app.profdata $ARTIFACT_LINK_FLAGS"
      cbuild artifact "-Cprofile-use=$P/app.profdata"
    fi
    ;;
  bolt|pgo-bolt|lto-pgo-bolt)
    # No cargo here: the BOLT cell is a layout pass over its parent's gated
    # artifact (bolt<-baseline, pgo-bolt<-pgo, lto-pgo-bolt<-lto-pgo).
    PARENT_V=$(gate_parent_variant "$VARIANT")
    PARENT_ART="$ARTIFACTS/$APP/$PARENT_V/$BIN"
    if [ ! -x "$PARENT_ART" ]; then
      echo "ABORT: [$APP/$VARIANT] parent artifact missing: $PARENT_ART" >&2
      echo "  the BOLT cell is a layout pass over its parent; build it first:" >&2
      echo "  scripts/build-variant.sh $APP $PARENT_V" >&2
      exit 3
    fi
    echo "--- [$APP/$VARIANT] parent: $PARENT_ART (cell $PARENT_V)"
    # re-run the 85 gate on the parent before instrumenting it
    if dry; then
      echo "DRY: $SCRIPT_DIR/85-artifact-gate.sh check $APP $PARENT_V"
    else
      "$SCRIPT_DIR/85-artifact-gate.sh" check "$APP" "$PARENT_V"
    fi
    # pgo/lto-pgo parents additionally require a fresh binding.pass
    case "$PARENT_V" in
      pgo|lto-pgo)
        STAMP="$P/$PARENT_V/binding.pass"
        if dry; then
          echo "DRY: require $STAMP with recorded sha256 == parent artifact sha256"
        else
          if [ ! -f "$STAMP" ]; then
            echo "ABORT: [$APP/$VARIANT] parent cell $PARENT_V has no binding.pass ($STAMP) - run scripts/86-binding-gate.sh $APP $PARENT_V first" >&2
            exit 3
          fi
          RECORDED=$(gate_stamp_field "$STAMP" ARTIFACT_SHA256)
          CURRENT=$(gate_sha "$PARENT_ART")
          if [ "$RECORDED" != "$CURRENT" ]; then
            echo "ABORT: [$APP/$VARIANT] binding.pass sha mismatch: recorded=$RECORDED parent-sha=$CURRENT - re-run scripts/86-binding-gate.sh $APP $PARENT_V" >&2
            exit 3
          fi
        fi
        ;;
    esac
    if dry; then PSHA256="(dry)"; else PSHA256=$(gate_sha "$PARENT_ART"); fi
    write_build_info bolt "" "" \
      "PARENT_VARIANT=$PARENT_V" \
      "PARENT_SHA256=$PSHA256" \
      "INPUT=$PARENT_ART" \
      "BOLT_FLAGS=--reorder-blocks=ext-tsp --reorder-functions=hfsort+ --split-functions=3"

    PVDIR="$P/$VARIANT"
    INST="$PVDIR/$BIN.boltinst"
    CAND="$OUT/.candidate-$BIN"
    if dry; then
      echo "DRY: mkdir -p $PVDIR && rm -f $PVDIR/*.fdata $PVDIR/merged.fdata"
      echo "DRY: $LLVM_BIN/llvm-bolt $PARENT_ART -o $INST --instrument --instrumentation-file $PVDIR/train --instrumentation-file-append-pid"
      echo "DRY: $SCRIPT_DIR/train.sh $APP $INST 10"
      echo "DRY: $LLVM_BIN/merge-fdata $PVDIR/train*.fdata > $PVDIR/merged.fdata && rm -f $INST"
      echo "DRY: $LLVM_BIN/llvm-bolt $PARENT_ART -o $CAND --data $PVDIR/merged.fdata --reorder-blocks=ext-tsp --reorder-functions=hfsort+ --split-functions=3"
      echo "DRY: $SCRIPT_DIR/85-artifact-gate.sh install $APP $VARIANT $CAND"
    else
      mkdir -p "$PVDIR"
      rm -f "$PVDIR"/*.fdata "$PVDIR/merged.fdata"

      echo "--- [$APP/$VARIANT] bolt instrument"
      "$LLVM_BIN/llvm-bolt" "$PARENT_ART" -o "$INST" \
        --instrument --instrumentation-file "$PVDIR/train" \
        --instrumentation-file-append-pid 2>&1 | tail -n 3

      echo "--- [$APP/$VARIANT] training (instrumented)"
      "$SCRIPT_DIR/train.sh" "$APP" "$INST" 10

      echo "--- [$APP/$VARIANT] merging fdata"
      "$LLVM_BIN/merge-fdata" "$PVDIR"/train*.fdata > "$PVDIR/merged.fdata"
      rm -f "$INST"

      echo "--- [$APP/$VARIANT] bolt optimize"
      "$LLVM_BIN/llvm-bolt" "$PARENT_ART" -o "$CAND" \
        --data "$PVDIR/merged.fdata" \
        --reorder-blocks=ext-tsp \
        --reorder-functions=hfsort+ \
        --split-functions=3 2>&1 | tail -n 5

      "$SCRIPT_DIR/85-artifact-gate.sh" install "$APP" "$VARIANT" "$CAND"
    fi
    ;;
esac

if dry; then
  echo "DRY: [$APP/$VARIANT] would land at $OUT/$BIN (verified by 85-artifact-gate.sh)"
else
  echo "--- [$APP/$VARIANT] done: $OUT/$BIN ($(du -h "$OUT/$BIN" | cut -f1))"
fi
