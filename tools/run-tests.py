#!/usr/bin/env python3
"""Runs the vLoader test suite with the standalone Luau CLI.

The library uses Roblox-style requires (`script.Parent.Core.Loader`), so this
script bundles `src/` (as the ModuleScript `vLoader`) and `tests/` (as the
folder `Tests`) into one Luau chunk that rebuilds that hierarchy, embeds the
binary fixtures, and runs tests/Main.luau against the Roblox mock in
tests/Mock. No Roblox Studio is involved.

    python3 tools/run-tests.py                       # luau from PATH / $LUAU
    python3 tools/run-tests.py --luau ~/bin/luau
    python3 tools/run-tests.py --filter "binary"     # substring of a test name
    python3 tools/run-tests.py --bundle-out /tmp/b.luau

Exit status is 0 only when every selected test passed.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKIP_SUFFIXES = (".server.luau", ".client.luau", ".server.lua", ".client.lua")


def luau_string(data: bytes) -> str:
    out = ['"']
    for byte in data:
        if byte == 0x22 or byte == 0x5C or byte < 32 or byte > 126:
            out.append("\\%03d" % byte)
        else:
            out.append(chr(byte))
    out.append('"')
    return "".join(out)


class Node:
    def __init__(self, name, kind, source=None, path=None):
        self.name, self.kind, self.source, self.path = name, kind, source, path
        self.children = []


def module_name(filename):
    for suffix in (".luau", ".lua"):
        if filename.endswith(suffix):
            return filename[: -len(suffix)]
    return None


def scan(directory, name, skip_dirs=()):
    """Rojo semantics: a directory with init.luau becomes that ModuleScript."""
    entries = sorted(os.listdir(directory))
    init = next((e for e in entries if e in ("init.luau", "init.lua")), None)
    if init:
        path = os.path.join(directory, init)
        node = Node(name, "ModuleScript", open(path, encoding="utf-8").read(), path)
    else:
        node = Node(name, "Folder")
    for entry in entries:
        full = os.path.join(directory, entry)
        if entry == init or entry.endswith(SKIP_SUFFIXES):
            continue
        if os.path.isdir(full):
            if entry in skip_dirs:
                continue
            node.children.append(scan(full, entry))
        else:
            mod = module_name(entry)
            if mod:
                node.children.append(Node(mod, "ModuleScript", open(full, encoding="utf-8").read(), full))
    return node


def fixture_source(fixtures_dir):
    items = []
    for dirpath, _, files in sorted(os.walk(fixtures_dir)):
        for f in sorted(files):
            if f.endswith((".rbxm", ".rbxmx", ".zst")):
                rel = os.path.relpath(os.path.join(dirpath, f), fixtures_dir).replace(os.sep, "/")
                items.append('\t[%s] = %s,' % (luau_string(rel.encode()), luau_string(open(os.path.join(dirpath, f), "rb").read())))
    return "return {\n" + "\n".join(items) + "\n}\n"


PRELUDE = r'''--!nonstrict
local __nodes = {}
local __sources = {}
local __loaded = {}
local __loading = {}
local NodeMT = {}
NodeMT.__index = function(self, key)
	if key == "GetChildren" then
		return function(node)
			local list = {}
			for _, child in ipairs(rawget(node, "_ordered")) do table.insert(list, child) end
			return list
		end
	end
	local child = rawget(self, "_children")[key]
	if child == nil then
		error(("%s is not a valid member of %s"):format(tostring(key), rawget(self, "Name")), 2)
	end
	return child
end
local function __node(id, name, class, parentId)
	local node = setmetatable({ Name = name, ClassName = class, _children = {}, _ordered = {}, _id = id }, NodeMT)
	__nodes[id] = node
	if parentId then
		local parent = __nodes[parentId]
		rawset(node, "Parent", parent)
		rawget(parent, "_children")[name] = node
		table.insert(rawget(parent, "_ordered"), node)
	end
end
local function __require(target)
	if type(target) ~= "table" then
		error("cannot require " .. tostring(target) .. " in the test environment (no asset loading)", 2)
	end
	local id = rawget(target, "_id")
	if __loaded[id] ~= nil then
		return __loaded[id][1]
	end
	if __loading[id] then
		error("cyclic require of " .. rawget(target, "Name"), 2)
	end
	__loading[id] = true
	local result = __sources[id](target)
	__loading[id] = nil
	__loaded[id] = { result }
	return result
end
require = __require
'''


def build_bundle(filter_text, dump_baseline=False):
    src = scan(os.path.join(ROOT, "src"), "vLoader")
    tests = scan(os.path.join(ROOT, "tests"), "Tests", skip_dirs=("Fixtures",))
    fixtures = Node("FixtureData", "ModuleScript", fixture_source(os.path.join(ROOT, "tests", "Fixtures")), "tests/Fixtures")
    tests.children.append(fixtures)
    game = Node("Game", "Folder")
    game.children = [src, tests]

    lines = PRELUDE.split("\n")
    mapping = []  # (first_line, last_line, label)
    defs, bodies = [], []
    counter = [0]

    def assign(node, parent_id):
        counter[0] += 1
        node.id = counter[0]
        defs.append('__node(%d, %s, %s, %s)' % (node.id, luau_string(node.name.encode()), luau_string(node.kind.encode()), parent_id or "nil"))
        for child in node.children:
            assign(child, node.id)

    assign(game, None)
    lines.extend(defs)

    def emit(node):
        if node.source is not None:
            lines.append("__sources[%d] = function(script)" % node.id)
            start = len(lines) + 1
            body = node.source.split("\n")
            lines.extend(body)
            mapping.append((start, start + len(body) - 1, os.path.relpath(node.path, ROOT) if node.path else node.name))
            lines.append("end")
        for child in node.children:
            emit(child)

    emit(game)
    main = next(c for c in tests.children if c.name == "Main")
    lines.append("__FILTER = %s" % (luau_string(filter_text.encode()) if filter_text else "nil"))
    lines.append("__DUMP_BASELINE = %s" % ("true" if dump_baseline else "nil"))
    lines.append("local __ok = __require(__nodes[%d])" % main.id)
    lines.append("if not __ok then error('tests failed', 0) end")
    return "\n".join(lines) + "\n", mapping


def remap(text, bundle_path, mapping):
    pattern = re.compile(re.escape(os.path.basename(bundle_path)) + r"[^\s:]*:(\d+)")
    def repl(m):
        line = int(m.group(1))
        for first, last, label in mapping:
            if first <= line <= last:
                return "%s:%d" % (label, line - first + 1)
        return m.group(0)
    return pattern.sub(repl, text)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--luau", default=os.environ.get("LUAU") or shutil.which("luau"), help="path to the luau executable")
    parser.add_argument("--filter", default="", help="only run tests whose name contains this text")
    parser.add_argument("--dump-baseline", action="store_true", help="print XML fixture fingerprints (used by tools/gen-xml-baseline.py)")
    parser.add_argument("--bundle-out", default=None, help="keep the generated bundle at this path")
    args = parser.parse_args()
    if not args.luau or not os.path.exists(args.luau):
        sys.exit("error: luau executable not found; install it from https://github.com/luau-lang/luau/releases and pass --luau or set LUAU")

    bundle, mapping = build_bundle(args.filter, args.dump_baseline)
    directory = tempfile.mkdtemp(prefix="vloader-tests-")
    path = args.bundle_out or os.path.join(directory, "bundle.luau")
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(bundle)
    try:
        proc = subprocess.run([args.luau, path], capture_output=True, text=True)
    finally:
        if not args.bundle_out:
            shutil.rmtree(directory, ignore_errors=True)
    output = remap(proc.stdout + proc.stderr, path, mapping)
    sys.stdout.write(output)
    summary = re.search(r"VLOADER-TEST-SUMMARY passed=(\d+) failed=(\d+) skipped=(\d+)", output)
    if not summary:
        print("error: the test run did not finish (see output above)", file=sys.stderr)
        sys.exit(2)
    sys.exit(0 if int(summary.group(2)) == 0 and proc.returncode == 0 else 1)


if __name__ == "__main__":
    main()
