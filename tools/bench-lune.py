#!/usr/bin/env python3
"""Builds and runs the vLoader benchmark under Lune (https://github.com/lune-org/lune).

vLoader uses Roblox-style requires (`script.Parent.Core.Loader`). Like
tools/run-tests.py this bundles `src/` into one chunk that rebuilds that module
hierarchy, then adds a benchmark entry point (tools/bench/VsAnimare.luau). Lune's
`@lune/roblox` library (rbx-dom datatypes and a reflection-validated Instance)
stands in for the Roblox engine, which is the same engine Animare²'s own
benchmark uses, so the two libraries are measured on equal terms.

    python3 tools/bench-lune.py --lune ~/bin/lune                       # full run
    python3 tools/bench-lune.py --lune ~/bin/lune --src /other/src      # another source tree
    python3 tools/bench-lune.py --lune ~/bin/lune --animare DIR         # also use Animare²'s demo fixtures
    python3 tools/bench-lune.py --lune ~/bin/lune --quick               # fewer iterations
"""
import argparse
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

spec = importlib.util.spec_from_file_location("run_tests", os.path.join(HERE, "run-tests.py"))
rt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rt)

# Lune resolves "@lune/..." itself: keep its require and forward string requires to it.
PRELUDE = rt.PRELUDE.replace(
    "local __nodes = {}",
    "local __origRequire = require\n__luneRequire = require\nlocal __nodes = {}",
    1,
).replace(
    "local function __require(target)\n\tif type(target) ~= \"table\" then",
    "local function __require(target)\n\tif type(target) == \"string\" then\n\t\treturn __origRequire(target)\n\tend\n\tif type(target) ~= \"table\" then",
    1,
)


def build(src_dir, bench_file):
    src = rt.scan(src_dir, "vLoader")
    bench = rt.Node("Bench", "Folder")
    bench.children.append(rt.Node("Main", "ModuleScript", open(bench_file, encoding="utf-8").read(), bench_file))
    game = rt.Node("Game", "Folder")
    game.children = [src, bench]

    lines = PRELUDE.split("\n")
    defs = []
    counter = [0]

    def assign(node, parent_id):
        counter[0] += 1
        node.id = counter[0]
        defs.append("__node(%d, %s, %s, %s)" % (node.id, rt.luau_string(node.name.encode()), rt.luau_string(node.kind.encode()), parent_id or "nil"))
        for child in node.children:
            assign(child, node.id)

    assign(game, None)
    lines.extend(defs)

    def emit(node):
        if node.source is not None:
            lines.append("__sources[%d] = function(script)" % node.id)
            lines.extend(node.source.split("\n"))
            lines.append("end")
        for child in node.children:
            emit(child)

    emit(game)
    main = bench.children[0]
    lines.append("__require(__nodes[%d])" % main.id)
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--lune", default=os.environ.get("LUNE") or shutil.which("lune"))
    parser.add_argument("--src", default=os.path.join(ROOT, "src"), help="vLoader source tree to benchmark")
    parser.add_argument("--bench", default=os.path.join(HERE, "bench", "VsAnimare.luau"), help="benchmark entry point (a Luau file)")
    parser.add_argument("--animare", default="", help="Animare² checkout (only for its demo fixtures)")
    parser.add_argument("--quick", action="store_true")
    parser.add_argument("--only", default="", help="comma-separated stage prefixes to run")
    parser.add_argument("--out", default="", help="write the results as JSON to this file")
    parser.add_argument("--bundle-out", default=None)
    args = parser.parse_args()
    if not args.lune or not os.path.exists(args.lune):
        sys.exit("error: lune executable not found (https://github.com/lune-org/lune/releases); pass --lune or set LUNE")

    bundle = build(args.src, args.bench)
    directory = tempfile.mkdtemp(prefix="vloader-bench-")
    path = args.bundle_out or os.path.join(directory, "bench.luau")
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(bundle)
    script_args = ["--", "animare=" + args.animare, "quick=%s" % ("1" if args.quick else "0"), "only=" + args.only, "out=" + args.out]
    try:
        proc = subprocess.run([args.lune, "run", path] + script_args)
    finally:
        if not args.bundle_out:
            shutil.rmtree(directory, ignore_errors=True)
    sys.exit(proc.returncode)


if __name__ == "__main__":
    main()
