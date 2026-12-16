# Zstandard known-answer vectors

Every `*.zst` file except `hand-rle-literals.zst` was written by the reference
Zstandard implementation, **libzstd 1.5.7**, through python-zstandard 0.25.0, by
`tools/make_zstd_vectors.py`. The inputs are generated deterministically by that
script (word lists, pseudo-random bytes, interleaved floats); no third-party data is
included. `MANIFEST.json` records, per vector, the length and SHA-256 of the
expected output and what the vector exercises.

`hand-rle-literals.zst` is built byte by byte by the same script from RFC 8878 (an
RLE literals section, which libzstd did not emit for the inputs tried) and was
decoded successfully by libzstd before being written.

`SHA256SUMS` lists the hash of every file as committed. Regenerating with another
libzstd version may produce different, equally valid frames.

libzstd is BSD-3-Clause / GPL-2.0 dual-licensed software; these files are its
*output* for inputs this project generated, and contain no libzstd code.
