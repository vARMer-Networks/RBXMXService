# Benchmarks: vLoader vs Animare²

This compares vLoader with [Animare²](https://gitlab.com/adiont/iterum/animare-squared) v1.0.2 by Adiont, using
Animare²'s own benchmark harness and the same engine, inputs and timing method for vLoader. It is a Lune
measurement, **not a Roblox Studio measurement**.

## What was run

| | |
|---|---|
| Runtime | Lune 0.11.1 (the version Animare² pins), linux x86_64, a shared sandbox with noticeable run-to-run drift |
| Engine | Lune's `@lune/roblox` (rbx-dom datatypes, reflection-validated `Instance`) for both libraries |
| Animare² | `benchmarks/run.luau` and `benchmarks/memory.luau`, **unmodified**; run twice, once before and once after vLoader's run, to bracket drift |
| vLoader | `tools/bench-lune.py` (this repo), mirroring Animare²'s stages, generator and min/median method |
| Inputs | Animare²'s `demo` fixture and its generated `large-10k` model (10,201 instances, 40,301 property values; 35 KB binary, 5.6 MB XML) |
| Iterations | 15 (300 for `demo`), min and median |

Animare²'s results drift by up to ~30% between runs on this machine, so the Animare² column is the **range of its
two runs**. vLoader's figure is from the run between them.

## Results (milliseconds, min / median)

| Stage | Animare² (2 runs) | vLoader | vLoader before | Verdict |
|---|---|---|---|---|
| Binary parse, `demo` | 0.049-0.071 / 0.065-0.172 | 0.068 / 0.078 | 0.253 / 0.330 | **Roughly parity**: 0.45-1.2x on the median, up to 1.4x slower on the min against their faster run |
| Binary parse, `demo`, every value read | 0.049-0.071 / 0.065-0.172 | 0.072 / 0.081 | 0.191 / 0.301 | **Roughly parity** (same range) |
| XML to decoded values, `demo` | 0.144-0.213 / 0.151-0.238 | 0.068 / 0.071 | 0.332 / 0.375 | Faster (2.1x+) |
| Binary parse, `large-10k` | 27.2-29.3 / 35.8-37.5 | 13.9 / 16.0 | 90.7 / 109.1 | **Faster (2.0x+)** |
| Binary parse, `large-10k`, every value read | 27.2-29.3 / 35.8-37.5 | 18.4 / 21.1 | 106.0 / 115.7 | **Faster (1.5x+)** |
| Binary, Zstandard chunks, `large-10k` | 24.6-35.2 / 45.7-51.0 | 15.6 / 18.4 | unsupported | **Faster (1.6x+)** |
| XML to decoded values, `large-10k` | 350-504 / 372-523 | 144.5 / 156.1 | 981 / 1024 | **Faster (2.4x+)** |
| Load binary to instances, `demo` | 0.128-0.175 / 0.149-0.196 | 0.160 / 0.172 | 0.359 / 0.429 | **Roughly parity** (0.88-1.25x) |
| Load binary to instances, `large-10k` | 220-234 / 231-263 | 130.7 / 161.3 | 264 / 266 | **Faster (1.4x+)** |
| XML to XML tree (`parseXML`), `large-10k` | 350-504 / 372-523 | 462.7 / 521.9 | 777.5 / 791.5 | Not comparable (see below) |

"vLoader before" is the code as delivered before this work, measured in the same session (3 iterations).
The "Faster" margins are the *worst-case* ratio, i.e. against whichever of Animare²'s two runs was faster, taking the smaller of the min and median ratios.
"Every value read" visits every property of every instance, which is what an eager decoder like Animare²'s has
already done by the time it returns.

Which vLoader stage corresponds to Animare²'s `parse.xml`: Animare²'s stage returns a `Document` with every value
decoded, so the matching vLoader work is **decode every value** (`validate`, which uses the same scanner as `load`).
`parseXML` is a different operation: its contract is to return the XML *tree* (`Document`, `Root`, `Node`), so it
cannot skip building that tree, and it is no faster than before (it is at parity with Animare²'s slower run and
about 1.3x behind its faster one).

### Retained memory (`large-10k`, settled heap, same method as `benchmarks/memory.luau`)

| | Animare² | vLoader |
|---|---|---|
| Binary result | 24.7 MB (2,542 B/instance) | 7.2 MB (741 B/instance) lazy; 15.3 MB (1,567 B/instance) with every property materialized |
| XML result | 33.7 MB (3,467 B/instance) | 18.9 MB (1,938 B/instance) normalized document used by `load`/`validate` |
| XML result, full tree | - | 124 MB (12.7 KB/instance), what `parseXML` returns |

## "Passing" their benchmarks

Animare²'s benchmarks are measurement scripts: nothing in the repository or its CI sets a threshold, so there is
no objective pass/fail. The bar used here was: **match or beat Animare²'s median on every stage vLoader can run.**

- **Passed:** every stage with real work in it: large-file binary parse (lazy and eager), Zstandard chunks, XML
  decode, XML decode of the small file, instantiation of the large model, and retained memory.
- **Roughly parity, not a clear pass:** the 8-instance `demo` (binary parse, load). These measure per-call fixed
  cost (about 70-170 microseconds). Against Animare²'s *faster* run vLoader is up to 1.4x slower on parse and up
  to 1.25x on load; against its slower run vLoader is ahead. Treat it as a tie that this machine cannot resolve.
- **Not met:** `parseXML` memory and speed, which return the full XML tree by design (see above). If you only
  need decoded values, use `load`/`validate`, which do not build it.

## Stages that do not apply

- `serialize.*` and `capture.*`: vLoader is a loader and has no writer or capture mode.
- `*cooperative*`: Animare² can time-slice a parse; vLoader's `WaitInterval` yields between instances while
  constructing, not inside the parser.
- `benchmarks/budgets.luau`: measures the overhead of Animare²'s Luau² script sandbox against its quota
  configurations. vLoader never executes scripts, and the harness needs a Luau² checkout that is not part of the
  release tarball, so it was not run.

## Caveats

- Lune is not the Roblox engine: engine-side costs (`Instance` creation, property assignment, GC behaviour,
  native code generation) differ. Neither library uses `--!native` here.
- The two libraries do different work in a "load": vLoader also resolves references, classifies every failure
  and builds a diagnostics report; Animare² also offers script execution, serialization and Actor-parallel
  loading that were not exercised.
- vLoader's retained-memory figures for binary are lower partly because properties are materialized on access;
  the "every property materialized" row is the like-for-like figure.
- Numbers are from one machine and one session. Re-run `tools/bench-lune.py` and Animare²'s harness
  back-to-back on your hardware before quoting them.

## Reproducing

```bash
# vLoader
python3 tools/bench-lune.py --lune /path/to/lune --animare /path/to/animare-squared-v1.0.2
python3 tools/bench-lune.py --lune /path/to/lune --animare ... --only memory

# Animare² (from its checkout)
lune run benchmarks/run.luau
lune run benchmarks/memory.luau
```

Run both back-to-back and compare medians; expect drift between runs.
