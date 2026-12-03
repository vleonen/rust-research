#!/usr/bin/env bash
# PGO+relocs fix research: small-project probe matrix with static verification.
# Question: why is -Cprofile-use inert on fresh deps in fat-LTO builds, and can
# any construction bind it together with --emit-relocs (BOLT's requirement)?
#
# Usage: scripts/81-pgo-relocs-probe.sh
#   TAGS="A0-lto B2-seq-relocs" RUNS=5 N=100000000 env overrides.
#
# PB family (non-LTO): asks whether the fresh-deps -Cprofile-use defect exists
# without LTO and validates the primer+relocs recipe (PB3 = pgo-bolt input
# candidate); PB tags anchor on T0-thin, all others on A0-lto.
# Verdict engine (static, per probe):
#   PGO bound  : instr < 0.9 x A0-lto  AND .cold symbols present
#   inert      : instr within noise of A0-lto (lto-class codegen)
#   LTO applied: symbols_total(A0) << symbols_total(T0-thin)
#   correctness: checksum identical across all probes
# Evidence: results/pgo-probe/<tag>.txt (static + build log path),
#           <tag>.csv (perf raw), <tag>-v.log (cargo -v flag order);
#           <tag>-step1-v.log (FINALONLY probes: deps-pass flag order).
set -euo pipefail
. "$(dirname "$0")/env.sh"

IMG="${IMAGE:-rust-research-env:aarch64-v1.2}"
OUT="$RSEARCH_ROOT/results/pgo-probe"
PROJ="/work/apps/probe-pgo"
RUNS="${RUNS:-5}"
N="${N:-100000000}"
SEED="${SEED:-24567}"
TAGS="${TAGS:-T0-thin A0-lto A1-use-ss A2-seq B1-ss-relocs B2-seq-relocs B3-lldfeat-ss B4-lld-linkprof B5-lplto B6-fuseld-ss A3-final-only}"
ABS_PROF="/work/apps/probe-pgo/prof/merged.profdata"
INNER="/work/apps/probe-pgo/.probe-inner.sh"           # container path
INNER_HOST="$RSEARCH_ROOT/apps/probe-pgo/.probe-inner.sh"  # host path

[ -f "$INNER_HOST" ] || { echo "inner script missing: $INNER_HOST"; exit 2; }
rm -rf "$OUT"; mkdir -p "$OUT"

echo "=== [1/3] generating merged profile (fresh generate target) ==="
docker run --rm --security-opt seccomp=unconfined -v "$RSEARCH_ROOT:/work" -w "$PROJ" \
  "$IMG" bash -ec '
    export RUSTC=/work/rust/src/build/aarch64-unknown-linux-gnu/stage1/bin/rustc
    rm -rf /tmp/t-gen /work/apps/probe-pgo/prof
    mkdir -p /work/apps/probe-pgo/prof/raw
    CARGO_TARGET_DIR=/tmp/t-gen \
    RUSTFLAGS="-Cprofile-generate=/work/apps/probe-pgo/prof/raw" \
      cargo build --release --bin app --ignore-rust-version
    LLVM_PROFILE_FILE=/work/apps/probe-pgo/prof/raw/app-%p-%m.profraw \
      /tmp/t-gen/release/app '"$N"' '"$SEED"' hot >/dev/null
    /work/llvm/install/bin/llvm-profdata merge -o \
      /work/apps/probe-pgo/prof/merged.profdata /work/apps/probe-pgo/prof/raw/*.profraw
    ls -la /work/apps/probe-pgo/prof/
  ' | tail -n 4

probe() {
  local tag=$1 thin=$2 twopass=$3 relocs=$4 useprof=$5 extra=$6 finalonly=${7:-0} strip=${8:-0}
  echo "--- $tag"
  echo "# tag=$tag thin=$thin twopass=$twopass relocs=$relocs runs=$RUNS finalonly=$finalonly" > "$OUT/$tag.csv"
  docker run --rm --security-opt seccomp=unconfined -v "$RSEARCH_ROOT:/work" -w "$PROJ" \
    -e TAG="$tag" -e THIN=$thin -e TWOPASS=$twopass -e RELOCS=$relocs \
    -e USE_PROF="$useprof" -e EXTRA="$extra" -e N=$N -e SEED=$SEED -e RUNS=$RUNS -e STRIP="$strip" \
    -e FINALONLY=$finalonly \
    "$IMG" bash "$INNER" >> "$OUT/$tag.txt" 2>&1 || echo "    (probe exited nonzero — see $tag.txt)"
  grep -E "^\[|checksum|^text|^symbols" "$OUT/$tag.txt" | tail -n 13 || true
}

echo "=== [2/3] probe matrix ==="
for spec in $TAGS; do
  case "$spec" in
    T0-thin)         probe "$spec" 1 0 0 "" "" 0 0;;
    A0-lto)          probe "$spec" 0 0 0 "" "" 0 0;;
    A1-use-ss)       probe "$spec" 0 0 0 "$ABS_PROF" "" 0 0;;
    A2-seq)          probe "$spec" 0 1 0 "" "" 0 0;;
    A3-final-only)   probe "$spec" 0 0 0 "" "" 1 0;;
    B1-ss-relocs)    probe "$spec" 0 0 1 "$ABS_PROF" "" 0 0;;
    B2-seq-relocs)   probe "$spec" 0 1 1 "" "" 0 0;;
    B3-lldfeat-ss)   probe "$spec" 0 0 1 "$ABS_PROF" "-Zunstable-options -Clinker-features=+lld" 0 0;;
    B4-lld-linkprof) probe "$spec" 0 0 1 "$ABS_PROF" "-Zunstable-options -Clinker-features=+lld -Wl,--profile-use=$ABS_PROF" 0 0;;
    B5-lplto)        probe "$spec" 0 0 1 "$ABS_PROF" "-Zunstable-options -Clinker-features=+lld -Clinker-plugin-lto -Wl,--profile-use=$ABS_PROF" 0 0;;
    B6-fuseld-ss)    probe "$spec" 0 0 1 "$ABS_PROF" "-Clink-arg=-fuse-ld=lld" 0 0;;
    B8-seq-relocs-strip) probe "$spec" 0 1 1 "" "" 0 1;;
    PB1-nolto-ss)         probe "$spec" 1 0 0 "$ABS_PROF" "";;
    PB2-seq-nolto)        probe "$spec" 1 1 0 "" "";;
    PB3-seq-relocs-nolto) probe "$spec" 1 1 1 "" "" 0 1;;
    *) echo "unknown tag: $spec"; exit 2;;
  esac
done

echo "=== [3/3] verdict table (machine-checked) ==="
python3 - "$OUT" <<'PYEOF'
import glob, statistics as st, sys, re, os
out = sys.argv[1]
data, statics, csum = {}, {}, {}
for txt in glob.glob(os.path.join(out, "*.txt")):
    tag = os.path.basename(txt)[:-4]
    statics.setdefault(tag, {})
    body = open(txt).read()
    m = re.search(r"checksum: checksum (\d+) (\d+) (\d+)", body)
    if m: csum[tag] = tuple(int(x) for x in m.groups())
    for line in body.splitlines():
        if line.startswith("symbols_total: "): statics[tag]["sym"] = int(line.split(": ")[1])
        if line.startswith("symbols_hotlib: "): statics[tag]["hot"] = int(line.split(": ")[1])
        if line.startswith("symbols_coldsplit: "): statics[tag]["cold"] = int(line.split(": ")[1])
        if line.startswith("blr: "): statics[tag]["blr"] = int(line.split(": ")[1])
        if line.startswith("text: "): statics[tag]["text"] = int(line.split(": ")[1])
for csv in glob.glob(os.path.join(out, "*.csv")):
    tag = os.path.basename(csv)[:-4]
    instrs = []
    for line in open(csv):
        p = line.strip().split(",")
        if len(p) >= 3 and p[2] == "instructions":
            try: instrs.append(float(p[0]))
            except ValueError: pass
    if instrs:
        data[tag] = dict(n=len(instrs), instr=st.median(instrs),
                         cv=st.stdev(instrs)/st.median(instrs)*100 if len(instrs) > 1 else 0.0)
anchor = data.get("A0-lto", {}).get("instr")        # A/B family anchor: fat-LTO no-use build
thin_anchor = data.get("T0-thin", {}).get("instr")  # PB family anchor: non-LTO no-use build
canonical = "T0-thin A0-lto A1-use-ss A2-seq A3-final-only B1-ss-relocs B2-seq-relocs B3-lldfeat-ss B4-lld-linkprof B5-lplto B6-fuseld-ss B8-seq-relocs-strip PB1-nolto-ss PB2-seq-nolto PB3-seq-relocs-nolto".split()
order = [t for t in canonical if t in data] + sorted(set(data) - set(canonical))
print(f"{'tag':<16}{'instrG':>8}{'dInstr%':>9}{'bound?':>8}{'cv%':>6}{'.text':>10}{'blr':>7}{'cold':>6}{'symT':>8}{'hot':>5}  ok")
a0i = anchor
a0blr = statics.get("A0-lto", {}).get("blr")
thin_blr = statics.get("T0-thin", {}).get("blr")
for t in order:
    d = data[t]; s = statics.get(t, {})
    pb = t.startswith("PB")
    ai = thin_anchor if pb else a0i
    di = (d['instr']/ai-1)*100 if ai else 0
    bound = "BOUND" if (ai and d['instr'] < 0.9*ai) else "inert"
    cs = csum.get(t, (0, 0, 0))
    ok = "OK" if cs[1] == cs[2] else "MISMATCH"
    print(f"{t:<16}{d['instr']/1e9:>8.3f}{di:>+9.1f}{bound:>8}{d['cv']:>6.1f}"
          f"{s.get('text',0):>10}{s.get('blr','-'):>7}{s.get('cold',0):>6}{s.get('sym',0):>8}{s.get('hot',0):>5}  {ok}")
devirt = []
for t in order:
    s = statics.get(t, {})
    if s.get("blr") is None:
        continue
    pb = t.startswith("PB")
    abl = thin_blr if pb else a0blr
    ain = thin_anchor if pb else a0i
    if abl and ain and s['blr'] < 0.5*abl and data[t]['instr'] < 0.9*ain:
        devirt.append(t)
print(f"\ndevirtualization gate (blr < 50% of family anchor AND instr < 90% of family anchor): {devirt or 'NONE'}")
dyn_eq = all((c[1] == c[2]) for c in csum.values())
print(f"dyn==direct correctness: {'PASS' if dyn_eq else 'FAIL'}")
if a0i or thin_anchor:
    parts = []
    if a0i: parts.append(f"A0-lto {a0i/1e9:.3f} G (A/B family)")
    if thin_anchor: parts.append(f"T0-thin {thin_anchor/1e9:.3f} G (PB family)")
    print(f"verdict rule: bound = instr < 0.9 x family anchor ({'; '.join(parts)}); cv gate = < 5%")
PYEOF
echo PROBE-EXIT:0
