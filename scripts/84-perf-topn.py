#!/usr/bin/env python3
"""84-perf-topn.py -- normalize and compare `perf report --stdio --no-children -n` hotspot text.

Input format (as produced by scripts/82-perf-record.sh, PLIMIT=0.5):
    # Samples: 477K of event 'cycles'
    # Event count (approx.): 47727500000
    # Overhead       Samples  Command  Shared Object  Symbol
        42.58%        203233  tokei    tokei          [.] _RNv...27perform_multi_line_analysis
        1.97%          9419  tokei    [unknown]      [k] 0xffffae20f94834e0

Normalization rules (all mandatory):
  R1  strip a trailing `+0x...` symbol offset.
  R2  fold `.cold`, `.cold.N` and `.llvm.N` suffixes into the parent symbol
      (applied to the raw name before demangling -- the demangler rejects
      suffixed raw names, so folding must come first).
  R3  demangle Rust symbols (legacy `_ZN...` and v0 `_R...`; built-in minimal
      demangler, no external tool needed -- deterministic across hosts), then
      strip symbol hashes (`::h<hex>`, legacy `17h<hash>` segments) and crate /
      impl / namespace disambiguator tokens (e.g. `Cs6YDVrnr93K7_`), which the
      demangler drops during parse.  Impl-path brackets are reconstruction
      noise and are stripped (`<T>::m` -> `T::m`; `<T as Trait>::m` is kept).
      Monomorphization tails are cut (`f::<A, B>` -> `f`) so the same function
      from different builds matches; generic noise inside kept brackets is
      deterministic anyway -- the cross-variant join keys on the final string.
  R4  explicit buckets, never silently dropped: kernel (all `[k]` rows),
      unknown (`[unknown]`/other bracket dso, non-k), vdso (`[vdso]`/`[vvar*]`
      or `[v]` marker), plt (`...@plt`), other-binary (address symbols and
      other undemanglable rows, e.g. libc offsets), and `unshown` (rows hidden
      by perf `--percent-limit`, recovered from the header total).
      Precedence: kernel > plt > vdso > unknown > other-binary > named.
  R5  merge in-binary copies of one normalized name; the per-copy secondary
      table is kept and emitted (TSV `copies` column: ';'-joined
      "share@raw-symbol"; stdout: indented copy lines under the merged row).
  R6  cross-variant matching on the normalized name; unmatched rows with share
      >= 0.1% in the variant where they appear are listed under `unmatched`.
  R7  fail loudly (exit 2, file and line named) on unparsable data rows, and
      when the per-variant share sum falls outside 100+/-0.5%.

Share semantics (important): perf report was run with --percent-limit, so the
displayed rows legitimately sum BELOW 100% (e.g. 79.29%).  Shares are the
printed overhead values (not renormalized).  The R7 sum check therefore
validates  shown + unshown  against 100+/-0.5, where `unshown` is derived from
the row sample counts and an estimated true total T_est = max(row samples) /
(max row overhead) (K/M-rounded `# Samples:` is too coarse for a denominator).
Additional loud checks: per-row |overhead - 100*samples/T_est| <= 0.06 pt, and
|shown sum - 100*sum(samples)/T_est| <= 0.5 pt.  Binomial 2-sigma errors use
p = samples / T_est.

Subcommands:
  topn FILES...   exactly two files (A vs B).  Per-variant top-N table
                  (--topn, default 20), buckets, cross-variant matched table
                  (share_A, share_B, delta, 2sigma per share and combined),
                  unmatched list.  --instr-gb GB_A GB_B adds per-function
                  delta-instructions columns (G/run, 2sigma propagated from
                  the share errors).  --tsv PATH writes the top-50 TSV.
  zones FILES...  exactly two files.  Rollup by zone: buckets, the main
                  binary's own crate, recognized dependency crates, named rows
                  of other dsos (dso:<name>), other-deps, unshown.

TSV columns (one header comment block is written into the file):
  variant, rank, kind, name, share_pct, samples, copies
  rank    1-based position in the variant's top-50 (sorted by share desc)
  kind    "named" or "bucket:<name>"
  name    normalized name (R1-R3) or bucket label
  copies  R5 secondary table: ';'-joined "share@raw-symbol" per in-binary
          copy of the merged name; empty when the row is a single symbol.

Variant naming: derived from the filename stem (strips `-ev<EVENT>` tags, then
matches the longest known variant suffix: baseline/lto/pgo/bolt/pgo-bolt/
pgo-bolt-src/lto-pgo/lto-pgo-bolt); falls back to the whole stem.  `--variant
NAME[,NAME]` overrides positionally.  `-` reads stdin (name `<stdin>`).

Exit codes: 0 ok, 2 data error (R7) or usage error.
"""

import argparse
import math
import os
import re
import sys
from collections import OrderedDict

PROG = "84-perf-topn.py"

BUCKETS = ("kernel", "unknown", "vdso", "plt", "other-binary", "unshown")
KNOWN_VARIANTS = ("lto-pgo-bolt", "pgo-bolt-src", "pgo-bolt", "lto-pgo",
                  "baseline", "lto", "pgo", "bolt")
MULT = {"K": 1e3, "M": 1e6, "G": 1e9, "k": 1e3, "m": 1e6, "g": 1e9}

ADDR_RE = re.compile(r"^(?:0[xX][0-9a-fA-F]+|\[0x[0-9a-fA-F]+\])$")
ROW_RE = re.compile(r"^\s*(\d+(?:\.\d+)?)%\s+(\d+)\s+(\S+)\s+(\S+)\s+(.+?)\s*$")
MARKER_RE = re.compile(r"^\[(.)\]\s*(.*)$")
SAMPLES_RE = re.compile(r"^#\s*Samples:\s*([0-9.]+)\s*([KMGkmg]?)\s*(?:of event\s*'([^']*)')?")
EVENTCOUNT_RE = re.compile(r"^#\s*Event count \(approx\.\):\s*(\d+)")

DRIFT_TOL_PT = 0.06      # per-row |overhead - 100*samples/T_est| tolerance
SUM_TOL_PT = 0.5         # R7: shown+unshown must land within 100+/-0.5
COV_TOL_PT = 0.5         # shown sum vs sample-derived coverage
UNMATCHED_MIN_PT = 0.1   # R6 threshold
DEFAULT_TOPN = 20
TSV_TOPN = 50

ZONE_DEP_PREFIXES = ("parking_lot", "crossbeam", "aho_corasick", "regex",
                     "token_store", "memchr")


class DataError(Exception):
    """R7: loud, named failure.  Caught in main -> exit 2."""
    def __init__(self, filename, lineno, msg):
        super().__init__(msg)
        self.filename = filename
        self.lineno = lineno
        self.msg = msg

    def render(self):
        where = "%s:%d" % (self.filename, self.lineno) if self.lineno else "%s" % self.filename
        return "%s: ERROR: %s: %s" % (PROG, where, self.msg)


# --------------------------------------------------------------------------
# Rust demangling: minimal built-in v0 + legacy.  Semantics follow
# rust-lang/rustc-demangle (src/v0.rs) and the rustc mangler
# (rustc_codegen_ssa/rustc_symbol_mangling print_impl_path / path_append_ns).
# Any parse failure raises DemangleError and the caller keeps the raw symbol
# (deterministic fallback, documented in the module docstring).
# --------------------------------------------------------------------------

class DemangleError(Exception):
    pass


# rustc base62: digits '0'-'9', then 'a'-'z', then 'A'-'Z'.
_B62 = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
_B62_VAL = {c: v for v, c in enumerate(_B62)}


def _int62(s, i):
    """rustc integer_62: bare '_' -> 0, else base62 digits terminated by '_',
    value = digits + 1.  Returns (value, next_index)."""
    j = i
    if j < len(s) and s[j] == "_":
        return 0, j + 1
    x = 0
    while j < len(s) and s[j] in _B62_VAL:
        x = x * 62 + _B62_VAL[s[j]]
        j += 1
    if j >= len(s) or s[j] != "_":
        raise DemangleError("unterminated base-62 integer")
    return x + 1, j + 1


def _disamb(s, i):
    """Optional disambiguator `s<base62>_` -> '_' encodes 1, `s0_` encodes 2,
    absent encodes 0 (rustc opt_integer_62).  Returns (value, next_index)."""
    if i < len(s) and s[i] == "s":
        try:
            return _int62(s, i + 1)
        except DemangleError:
            return 0, i
    return 0, i


def _ident(s, i):
    """Identifier: <decimal-len> [_] <name> (the '_' separator is present when
    the name starts with a digit or underscore).  A leading '0' length means
    the empty identifier and consumes no separator digits beyond the 0."""
    if i < len(s) and s[i] == "u":
        raise DemangleError("punycode identifiers not supported")
    if i >= len(s) or not s[i].isdigit():
        raise DemangleError("identifier expected")
    first = int(s[i])
    i += 1
    if first == 0:
        return "", i
    n = first
    j = i
    while j < len(s) and s[j].isdigit():
        n = n * 10 + int(s[j])
        j += 1
    if j < len(s) and s[j] == "_":
        j += 1
    if j + n > len(s):
        raise DemangleError("truncated identifier")
    return s[j:j + n], j + n


_MAX_DEPTH = 100

_BASIC_TY = {"b": "bool", "c": "char", "e": "str", "u": "()", "a": "i8",
             "s": "i16", "l": "i32", "x": "i64", "n": "i128", "i": "isize",
             "h": "u8", "t": "u16", "m": "u32", "y": "u64", "o": "u128",
             "j": "usize", "f": "f32", "d": "f64", "z": "!", "p": "_",
             "v": "..."}


def _hex_const(s, i):
    j = i
    while j < len(s) and s[j] in "0123456789abcdef":
        j += 1
    if j >= len(s) or s[j] != "_":
        raise DemangleError("unterminated hex const")
    return s[i:j], j + 1


def _v0_const(s, i, depth):
    """Minimal const parser (extent-critical, rendering is cosmetic)."""
    if depth > _MAX_DEPTH or i >= len(s):
        raise DemangleError("depth/truncation in const")
    c = s[i]
    if c == "p":
        return "_", i + 1
    if c in "htmyoj":
        v, i2 = _hex_const(s, i + 1)
        return v, i2
    if c in "aslxni":
        neg = 1
        j = i + 1
        if j < len(s) and s[j] == "n":
            neg = -1
            j += 1
        v, i2 = _hex_const(s, j)
        return ("-" if neg < 0 else "") + v, i2
    if c == "b":
        v, i2 = _hex_const(s, i + 1)
        return "true" if v == "1" else "false", i2
    if c == "c":
        v, i2 = _hex_const(s, i + 1)
        return "'%s'" % v, i2
    if c == "e":
        v, i2 = _hex_const(s, i + 1)
        return '"%s"' % v, i2
    if c in "RQ":
        j = i + 1
        if c == "R" and j < len(s) and s[j] == "e":
            v, i2 = _hex_const(s, j + 1)
            return '"%s"' % v, i2
        v, i2 = _v0_const(s, j, depth + 1)
        return "&" + ("mut " if c == "Q" else "") + v, i2
    if c in "AT":
        j = i + 1
        parts = []
        while True:
            if j >= len(s):
                raise DemangleError("unterminated const aggregate")
            if s[j] == "E":
                j += 1
                break
            v, j = _v0_const(s, j, depth + 1)
            parts.append(v)
        return ("[" if c == "A" else "(") + ", ".join(parts) + ("]" if c == "A" else ")"), j
    if c == "V":
        p, j = _v0_path(s, i + 1, depth + 1)
        if j >= len(s):
            raise DemangleError("truncated enum const")
        tag = s[j]
        if tag == "U":
            return p, j + 1
        if tag == "T":
            j += 1
            parts = []
            while True:
                if j >= len(s):
                    raise DemangleError("unterminated enum const tuple")
                if s[j] == "E":
                    j += 1
                    break
                v, j = _v0_const(s, j, depth + 1)
                parts.append(v)
            return "%s(%s)" % (p, ", ".join(parts)), j
        if tag == "S":
            j += 1
            fields = []
            while True:
                if j >= len(s):
                    raise DemangleError("unterminated enum const struct")
                if s[j] == "E":
                    j += 1
                    break
                _, j = _disamb(s, j)
                name, j = _ident(s, j)
                v, j = _v0_const(s, j, depth + 1)
                fields.append("%s: %s" % (name, v))
            return "%s { %s }" % (p, ", ".join(fields)), j
        raise DemangleError("bad enum const tag %r" % tag)
    if c == "B":
        v, i2 = _int62(s, i + 1)
        off = 2 + v
        if off >= i or off < 2:
            raise DemangleError("bad backref")
        sub, _ = _v0_const(s, off, depth + 1)
        return sub, i2
    raise DemangleError("unsupported const tag %r" % c)


def _v0_garg(s, i, depth):
    """Generic argument: lifetime 'L<..>' (dropped), 'K' const, else type."""
    if i < len(s) and s[i] == "L":
        _, i2 = _int62(s, i + 1)
        return "", i2
    if i < len(s) and s[i] == "K":
        return _v0_const(s, i + 1, depth)
    return _v0_type(s, i, depth)


def _v0_type(s, i, depth):
    if depth > _MAX_DEPTH or i >= len(s):
        raise DemangleError("depth/truncation in type")
    c = s[i]
    if c == "w":  # splat marker
        return _v0_type(s, i + 1, depth + 1)
    if c in ("C3f16", "C4f128") or s.startswith(("C3f16", "C4f128"), i):
        return s[i:i + 5], i + 5
    if c in _BASIC_TY:
        return _BASIC_TY[c], i + 1
    if c in "RQ":
        j = i + 1
        lt = ""
        if j < len(s) and s[j] == "L":
            v, j = _int62(s, j + 1)
            if v != 0:
                lt = "'_ "
        t, j = _v0_type(s, j, depth + 1)
        return ("&mut " if c == "Q" else "&") + lt + t, j
    if c in "PO":
        t, j = _v0_type(s, i + 1, depth + 1)
        return ("*mut " if c == "O" else "*const ") + t, j
    if c == "S":
        t, j = _v0_type(s, i + 1, depth + 1)
        return "[%s]" % t, j
    if c == "A":
        t, j = _v0_type(s, i + 1, depth + 1)
        cv, j = _v0_const(s, j, depth + 1)
        return "[%s; %s]" % (t, cv), j
    if c == "T":
        j = i + 1
        parts = []
        while True:
            if j >= len(s):
                raise DemangleError("unterminated tuple")
            if s[j] == "E":
                j += 1
                break
            t, j = _v0_type(s, j, depth + 1)
            parts.append(t)
        return "(%s)" % ", ".join(parts), j
    if c == "F":
        j = i + 1
        _, j = _int62(s, j)          # binder (G-less count; opt_integer_62 'G')
        if j < len(s) and s[j] == "G":
            _, j = _int62(s, j + 1)
        if j < len(s) and s[j] == "U":
            j += 1
        if j < len(s) and s[j] == "K":
            j += 1
            if j < len(s) and s[j] == "C":
                j += 1
            else:
                _, j = _ident(s, j)
        parts = []
        while True:
            if j >= len(s):
                raise DemangleError("unterminated fn signature")
            if s[j] == "E":
                j += 1
                break
            t, j = _v0_type(s, j, depth + 1)
            parts.append(t)
        ret = "()"
        if j < len(s) and s[j] == "u":
            j += 1
        else:
            ret, j = _v0_type(s, j, depth + 1)
        return "fn(%s) -> %s" % (", ".join(parts), ret), j
    if c == "D":
        j = i + 1
        if j < len(s) and s[j] == "G":
            _, j = _int62(s, j + 1)
        parts = []
        while True:
            if j >= len(s):
                raise DemangleError("unterminated dyn trait")
            if s[j] == "E":
                j += 1
                break
            if s[j] == "B":
                v, j2 = _int62(s, j + 1)
                off = 2 + v
                if off >= j or off < 2:
                    raise DemangleError("bad backref")
                t, _ = _v0_path(s, off, depth + 1)
                j = j2
            elif s[j] == "I":
                base, j = _v0_path(s, j + 1, depth + 1)
                gens = []
                while True:
                    if j >= len(s):
                        raise DemangleError("unterminated generics")
                    if s[j] == "E":
                        j += 1
                        break
                    g, j = _v0_garg(s, j, depth + 1)
                    gens.append(g or "_")
                t = "%s<%s>" % (base, ", ".join(gens))
            else:
                t, j = _v0_path(s, j, depth + 1)
            while j < len(s) and s[j] == "p":
                name, j = _ident(s, j + 1)
                if j < len(s) and s[j] == "K":
                    b, j = _v0_const(s, j + 1, depth + 1)
                else:
                    b, j = _v0_type(s, j, depth + 1)
                t += "<%s = %s>" % (name, b)
            parts.append(t)
        if j >= len(s) or s[j] != "L":
            raise DemangleError("dyn trait missing lifetime")
        _, j = _int62(s, j + 1)
        return "[dyn %s]" % " + ".join(parts), j
    if c == "B":
        v, i2 = _int62(s, i + 1)
        off = 2 + v
        if off >= i or off < 2:
            raise DemangleError("bad backref")
        sub, _ = _v0_type(s, off, depth + 1)
        return sub, i2
    if c == "L":
        _, i2 = _int62(s, i + 1)
        return "'_", i2
    if c == "G":
        _, i2 = _int62(s, i + 1)
        return "", i2
    if c == "W":
        t, j = _v0_type(s, i + 1, depth + 1)
        tag = s[j] if j < len(s) else ""
        if tag == "R":
            _, j = _v0_const(s, j + 1, depth + 1)
            _, j = _v0_const(s, j, depth + 1)
        elif tag == "O":
            j += 1
            while True:
                if j >= len(s):
                    raise DemangleError("unterminated pattern")
                if s[j] == "E":
                    j += 1
                    break
                _, j = _v0_pat(s, j, depth + 1)
        elif tag == "N":
            j += 1
        else:
            raise DemangleError("bad pattern tag %r" % tag)
        return "%s is {pattern}" % t, j
    # Path-like tags (C N M X Y I and identifier starts) are valid in type
    # position: delegate, exactly like rustc-demangle's print_type fallback.
    if c in "CNMXYI" or c.isdigit():
        return _v0_path(s, i, depth)
    raise DemangleError("unsupported type tag %r" % c)


def _v0_pat(s, i, depth):
    if i >= len(s):
        # malformed tail: DemangleError, not IndexError, so try_demangle's
        # documented fallback keeps the raw input symbol
        raise DemangleError("truncated pattern")
    c = s[i]
    if c == "R":
        _, j = _v0_const(s, i + 1, depth + 1)
        _, j = _v0_const(s, j, depth + 1)
        return j
    if c == "O":
        j = i + 1
        while True:
            if j >= len(s):
                raise DemangleError("truncated pattern")
            if s[j] == "E":
                break
            j = _v0_pat(s, j, depth + 1)
        return j + 1
    if c == "N":
        return i + 1
    raise DemangleError("bad pattern")


def _v0_path(s, i, depth):
    if depth > _MAX_DEPTH or i >= len(s):
        raise DemangleError("depth/truncation in path")
    c = s[i]
    if c == "C":
        _, i = _disamb(s, i + 1)
        name, i = _ident(s, i)
        return name, i
    if c == "N":
        if i + 1 >= len(s) or not s[i + 1].isalpha():
            raise DemangleError("bad namespace")
        ns = s[i + 1]
        parent, i = _v0_path(s, i + 2, depth + 1)
        dis, i = _disamb(s, i)
        leaf, i = _ident(s, i)
        if ns.isupper():
            # Special namespace: ::{closure#N} / ::{shim:name#N} style.
            base = {"C": "closure", "S": "shim"}.get(ns, ns)
            inner = base + ((":" + leaf) if leaf else "") + "#%d" % dis
            return "%s::{%s}" % (parent, inner), i
        if leaf:
            return (parent + "::" + leaf) if parent else leaf, i
        return parent, i
    if c in "MX":
        _, i = _disamb(s, i + 1)
        _own, i = _v0_path(s, i, depth + 1)   # impl's own path: parsed, dropped
        ty, i = _v0_type(s, i, depth + 1)
        if c == "M":
            return "<%s>" % ty, i
        tr, i = _v0_path(s, i, depth + 1)
        if i < len(s) and s[i] == "L":
            _, i = _int62(s, i + 1)
        return "<%s as %s>" % (ty, tr), i
    if c == "Y":
        ty, i = _v0_type(s, i + 1, depth + 1)
        tr, i = _v0_path(s, i, depth + 1)
        return "<%s as %s>" % (ty, tr), i
    if c == "I":
        base, i = _v0_path(s, i + 1, depth + 1)
        gens = []
        while True:
            if i >= len(s):
                raise DemangleError("unterminated generic arguments")
            if s[i] == "E":
                i += 1
                break
            g, i = _v0_garg(s, i, depth + 1)
            gens.append(g or "_")
        return "%s<%s>" % (base, ", ".join(gens)), i
    if c == "B":
        v, i2 = _int62(s, i + 1)
        off = 2 + v            # backref offsets are relative to the '_R' prefix
        if off >= i or off < 2:
            raise DemangleError("backref must point backwards")
        sub, _ = _v0_path(s, off, depth + 1)
        return sub, i2
    if c.isdigit():
        return _ident(s, i)
    raise DemangleError("unexpected path tag %r" % c)


def v0_demangle(sym):
    if any(ord(ch) > 127 for ch in sym):
        raise DemangleError("non-ascii symbol")
    if not sym.startswith("_R") or len(sym) <= 2:
        raise DemangleError("not a v0 symbol")
    first = sym[2]
    if not (first.isascii() and first.isalpha() and first.isupper()):
        raise DemangleError("path does not start with an uppercase tag")
    out, i = _v0_path(sym, 2, 0)
    if i < len(sym):
        # Instantiating-crate suffix: parsed for validation, not rendered
        # (rustc-demangle also keeps it out of the printed name).
        _suffix, j = _v0_path(sym, i, 0)
        if j != len(sym):
            raise DemangleError("trailing garbage after path")
    return out


_LEG_UNESC = [("$LT$", "<"), ("$GT$", ">"), ("$u7b$", "{"), ("$u7d$", "}"),
              ("$RF$", "&"), ("$BP$", "*"), ("$SP$", " "), ("$u20$", " ")]


def _legacy_unescape(name):
    for tok, rep in _LEG_UNESC:
        name = name.replace(tok, rep)
    return name


def legacy_demangle(sym):
    """Minimal legacy mangling: `_ZN<ident>+E` chains and plain `_Z<ident>`.
    `17h<hash>`-style segments are dropped.  Anything else raises."""
    if not sym.startswith("_Z"):
        raise DemangleError("not a legacy symbol")
    i = 2
    nested = i < len(sym) and sym[i] == "N"
    if nested:
        i += 1
    parts = []
    while True:
        if i >= len(sym):
            raise DemangleError("truncated legacy symbol")
        c = sym[i]
        if nested and c == "E":
            i += 1
            break
        if c.isdigit():
            name, i = _ident(sym, i)
            if re.fullmatch(r"h[0-9a-f]{8,}", name):
                continue
            parts.append(_legacy_unescape(name))
        else:
            raise DemangleError("unsupported legacy token %r" % c)
    if i != len(sym):
        raise DemangleError("trailing legacy tokens")
    return "::".join(parts)


def try_demangle(sym):
    try:
        if sym.startswith("_R") and len(sym) > 3:
            return v0_demangle(sym)
        if sym.startswith("_Z") and len(sym) > 2:
            return legacy_demangle(sym)
    except DemangleError:
        return None
    return None


def _cut_generic_tail(name):
    """Cut the first `<...>` group that closes exactly at end-of-string
    (`f::<A, B>` / `f<A, B>` -> `f`), so monomorphizations of one function
    join across variants.  Inner groups are preserved."""
    for k, ch in enumerate(name):
        if ch != "<":
            continue
        depth = 0
        for j in range(k, len(name)):
            if name[j] == "<":
                depth += 1
            elif name[j] == ">":
                depth -= 1
                if depth == 0:
                    if j == len(name) - 1:
                        return name[:k].rstrip(":")
                    break
    return name


def _strip_impl_brackets(name):
    """`<T>::m` -> `T::m` (inherent impl path reconstruction noise).
    Trait impls (`<T as Trait>::m`) are kept verbatim."""
    m = re.match(r"^<(.*)>::", name)
    if m and " as " not in m.group(1):
        return m.group(1) + "::" + name[m.end():]
    return name


def _fold_suffixes(name):
    """R2: fold `.cold`, `.cold.N`, `.llvm.N` into the parent symbol."""
    for _ in range(4):
        new = re.sub(r"\.(?:cold(?:\.\d+)?|llvm\.\d+)$", "", name)
        if new == name:
            break
        name = new
    return name


def normalize_symbol(raw):
    """R1+R2+R3 normalization of a named symbol.  Returns the normalized
    string; demangle failures keep the raw symbol (deterministic).
    R2 runs BEFORE R3: the demangler fails on `.cold[.N]`/`.llvm.N`-suffixed
    raw names, so folding the raw suffix off first is what lets suffixed
    mangled symbols demangle (and fold into their demangled parent) at all."""
    s = re.sub(r"\+0x[0-9a-fA-F]+$", "", raw)          # R1
    s = _fold_suffixes(s)                               # R2 (before R3: see docstring)
    dem = try_demangle(s)                               # R3
    name = dem if dem is not None else s
    if dem is not None:
        name = _strip_impl_brackets(name)
        if "<" in name:
            name = _cut_generic_tail(name)
    name = re.sub(r"::h[0-9a-f]{8,}$", "", name)        # residual legacy hash
    return name


# --------------------------------------------------------------------------
# perf report parsing
# --------------------------------------------------------------------------

class Entry(object):
    """One merged normalized row (R5) or one bucket (R4)."""
    __slots__ = ("name", "samples", "share", "copies", "estimated")

    def __init__(self, name):
        self.name = name
        self.samples = 0
        self.share = 0.0
        self.copies = []          # (share, samples, raw symbol) secondary table
        self.estimated = False    # True for the `unshown` residual


class Variant(object):
    def __init__(self, name, source):
        self.name = name
        self.source = source
        self.event = None
        self.head_samples = None      # decoded from '# Samples: 477K'
        self.head_samples_str = None
        self.event_count = None
        self.named = OrderedDict()    # normalized name -> Entry
        self.buckets = OrderedDict((b, Entry(b)) for b in BUCKETS)
        self.shown_share = 0.0
        self.sample_sum = 0
        self.T_est = 0.0
        self.coverage = 0.0
        self.unshown = 0.0
        self.sum_total = 0.0
        self.main_dso = None
        self.rows = []                # kept for R7 checks
        self.named_dso_samples = []   # (lineno, dso, samples) of named rows
        self.named_dso = {}           # normalized name -> dso of its first copy

    def add_row(self, filename, lineno, share, samples, command, dso, marker, sym):
        self.rows.append((filename, lineno, share, samples))
        sym1 = re.sub(r"\+0x[0-9a-fA-F]+$", "", sym)     # R1 on the raw form too
        # R4 bucket precedence: kernel > plt > vdso > unknown > address > named
        if marker == "k":
            bucket = "kernel"
        elif sym1.endswith("@plt") or sym1.endswith(".plt"):
            bucket = "plt"
        elif marker == "v" or dso in ("[vdso]", "[vvar]", "[vvar-vdso]", "[vvar-data]"):
            bucket = "vdso"
        elif dso.startswith("["):
            bucket = "unknown"
        elif ADDR_RE.match(sym1):
            bucket = "other-binary"
        else:
            bucket = None
        if bucket is not None:
            e = self.buckets[bucket]
            e.samples += samples
            e.share += share
            return
        name = normalize_symbol(sym)
        e = self.named.get(name)
        if e is None:
            e = Entry(name)
            self.named[name] = e
        e.samples += samples
        e.share += share
        e.copies.append((share, samples, sym1))          # R5 secondary table
        if name not in self.named_dso:
            self.named_dso[name] = dso

    def finalize(self):
        if not self.rows:
            raise DataError(self.source, None, "no parsable data rows found")
        if self.head_samples is None:
            raise DataError(self.source, None,
                            "missing '# Samples:' header (required by R7)")
        # T_est: largest row has the least rounding noise in its 2-decimal
        # overhead print; its samples/overhead ratio estimates the true total.
        big_s = max(r[3] for r in self.rows)
        big_o = max(r[2] for r in self.rows)
        if big_o <= 0:
            raise DataError(self.source, None, "zero overhead on the largest row")
        self.T_est = big_s / (big_o / 100.0)
        unit = 1.0
        if self.head_samples_str:
            suf = self.head_samples_str[-1]
            if suf.upper() in MULT and not self.head_samples_str[-1].isdigit():
                unit = MULT[suf.upper()]
        if abs(self.T_est - self.head_samples) > unit + 0.02 * self.head_samples:
            raise DataError(self.source, None,
                            "estimated total %.0f inconsistent with header "
                            "'# Samples: %s'" % (self.T_est, self.head_samples_str))
        for filename, lineno, share, samples in self.rows:
            expect = 100.0 * samples / self.T_est
            if abs(share - expect) > DRIFT_TOL_PT:
                raise DataError(filename, lineno,
                                "overhead %.2f%% inconsistent with samples %d "
                                "(expected %.2f%%)" % (share, samples, expect))
        self.sample_sum = sum(r[3] for r in self.rows)
        self.shown_share = sum(r[2] for r in self.rows)
        self.coverage = 100.0 * self.sample_sum / self.T_est
        if abs(self.shown_share - self.coverage) > COV_TOL_PT:
            raise DataError(self.source, None,
                            "shown share sum %.2f%% disagrees with sample "
                            "coverage %.2f%%" % (self.shown_share, self.coverage))
        self.unshown = 100.0 - self.coverage
        ue = self.buckets["unshown"]
        ue.share = self.unshown
        ue.samples = int(round(self.unshown / 100.0 * self.T_est))
        ue.estimated = True
        self.sum_total = self.shown_share + self.unshown
        if abs(self.sum_total - 100.0) > SUM_TOL_PT:      # R7 sum check
            raise DataError(self.source, None,
                            "per-variant share sum outside 100+/-%.1f%%: "
                            "shown %.2f%% + unshown %.2f%% = %.2f%%"
                            % (SUM_TOL_PT, self.shown_share, self.unshown,
                               self.sum_total))
        # main dso: named-row dso with the most samples (for zones grouping)
        dso_samples = {}
        for lineno, dso, samples in self.named_dso_samples:
            dso_samples[dso] = dso_samples.get(dso, 0) + samples
        if dso_samples:
            self.main_dso = max(dso_samples.items(), key=lambda kv: (kv[1], kv[0]))[0]

    def sorted_named(self):
        return sorted(self.named.values(),
                      key=lambda e: (-e.share, -e.samples, e.name))

    def sigma2(self, samples):
        """2-sigma binomial error of a share, in percentage points."""
        if self.T_est <= 0 or samples <= 0:
            return 0.0
        p = samples / self.T_est
        return 200.0 * math.sqrt(p * (1.0 - p) / self.T_est)

    def entries_all(self):
        out = list(self.sorted_named())
        out.extend(sorted(self.buckets.values(),
                          key=lambda e: (-e.share, e.name)))
        return out


def parse_perf_report(text, filename, variant):
    v = Variant(variant, filename)
    got_samples_header = False
    for lineno, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        if line.startswith("#"):
            m = SAMPLES_RE.match(line)
            if m and not got_samples_header:
                num, suf, ev = m.group(1), m.group(2), m.group(3)
                v.head_samples_str = num + suf
                v.head_samples = float(num) * MULT.get(suf, 1.0)
                v.head_samples = int(round(v.head_samples))
                v.event = ev
                got_samples_header = True
            m = EVENTCOUNT_RE.match(line)
            if m:
                v.event_count = int(m.group(1))
            continue
        m = ROW_RE.match(line)
        if not m:
            raise DataError(filename, lineno,
                            "unparsable data row (expected 'OVERHEAD%% SAMPLES "
                            "COMMAND DSO [MARKER] SYMBOL'): %r" % line.strip()[:120])
        share = float(m.group(1))
        samples = int(m.group(2))
        command, dso, rest = m.group(3), m.group(4), m.group(5)
        mm = MARKER_RE.match(rest)
        if not mm:
            raise DataError(filename, lineno,
                            "missing [.]/[k] marker column: %r" % rest.strip()[:120])
        marker, sym = mm.group(1), mm.group(2).strip()
        if not sym:
            raise DataError(filename, lineno, "empty symbol after marker")
        v.add_row(filename, lineno, share, samples, command, dso, marker, sym)
        if not (marker == "k" or dso.startswith("[") or ADDR_RE.match(sym)
                or sym.endswith("@plt") or sym.endswith(".plt")):
            v.named_dso_samples.append((lineno, dso, samples))
    v.finalize()
    return v


# --------------------------------------------------------------------------
# variant naming
# --------------------------------------------------------------------------

def variant_from_filename(path):
    if path == "-":
        return "stdin"
    stem = os.path.basename(path)
    stem = re.sub(r"\.(txt|json|log)$", "", stem)
    stem = re.sub(r"-ev[^-]+$", "", stem)          # event tag from 82-perf-record.sh
    for v in KNOWN_VARIANTS:
        if stem == v or stem.endswith("-" + v):
            return v
    return stem


# --------------------------------------------------------------------------
# output helpers
# --------------------------------------------------------------------------

def f2(x):
    return "%.2f" % x


def fdelta(x):
    return "%+.2f" % x


def f3(x):
    return "%.3f" % x


def print_variant_header(v):
    ev = v.event if v.event else "?"
    print("== variant '%s'  (%s)" % (v.name, v.source))
    print("   event '%s', header samples %s, shown rows %d, "
          "row samples %d, est total %.0f" %
          (ev, v.head_samples_str, len(v.rows), v.sample_sum, v.T_est))
    print("   shares: shown %.2f%% + unshown %.2f%% = %.2f%%  (R7 sum check "
          "ok, 100+/-%.1f)" % (v.shown_share, v.unshown, v.sum_total, SUM_TOL_PT))


def print_topn(v, n):
    print("   top %d named entries (merged by normalized name; copies per R5):" % n)
    print("     %4s  %7s  %8s  %2s  %s" % ("rank", "share%", "samples", "#c", "name"))
    rank = 0
    for e in v.sorted_named()[:n]:
        rank += 1
        print("     %4d  %7s  %8d  %2d  %s" % (rank, f2(e.share), e.samples,
                                               len(e.copies), e.name))
        for cshare, csamples, craw in e.copies:
            print("          %7s  %8d      %s" % (f2(cshare), csamples, craw))
    print("   buckets (R4, never silently dropped):")
    for b in BUCKETS:
        e = v.buckets[b]
        note = "" if not e.estimated else \
            "  (~%d samples below perf --percent-limit, from est total)" % e.samples
        print("     %-12s %7s%%%s" % (b, f2(e.share), note))


def matched_rows(a, b):
    """Union of normalized names, sorted by share_B desc, then share_A, then name."""
    names = set(a.named) | set(b.named)
    rows = []
    for name in names:
        ea = a.named.get(name)
        eb = b.named.get(name)
        rows.append((name,
                     ea.share if ea else 0.0, ea.samples if ea else 0,
                     eb.share if eb else 0.0, eb.samples if eb else 0))
    rows.sort(key=lambda r: (-r[3], -r[1], r[0]))
    return rows


def print_matched(a, b, instr):
    rows = matched_rows(a, b)
    hdr_extra = ""
    col_extra = ""
    if instr:
        hdr_extra = "  %10s  %12s" % ("dinstr_GB", "2s_dinstr_GB")
        col_extra = "  %10s  %12s"
    print("== cross-variant matched table (join key: normalized name)")
    print("   A = %s (%s), B = %s (%s); delta = B - A, errors are 2-sigma" %
          (a.name, a.source, b.name, b.source))
    print("   %8s  %8s  %8s  %7s  %7s  %7s%s" %
          ("share_A", "share_B", "delta", "2s_A", "2s_B", "2s_delta", hdr_extra))
    for name, sa, na, sb, nb in rows:
        e2a = a.sigma2(na)
        e2b = b.sigma2(nb)
        e2d = 2.0 * math.sqrt((e2a / 2.0) ** 2 + (e2b / 2.0) ** 2)
        extra = ""
        if instr:
            ia, ib = instr
            d_instr = (sb * ib - sa * ia) / 100.0
            sd = math.sqrt((ib * e2b / 200.0) ** 2 + (ia * e2a / 200.0) ** 2)
            extra = col_extra % (f3(d_instr), f3(2.0 * sd))
        print("   %8s  %8s  %8s  %7s  %7s  %7s%s  %s" %
              (f2(sa), f2(sb), fdelta(sb - sa), f3(e2a), f3(e2b), f3(e2d),
               extra, name))
    print("== bucket deltas (R4)")
    print("   %8s  %8s  %8s  %7s  %7s  %7s  %s" %
          ("share_A", "share_B", "delta", "2s_A", "2s_B", "2s_delta", "bucket"))
    for bk in BUCKETS:
        ea = a.buckets[bk]
        eb = b.buckets[bk]
        e2a = a.sigma2(ea.samples)
        e2b = b.sigma2(eb.samples)
        e2d = 2.0 * math.sqrt((e2a / 2.0) ** 2 + (e2b / 2.0) ** 2)
        print("   %8s  %8s  %8s  %7s  %7s  %7s  %s" %
              (f2(ea.share), f2(eb.share), fdelta(eb.share - ea.share),
               f3(e2a), f3(e2b), f3(e2d), bk))


def print_unmatched(a, b):
    print("== unmatched (share >= %s%% in the variant where the name appears)" %
          f2(UNMATCHED_MIN_PT))
    any_out = False
    for v, other in ((a, b), (b, a)):
        for e in v.sorted_named():
            if e.name in other.named:
                continue
            if e.share < UNMATCHED_MIN_PT:
                continue
            any_out = True
            print("   %s(%s): %7s%%  %8d  %s" % (v.name, v.source, f2(e.share),
                                                 e.samples, e.name))
    if not any_out:
        print("   (none)")


def write_tsv(path, variants, topn):
    lines = [
        "# %s --tsv output" % PROG,
        "# columns: variant, rank, kind, name, share_pct, samples, copies",
        "# rank:    1-based position; top-%d named rows first, then all R4 buckets" % topn,
        "# kind:    'named' or 'bucket:<name>' (R4 buckets are always emitted)",
        "# name:    normalized name (R1-R3) or the bucket label",
        "# share_pct: merged printed-overhead share in points",
        "# samples: merged sample count from the perf -n column",
        "# copies:  R5 secondary table -- ';'-joined 'share@raw-symbol' per",
        "#          in-binary copy of the merged name; empty when single copy.",
    ]
    for v in variants:
        bucket_ids = {id(e) for e in v.buckets.values()}
        rank = 0
        entries = v.sorted_named()[:topn] + sorted(
            v.buckets.values(), key=lambda e: (-e.share, e.name))
        for e in entries:
            rank += 1
            kind = "bucket:%s" % e.name if id(e) in bucket_ids else "named"
            copies = ";".join("%s@%s" % (f2(cs), craw) for cs, _, craw in e.copies)
            lines.append("\t".join([v.name, str(rank), kind, e.name,
                                    f2(e.share), str(e.samples), copies]))
    with open(path, "w") as fh:
        fh.write("\n".join(lines) + "\n")


# --------------------------------------------------------------------------
# zones
# --------------------------------------------------------------------------

def zone_group(v, name):
    crate = name.split("::")[0] if "::" in name else name
    if v.main_dso and crate == v.main_dso:
        return crate
    for pref in ZONE_DEP_PREFIXES:
        if crate == pref or crate.startswith(pref + "_") or crate.startswith(pref + "-"):
            return crate
    return "other-deps"


def dso_basename(dso):
    base = os.path.basename(dso)
    base = re.sub(r"\.(so|dylib)(\.\d+)*$", "", base)
    # strip a 'lib' prefix, but not when it would mangle short names (libc)
    if base.startswith("lib") and len(base) > 6:
        base = base[3:]
    return base


def cmd_zones(a, b):
    print("== zones rollup (H2 check: where does each variant spend its cycles)")
    print("   grouping rules: R4 buckets keep their bucket name; named rows of\n"
          "   the main dso group by the first '::' token of the normalized name\n"
          "   (main dso here: A=%s, B=%s); named rows of other dsos group as\n"
          "   dso:<basename>; dependency prefixes recognized: %s; everything\n"
          "   else from the main dso falls into other-deps; unshown = rows\n"
          "   hidden by perf --percent-limit." % (
              dso_basename(a.main_dso) if a.main_dso else "?",
              dso_basename(b.main_dso) if b.main_dso else "?",
              ", ".join(ZONE_DEP_PREFIXES)))

    def groups(v):
        g = OrderedDict()
        for e in v.sorted_named():
            if v.main_dso and v.named_dso.get(e.name) != v.main_dso:
                key = "dso:" + dso_basename(v.named_dso.get(e.name) or "unknown")
            else:
                key = zone_group(v, e.name)
            s, n = g.get(key, (0.0, 0))
            g[key] = (s + e.share, n + e.samples)
        for bk in BUCKETS:
            e = v.buckets[bk]
            g[bk] = (e.share, g.get(bk, (0.0, 0))[1] + e.samples)
        return g

    ga, gb = groups(a), groups(b)
    keys = list(OrderedDict.fromkeys(list(gb) + list(ga)))
    keys.sort(key=lambda k: (-gb.get(k, (0.0, 0))[0], k))
    print("   %14s  %8s  %8s  %8s  %7s  %7s  %7s" %
          ("group", "share_A", "share_B", "delta", "2s_A", "2s_B", "2s_delta"))
    tot_a = tot_b = 0.0
    for k in keys:
        sa, na = ga.get(k, (0.0, 0))
        sb, nb = gb.get(k, (0.0, 0))
        tot_a += sa
        tot_b += sb
        e2a = a.sigma2(na)
        e2b = b.sigma2(nb)
        e2d = 2.0 * math.sqrt((e2a / 2.0) ** 2 + (e2b / 2.0) ** 2)
        print("   %14s  %8s  %8s  %8s  %7s  %7s  %7s" %
              (k, f2(sa), f2(sb), fdelta(sb - sa), f3(e2a), f3(e2b), f3(e2d)))
    print("   %14s  %8s  %8s" % ("sum", f2(tot_a), f2(tot_b)))


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------

def read_input(path):
    if path == "-":
        return sys.stdin.read()
    try:
        with open(path, "r", errors="replace") as fh:
            return fh.read()
    except OSError as exc:
        raise DataError(path, None, "cannot read file: %s" % exc)


def load_variants(paths, variant_arg):
    if len(paths) != 2:
        raise DataError(PROG, None,
                        "exactly two input files (variant A vs B) are required, got %d"
                        % len(paths))
    names = [n.strip() for n in variant_arg.split(",")] if variant_arg else []
    if len(names) > len(paths):
        raise DataError(PROG, None,
                        "--variant takes at most one name per input file")
    while len(names) < len(paths):
        names.append(None)
    out = []
    for path, name in zip(paths, names):
        variant = name or variant_from_filename(path)
        text = read_input(path)
        source = "<stdin>" if path == "-" else path
        if path == "-" and variant == "stdin" and len(paths) > 1:
            raise DataError(PROG, None,
                            "stdin paired with a file needs an explicit name: "
                            "--variant STDINNAME,FILENAME")
        out.append(parse_perf_report(text, source, variant))
    return out


def cmd_topn(args):
    a, b = load_variants(args.files, args.variant)
    instr = None
    if args.instr_gb:
        instr = tuple(args.instr_gb)
    for v in (a, b):
        print_variant_header(v)
        print_topn(v, args.topn)
    print_matched(a, b, instr)
    print_unmatched(a, b)
    if args.tsv:
        write_tsv(args.tsv, [a, b], TSV_TOPN)
        print("== TSV written: %s (top-%d per variant, columns documented in "
              "the file header)" % (args.tsv, TSV_TOPN))


def main(argv=None):
    ap = argparse.ArgumentParser(
        prog=PROG,
        description="Normalize and compare perf report --no-children -n hotspots "
                    "(see module docstring for rules R1-R7 and share semantics).")
    sub = ap.add_subparsers(dest="cmd")
    sub.required = True

    pt = sub.add_parser("topn", help="top-N tables, matched shares + errors, "
                                     "unmatched list, optional TSV")
    pt.add_argument("files", nargs="+", metavar="FILE",
                    help="exactly two perf report files, A vs B ('-' = stdin)")
    pt.add_argument("--topn", type=int, default=DEFAULT_TOPN,
                    help="rows in the per-variant table (default %d)" % DEFAULT_TOPN)
    pt.add_argument("--tsv", metavar="PATH",
                    help="write the top-%d TSV (columns documented in header)" % TSV_TOPN)
    pt.add_argument("--instr-gb", nargs=2, type=float, metavar=("GB_A", "GB_B"),
                    help="instruction totals in G/run for A and B; adds "
                         "per-function delta-instruction columns")
    pt.add_argument("--variant", metavar="NAME[,NAME]",
                    help="override variant names positionally")
    pt.set_defaults(func=cmd_topn)

    pz = sub.add_parser("zones", help="zone rollup: main crate vs deps vs buckets")
    pz.add_argument("files", nargs="+", metavar="FILE",
                    help="exactly two perf report files, A vs B")
    pz.add_argument("--variant", metavar="NAME[,NAME]",
                    help="override variant names positionally")

    def _cmd_zones(args):
        a, b = load_variants(args.files, args.variant)
        cmd_zones(a, b)

    pz.set_defaults(func=_cmd_zones)

    args = ap.parse_args(argv)
    if getattr(args, "topn", 1) < 1:
        print("%s: ERROR: --topn must be >= 1" % PROG, file=sys.stderr)
        return 2
    try:
        args.func(args)
    except DataError as exc:
        print(exc.render(), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
