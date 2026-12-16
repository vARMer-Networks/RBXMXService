# Zstandard test vectors

The `*.zst` files are the known-answer vectors from the **Animare²** project by Adiont
(<https://gitlab.com/adiont/iterum/animare-squared>, v1.0.2, `tests/fixtures/zstd/`), used under its MIT license
(`LICENSE-animare-squared.txt`). Their provenance is described in `SOURCE-animare-squared.md`: all but
`hand-rle-literals.zst` were written by libzstd 1.5.7 from deterministically generated data, so they contain no
third-party content.

They are used here to verify `src/Binary/Zstd.luau`, which was written independently from RFC 8878 (no Animare²
code was used). The expected output of each vector is recorded in `tests/Data/ZstdVectors.luau` as its decoded
size and an FNV-1a hash. Those values were produced by a *separate* decoder (python-zstandard) and cross-checked
against the SHA-256 manifest that ships with the vectors.
