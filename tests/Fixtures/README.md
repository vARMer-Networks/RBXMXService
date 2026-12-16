# Test fixtures

`models/<name>/binary.rbxm` and `models/<name>/xml.rbxmx` are the **same model
saved in both formats by Roblox Studio**. They come from the
[rojo-rbx/rbx-test-files](https://github.com/rojo-rbx/rbx-test-files) repository
(commit `59479fd`, MIT licensed - see `LICENSE-rbx-test-files.txt`), where each
model's own README states the Studio version that produced it.

They are used for two kinds of tests:

* RBXM parser tests - real chunk layouts, real LZ4 compression, real property
  types.
* Equivalence tests - the RBXM and RBXMX files of one model must decode to the
  same classes, hierarchy, property names and values.

Two fixtures from that repository (`unions`, `netassetref`) are left out to keep
this repository small. Handcrafted binary files used by the malformed-input
tests are built in code by `tests/Helpers/BinaryBuilder.luau`, not stored here.

## Zstandard

`zstd/` holds libzstd known-answer vectors taken from the Animare² project (MIT; see `zstd/README.md`), and
`zstd-models/` holds five of the Studio models above with every chunk re-compressed as a Zstandard frame by
libzstd (`tools/make-zstd-fixtures.py`).
