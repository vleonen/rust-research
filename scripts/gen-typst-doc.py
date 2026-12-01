#!/usr/bin/env python3
"""Generate a deterministic typst benchmark document.

Produces a long, content-mixed document (headings, paragraphs, tables, code
blocks) sized to take a modern CPU a few seconds to typeset.
"""
import sys

TARGET_PARAS = int(sys.argv[2]) if len(sys.argv) > 2 else 4000

WORDS = (
    "compiler optimization throughput latency pipeline cache branch prefetch "
    "layout profile instrumentation reorder fusion vectorize register spill "
    "inlining specialization monomorphization borrowing ownership benchmark "
    "baseline variant corpus corpus pinned variance median percentile".split()
)

header = """#set page(margin: 2cm)
#set text(font: "Libertinus Serif", size: 10pt)
#set heading(numbering: "1.1")

= Rust Optimization Research

This document is a deterministic benchmark input for typesetting workloads.
It mixes prose, tables, and code blocks to exercise the layout engine.
"""

def para(i: int) -> str:
    w = [WORDS[(i * 7 + j * 13) % len(WORDS)] for j in range(60)]
    return " ".join(w) + "."

def table(i: int) -> str:
    rows = "\n".join(
        f"| Row {i}-{r} | {(i * r) % 1000} | {WORDS[r % len(WORDS)]} |"
        for r in range(1, 9)
    )
    return f"=== Measurements {i}\n{rows}\n"

def code(i: int) -> str:
    return f"""=== Snippet {i}
```rust
fn hot_path_{i}(data: &[u64]) -> u64 {{
    data.iter().enumerate()
        .filter(|(idx, _)| idx % {max(2, i % 7)} == 0)
        .map(|(_, v)| v.wrapping_mul({i + 1}))
        .fold(0u64, u64::wrapping_add)
}}
```
"""

out = [header]
for i in range(1, TARGET_PARAS + 1):
    out.append(f"== Section {i}\n")
    out.append(para(i) + "\n")
    if i % 10 == 0:
        out.append(table(i // 10) + "\n")
    if i % 25 == 0:
        out.append(code(i // 25) + "\n")

with open(sys.argv[1], "w") as f:
    f.write("\n".join(out))
print(f"wrote {sys.argv[1]} ({TARGET_PARAS} sections)")
