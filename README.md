# RBXMService | vLoader

> [!IMPORTANT]
> **Hold on,RBXMService is currently in Beta!** <br>
> Found any bugs or problems? [Open an issue here!](../../issues/new) <br>
> Contribute Directly with the Skidsphere via our [Discord Server](https://canary.discord.com/invite/EZvEf2WucJ).

A modular deserializer for Roblox model files in Luau, built with [Rojo](https://rojo.space). It reads both
**RBXMX** (XML) and **RBXM** (binary) models, turns them into Instances, and tells you, precisely, what it
could and could not reconstruct.

```lua
local vLoader = require(path.to.vLoader)

-- RBXMX text or RBXM bytes: the format is detected automatically
local instances, report = vLoader.load(modelData, {
	Debug = false,        -- print/warn detailed progress
	Strict = false,       -- true: abort on the first unsupported/invalid property
	WaitInterval = 10000, -- task.wait() every N instances (0 disables)
})

for _, instance in ipairs(instances) do
	instance.Parent = workspace
end
print(report.Format, report.Success, report.Statistics.InstancesCreated)
```

## Build

```bash
rojo build -o vLoader.rbxm      # package
rojo serve                      # live sync
```

## API

| Function | Result |
|---|---|
| `vLoader.load(data, options?)` | `{Instance}, report`. `data` is RBXMX text or RBXM bytes (detected). Raises a descriptive error for malformed input and (Strict only) for the first problem; instances already created are destroyed. |
| `vLoader.parse(data, options?)` | A description of the file; no Instances are created (see below). |
| `vLoader.validate(data, options?)` | `{Valid, Format, Errors, Warnings, UnsupportedTypes}`. Checks structure, every property value, SharedStrings and dangling references without creating Instances. Never raises. |
| `vLoader.loadXML(xml, options?)` / `vLoader.loadBinary(binary, options?)` | Same as `load`, but only accepts that format (the other format is rejected with a clear error). |
| `vLoader.parseXML(xml, options?)` / `vLoader.parseBinary(binary, options?)` | Same as `parse`, for one format. |
| `vLoader.detectFormat(data)` | `"binary"` when the data starts with the RBXM magic `<roblox!`, `"xml"` for other strings, `nil` for non-strings. |
| `vLoader.getVersion()` | `"1.2.0"` |
| `vLoader.createRegistry()` | A `TypeRegistry` of the built-in **RBXMX** handlers (see *Extending*). |
| `vLoader.createBinaryRegistry()` | A registry of the built-in **RBXM** type decoders (see *Extending*). |

`load`, `parse`, `validate` and `createRegistry` behave as before for RBXMX input.

`parse` returns `{Format, Version, Items, SharedStrings, Issues, ...}`. `Items` are
`{Class, Referent, Properties, Children}` for both formats. For **RBXMX** a property is
`{Name, Type, Text, Node}` and the result also has `Document` and `Root` (the XML tree), exactly as before.
For **RBXM** a property is `{Name, Type, TypeId, Value}` (or `Error` / `Unsupported` when it could not be
decoded) and the result also has `Header`, `Metadata` and `Chunks`. Binary properties are listed in PROP-chunk
order, not the order of an equivalent RBXMX file. For RBXM the returned `Items` are the document's own items: a
`Properties` list is built the first time it is read (and kept), so `parseBinary` on a very large file is cheap
and only pays for the items you inspect.

### Options

| Option | Default | Meaning |
|---|---|---|
| `Debug` | `false` | Detailed `print`/`warn` logging. Results and report are identical either way. |
| `Strict` | `false` | Abort on unsupported types, malformed values, unknown/read-only properties, unresolved references/SharedStrings, structural *errors* in a file and failed assignments. Warnings never abort. |
| `WaitInterval` | `10000` | Yield every N instances. `0` disables. |
| `Registry` | built-ins | Custom RBXMX `TypeRegistry` (e.g. from `createRegistry()` plus your handlers). |
| `BinaryRegistry` | built-ins | Custom RBXM decoder registry (from `createBinaryRegistry()`). |
| `Limits` | see *Security limits* | Overrides for the RBXM safety limits. |
| `XmlFastPath` | `true` | RBXMX only: read canonical files with the direct scanner (see *RBXMX fast path*). `false` always uses the generic XML parser. |
| `ScriptBuilder` | SourceMaker | `function(spec) -> Instance`, `spec = {source, type, runcontext}`. |
| `SourceMakerId` | `123068958552495` | Module id of Seraph's SourceMaker (see limitations). |
| `Services` | `{}` | Service overrides, e.g. `{InsertService = ...}`. |

### The report

```lua
{
	Success = true,   -- no Errors and no UnsupportedTypes
	Format = "binary",-- "xml" | "binary"
	Version = "0",    -- <roblox version="4"> for RBXMX, the header version for RBXM
	Statistics = { InstancesCreated, PropertiesAssigned, PropertiesSkipped, PropertiesFailed,
	               ReferencesResolved, ReferencesFailed, SharedStringsLoaded,
	               SharedStringsUnresolved, ClassesSubstituted },
	Warnings = {}, Errors = {}, UnsupportedTypes = {}, SkippedProperties = {},
}
```

Every entry has `Category`, `Message`/`Reason`, and where known `Class`, `Instance` (name),
`Referent`, `Property`, `Type`. Categories:

- **Errors**: `InvalidValue` (malformed value, type mismatch, bad enum number, malformed binary payload),
  `AssignmentFailed`, `UnresolvedReference`, `ReferenceAssignment`, `SharedStrings`, `MeshCreation`,
  `ScriptSource`, `MalformedProperty`/`MalformedItem`, and for RBXM files the structural categories below.
- **Warnings**: `UnknownProperty`, `ReadOnly` (common with files from other Roblox versions; fatal in Strict mode),
  `ClassSubstituted`, `MissingSource`, `MissingMesh`, `DuplicateReferent`, `Document`, and the RBXM
  warnings below.
- **SkippedProperties**: `Skipped` (explicit `false` entry in `PropertyMap`) and `UnsupportedFormat`
  (undocumented binary blobs that actually contain data).
- **UnsupportedTypes**: serialized types with no handler/decoder, including RBXM types that are recognised but
  deliberately not decoded.

`Success = true` means nothing went wrong, not that nothing was skipped; read `SkippedProperties`.

## RBXM (binary) support

The binary format is decoded by its own subsystem (`src/Binary`) and converges with RBXMX in a
format-independent document before the shared loader runs. **Nothing converts RBXM to XML and the loader does
not know which format it is reading.**

```
RBXMX text --> XML Parser --> XML Document Adapter ----+
                                                       +--> normalized document --> Loader
RBXM bytes --> ChunkReader --> Parser --> TypeDecoder  |       |
               (framing, LZ4)  (chunks)   (values)     |       +--> InstanceFactory, PropertyAssigner
                                  --> Binary Document Adapter -+    ReferenceResolver, Diagnostics
```

Both adapters produce items shaped `{Class, Referent, Properties = {...}, Children = {...}}`. A property
record carries `Name` and `Type` plus either the XML `Node` (decoded by the `TypeRegistry` handlers, so custom
handlers keep working unchanged) or an already decoded binary `Value`. `PropertyAssigner`, `InstanceFactory`,
`ReferenceResolver`, `Context`, `PropertyMap` and the diagnostics are shared; there is one copy of each.
Both formats build their Roblox values through `Serialization/Values`, so validation rules and error messages
for a given type are identical.

### Chunks

| Chunk | Handling |
|---|---|
| header | Magic, signature, version (only `0`), class/instance counts (checked against the file and the limits), reserved bytes (warning if non-zero). |
| `META` | Decoded and exposed as `Metadata` by `parse`; not applied to the Instances. |
| `SSTR` | Decoded into `Context.SharedStrings` (the same mechanism as RBXMX). Does not have to precede `PROP` chunks. |
| `INST` | Class IDs, names, referents, service flag. |
| `PROP` | One property of all instances of a class. Decoded by the type decoders below. |
| `PRNT` | Parent/child pairs; the hierarchy is rebuilt without creating Instances. |
| `END` | Must be uncompressed and contain `</roblox>`. |
| `SIGN` | Recognised, ignored (warning). |
| anything else | Skipped with an `UnsupportedChunk` warning; never interpreted as properties. |

**Compression:** LZ4 block and Zstandard (RFC 8878) chunks are both decoded by pure-Luau decoders
(`Binary/Compression.luau`, `Binary/Zstd.luau`); Studio-published places use Zstandard. The Zstandard decoder
covers everything an encoder without a dictionary produces (multiple and skippable frames; raw, RLE and
compressed blocks; Huffman literals with 1 or 4 streams and table reuse; FSE sequences in all four modes;
repeat offsets). It rejects dictionaries and does not verify the optional content checksum. Compressed and
declared sizes are validated, the output cannot exceed the declared size, impossible expansion ratios are
rejected before allocating, a frame announcing more content than the chunk declares is rejected before
allocating, and a payload that does not decompress to exactly the declared size is rejected.

### Property types

Decoded types and how they reach the assigner (binary type IDs follow the
[rbx-dom format description](https://github.com/rojo-rbx/rbx-dom/blob/master/docs/binary.md)):

| ID | Type | ID | Type |
|---|---|---|---|
| 0x01 | String (also BinaryString, ProtectedString, ContentId, Tags) | 0x14 | Vector3int16 |
| 0x02 | bool | 0x15 | NumberSequence |
| 0x03 | int | 0x16 | ColorSequence |
| 0x04 | float | 0x17 | NumberRange |
| 0x05 | double | 0x18 | Rect |
| 0x06 | UDim | 0x19 | PhysicalProperties (including AcousticAbsorption) |
| 0x07 | UDim2 | 0x1A | Color3uint8 |
| 0x08 | Ray | 0x1B | int64 |
| 0x09 | Faces | 0x1C | SharedString (resolved through `Context.SharedStrings`) |
| 0x0A | Axes | 0x1E | OptionalCoordinateFrame |
| 0x0B | BrickColor | 0x20 | Font |
| 0x0C | Color3 | 0x21 | SecurityCapabilities |
| 0x0D | Vector2 | 0x22 | Content |
| 0x0E | Vector3 | 0x12 | Enum (a deferred token, resolved against the live property like RBXMX `token`) |
| 0x10 | CFrame (explicit and the 24 special rotation IDs) | 0x13 | Referent (a reference marker, resolved by `ReferenceResolver`) |

Recognised but **not decoded** (reported as `UnsupportedType` unless the property is skipped by name):
`Bytecode` (0x1D, precompiled bytecode is never loaded), `UniqueId` (0x1F), `AssetContentMap` (0x23). A type ID
the loader does not know is reported as `unknown binary property type 0xNN` and is never guessed. The binary
format has no `Vector2int16`, so there is nothing to decode for it.

The vocabulary used in reports and this document:

- **decoded**: the bytes were read into a value (`parse` shows it).
- **assigned**: the value was set on an Instance (`Statistics.PropertiesAssigned`).
- **skipped**: intentionally not assigned by `PropertyMap` (`SkippedProperties`, with a reason).
- **unsupported**: no decoder/handler exists (`UnsupportedTypes`).
- **malformed**: the data is damaged or invalid (`InvalidValue`, or a structural error below).

### Structural problems

Fatal (the file cannot be read; `load` raises, `validate` returns `Valid = false`):
`InvalidHeader`, `UnsupportedVersion`, `Truncated`, `InvalidChunk` (including lengths that exceed the file),
`Decompression`, `UnsupportedCompression`, `LimitExceeded`, `InvalidClassId` / `DuplicateReferent` /
`InvalidReferent` in `INST`, malformed `INST`/`PRNT`.

Reported and loading continues (errors count as failures; Strict aborts): `InvalidClassId` (a `PROP` for an
unknown class is ignored), `InvalidReferent` / `MissingParent` / `DuplicateParent` (in `PRNT`; an orphan becomes a
root), `HierarchyCycle` (the instances in a cycle are not loaded), `HeaderMismatch`, `MissingChunk`,
`DuplicateChunk`, `DuplicateProperty`, `MalformedChunk` (`META`/`SSTR`), and per property `InvalidValue` for a
truncated or invalid column. Warnings: `UnsupportedChunk`, `TrailingData`.

### Security limits

RBXM input is untrusted. These limits are enforced before memory is allocated and can be changed with
`options.Limits` (unknown names and non-positive values raise an error):

| Limit | Default |
|---|---|
| `MaxInputSize` | 256 MiB |
| `MaxDecompressedSize` (all chunks) | 512 MiB |
| `MaxChunkSize` (one chunk, decompressed) | 256 MiB |
| `MaxChunks` | 500,000 |
| `MaxInstances` | 5,000,000 |
| `MaxProperties` (values, instances x properties) | 50,000,000 |
| `MaxStringSize` | 64 MiB |
| `MaxDepth` (hierarchy) | 4,096 |

Every read is bounds-checked, counts are checked against the bytes that remain, and hierarchy building,
description and instance construction are iterative, so deeply nested input cannot exhaust the stack. This also
applies to RBXMX.

### Validation

`validate()` runs the same detection, parsing, decompression and limits as `load()` and decodes every property
value, but creates no Instances. It reports structural errors, malformed values, references to unknown
referents, unresolved SharedStrings and unsupported types (the latter make `Valid` false only in Strict mode).

## Architecture

```
src/
  init.luau                       public API
  Core/
    Loader.luau                   pipeline: Document -> build tree -> resolve references -> report
    Context.luau                  per-load state (options, limits, diagnostics, references, SharedStrings, registries, services)
    Document.luau                 format detection + normalized-document helpers; powers parse()
    InstanceFactory.luau          Instance creation: scripts, Terrain, MeshPart, unknown-class fallback
    ReferenceResolver.luau        two-phase Ref handling
    PropertyAssigner.luau         map -> decode -> adapt -> assign -> classify failure
  XML/        Parser, Node, Entities, Document (adapter)       no Roblox dependency
  Binary/
    Reader.luau                   bounds-checked buffer reader, interleaved/zig-zag/float/referent arrays
    Compression.luau              chunk decompression front end (LZ4 block decoder, routes Zstandard frames)
    Zstd.luau                     Zstandard (RFC 8878) decoder
    ChunkReader.luau              header + chunk framing + decompression
    Parser.luau                   META / SSTR / INST / PROP / PRNT decoding into a raw record
    TypeDecoder.luau              binary property type decoders + registry
    Document.luau                 adapter: raw record -> normalized document (hierarchy, referents)
  Serialization/
    PropertyParser                XML handlers or already decoded binary values -> (status, value)
    Values                        shared construction/validation of Roblox values for both formats
    ContentParser, EnumParser, SharedStrings, BinaryString, Base64
  Properties/
    TypeRegistry                  register/get handlers; NoValue / deferred / reference markers
    PropertyMap                   renames + the explicit `false` skip sentinel + skip reasons
    TypeHandlers/                 Primitive, Vector, CFrame, Color, Sequence, Geometry, Miscellaneous
  Utilities/  Diagnostics, Fields, Limits
tests/        Specs/, Framework, Mock/RobloxMock, Helpers/, Fixtures/ (Studio files), Data/
tools/        run-tests.py, bench-lune.py (+ bench/), gen-xml-baseline.py, gen-lz4-vectors.py, make-zstd-fixtures.py
```

Decisions worth knowing:

- **Dependency injection through `Context`.** Handlers and modules receive the context; nothing keeps global
  state. No module requires one "above" it, so there are no cycles.
- **Enums come from the live instance.** A `token` (RBXMX) or Enum (RBXM) value is deferred; at assignment time
  the property's current value says which enum it belongs to. Nothing assumes "token 0" means one enum.
  (`CollisionFidelity`/`RenderFidelity` are resolved directly because the MeshPart does not exist yet.)
- **Content is converted at the last moment.** The parser yields a descriptor; the assigner checks whether
  the target property currently holds a `string` or a `Content` and converts accordingly. A legacy `MeshId`
  stored by RBXM as a plain string still takes the MeshPart creation path.
- **Results are explicit:** a value, `nil, "reason"` (malformed), or `TypeRegistry.NoValue` (valid but
  nothing to assign). Nothing is guessed into a default.
- **References are never resolved during parsing or construction.** Binary referents become the same reference
  markers RBXMX produces and are resolved by `ReferenceResolver` after the whole tree exists.
- **String-like binary types are not distinguishable.** RBXM stores String, BinaryString, ProtectedString and
  ContentId with one type ID, so they are decoded as `String`; `Tags` is recognised by name.

### RBXMX fast path

Canonical RBXMX (the way Studio writes it) is read by `XML/Scanner` instead of building a DOM: it walks the
`<Item>`/`<Properties>` structure with anchored pattern matches and decodes `string`, `ProtectedString`,
`BinaryString`, `bool`, `int`, `int64`, `float`, `double`, `token`, `Ref`, `Color3uint8`, `Vector2`, `Vector3` and
`CoordinateFrame` values straight from the text. It is an optimization, never a different parser:

- It only accepts input it has matched against an explicit well-formed shape. Anything else (a comment, an
  unexpected element, single-quoted attributes, a malformed body...) makes it decline and the generic parser runs,
  so malformed files fail with the same errors as before.
- A property of any other type, or whose text does not decode cleanly, is passed to the generic parser as a
  small slice and the registered handler decodes it (same results and messages).
- It is bypassed when you pass a custom `Registry` (custom handlers expect XML nodes), when `XmlFastPath = false`,
  and by `parse`/`parseXML`, which return the XML tree.

`Specs/Scanner.spec` checks every Studio fixture, the declined forms and a mutation fuzz whose invariant is
"if the scanner accepts a document, the generic parser accepts it and decodes the same values".

### Performance notes

- **Binary properties stay columnar.** A PROP chunk is decoded into one array per property; an item's property
  records are created when it is read, share their column's constant fields (`Name`, `Type`, `TypeId`) through a
  metatable, and the loader drops them as soon as the instance is built. Memory therefore follows the number of
  *values*, not one table per value.
- **Per-value work is cached by what is constant.** Enum tokens are shared markers (one per number); the enum
  type of a property is read once per class/property and each enum is indexed once (`GetEnumItems()` allocates
  on every call); `PropertyMap.resolve` is memoized. These caches hold engine facts, not load state; the ones
  keyed by names/numbers that come from a file are bounded.
- **The assigner does no per-property allocation on the success path**: diagnostics copy what they need from the
  shared per-item `info` table, and `pcall` targets are static functions rather than fresh closures.
- **The XML parser** shares frozen empty `attrs`/`children` tables, never creates formatting whitespace after an
  element child, and reads names/whitespace with pattern matches. The resulting DOM and error messages are
  unchanged (`Specs/XmlParser.spec`).

### Extending

```lua
-- RBXMX: a handler receives the XML node
local registry = vLoader.createRegistry()
registry:register("MyType", function(node, ctx, info)
	-- `node` is an XML node: node.tag, node.attrs, node.children
	return value               -- or: return nil, "what is wrong"
end)
vLoader.load(xml, { Registry = registry })

-- RBXM: a decoder reads a whole column (one value per instance of the class)
local binary = vLoader.createBinaryRegistry()
binary:register(0x7E, "MyType", function(reader, count)
	local values = {}
	for i = 1, count do values[i] = reader:u32() end
	return values              -- optional second result: { [index] = "message" } for bad values
end)
vLoader.load(rbxm, { BinaryRegistry = binary })
```

New property renames/skips: `vLoader.PropertyMap.register("serializedName", "ApiName")` or
`register("name", false, "reason", isUndocumentedFormat)`.

## Supported RBXMX types

`string`, `ProtectedString`, `BinaryString`, `SharedString`, `bool`, `float`, `double`, `int`, `int64`,
`token`, `BrickColor`, `Ref`, `Content`, `ContentId`, `Vector2/3`, `Vector2int16`, `Vector3int16`,
`CFrame`/`CoordinateFrame`, `OptionalCoordinateFrame`, `Color3`, `Color3uint8`, `UDim`, `UDim2`, `Rect`/`Rect2D`,
`Ray`, `Faces`, `Axes`, `NumberSequence`, `ColorSequence`, `NumberRange`, `PhysicalProperties`
(including `AcousticAbsorption` when present), `Font`, `SecurityCapabilities` (parsed; Roblox does not let
normal scripts write it).

## Testing

```bash
python3 tools/run-tests.py                 # uses `luau` from PATH or $LUAU
python3 tools/run-tests.py --luau ~/bin/luau --filter "binary"
```

Needs Python 3 and the standalone [Luau CLI](https://github.com/luau-lang/luau/releases) (the `luau` binary).
The runner bundles `src/` and `tests/` into one chunk that reproduces the ModuleScript hierarchy Rojo creates,
embeds the fixtures, and runs everything against `tests/Mock/RobloxMock.luau`, a small stand-in for the
engine (datatypes, enums and a schema-driven `Instance` with engine-style error messages). It exits non-zero if
any test fails. No Roblox Studio is involved.

What the suite covers:

- **Real Studio files.** `tests/Fixtures/models/*` holds 51 models saved by Roblox Studio **in both formats**
  (from [rojo-rbx/rbx-test-files](https://github.com/rojo-rbx/rbx-test-files), MIT; see
  `tests/Fixtures/README.md`). Every `.rbxm` is parsed, and each pair must decode to the same classes,
  hierarchy, property names and values, and must reconstruct the same Instance tree through the shared loader.
  One pair differs by design: the two `default-inserted-part` files were saved from separate insertions.
- **Handcrafted binary files** (`tests/Helpers/BinaryBuilder.luau`): every chunk type, compressed and
  uncompressed chunks, forward/backward references, SharedStrings, unknown chunks and property types, invalid
  headers, truncated data, invalid chunk sizes, referents and class IDs, corrupt compression, cycles, the limits,
  a 30,000-level hierarchy, plus truncation and bit-flip fuzzing of the real files.
- **LZ4** against vectors produced by the reference `lz4` library (`tools/gen-lz4-vectors.py`).
- **Zstandard** against 47 libzstd frames (provenance and license: `tests/Fixtures/zstd/README.md`), truncation and
  bit-flip fuzzing, and Studio models re-compressed as Zstandard (`tools/make-zstd-fixtures.py`).
- **RBXMX behaviour.** `Specs/Xml.spec` uses only the original API and passes both on this code and on the
  pre-RBXM code. `Specs/XmlBaseline.spec` compares how every XML fixture loads (instance tree, values,
  statistics, diagnostics) with a fingerprint recorded from the **original loader**
  (`tools/gen-xml-baseline.py`); the only intended change is `AcousticAbsorption` support.
- **Integration**: strict and non-strict behaviour, `ScriptBuilder` (scripts are never executed),
  Terrain reuse, MeshPart creation, the public API, and `validate()` creating no Instances.

## Benchmarks

`python3 tools/bench-lune.py --lune <path to lune>` runs vLoader under [Lune](https://github.com/lune-org/lune) on
Lune's rbx-dom objects, mirroring the stages and method of Animare²'s own benchmark so the two can be compared
on the same engine and inputs. Results and caveats: `docs/BENCHMARKS.md`. These are Lune timings, not Roblox
Studio measurements.

## Limitations

- **Zstandard dictionaries are not supported** (such a frame is rejected) and the optional Zstandard content
  checksum is skipped rather than verified. Everything else a dictionary-less encoder emits decodes; this is
  checked against 47 known-answer frames written by libzstd (`tests/Fixtures/zstd`) and against Studio's own models
  re-compressed with libzstd (`tests/Fixtures/zstd-models`). No Studio-written Zstandard file was available.
- **`Bytecode`, `UniqueId` and `AssetContentMap` binary properties are not decoded.** Bytecode is never
  loaded; the others are not assignable from scripts.
- **64-bit integers beyond +/-2^53** cannot be held exactly by a Luau number and are reported as malformed
  values rather than rounded.
- **CFrames with non-finite components** (Studio does write `INF`/`NAN` in some files) are rejected, in both
  formats, with `<X> must be finite`.
- **Object-backed Content** (`Content.fromObject`, e.g. EditableImage) cannot be rebuilt and is reported as an
  invalid value.
- **Undocumented formats.** `AttributesSerialize` (Attributes) is not decoded. Non-empty blobs are
  reported in `SkippedProperties` (and silently ignored when empty).

### CSG / PartOperation support

`UnionOperation`, `IntersectOperation`, and `NegateOperation` reconstruction is handled by
`Core/CsgReconstructor`, `Serialization/PartOperationAsset`, and `Serialization/CsgInspector`:

- **Embedded payloads & fallback:** reads `ChildData`, `ChildData2`, and `AssetData` (via the
  existing `PropertyParser` / `SharedStrings` path for both RBXMX and RBXM). Candidates are
  checked in deterministic priority order; header recognition is separated from full document
  validation so a corrupted candidate logs `CsgCandidateRejected` and falls through to the next
  candidate. Embedded scripts are always created inert (`Source` is never assigned or executed).
- **`PartOperationAsset` envelope decoding:** `Serialization/PartOperationAsset` decodes both
  embedded `AssetData` and cloud-fetched payloads with `Core/Document.read`, extracting
  `ChildData` / `ChildData2` (and optional mesh/physics metadata) from a `PartOperationAsset`
  root without assuming undocumented binary wrapper offsets. Direct constituent RBXM/RBXMX
  documents are also accepted when no `PartOperationAsset` item is present.
- **Boolean hierarchy:** recursively reconstructs nested operations (including constituent
  `BasePart`s inside `Model`/`Folder` containers). Reconstructed `NegateOperation`s stash their
  positive solid for the parent's `SubtractAsync` (Studio rejects `NegateOperation` instances
  directly with `error -4`). `rbxNegated`-tagged parts are also subtracted.
- **Geometry transfer:** uses `GeometryService` (`IntersectAsync`, `UnionAsync`, `SubtractAsync`,
  `SplitApart = false`) and `PartOperation:SubstituteGeometry` to preserve identity, `CFrame`,
  `PivotOffset`, `Name`, `Parent`, attributes, tags, and children, restoring outer nonuniform
  `Size` afterward. Note: Studio does not update the read-only `TriangleCount` property after
  `SubstituteGeometry`.
- **Format inspection:** `Serialization/CsgInspector` classifies `MeshData`/`MeshData2`
  (`CSGMDL` v2/v4 with the 31-byte XOR cycle via in-place `buffer`, `CSGMDL` v8 without assuming
  legacy XOR, and `CSGK` keys) and `PhysicsData`/`PhysicalConfigData` (`CSGPHS` v0/`BLOCK`,
  v3/v5/v6/v7, and v8 Zstd via `Binary/Zstd` when `Debug = true`). Unsupported versions are
  reported cleanly and never assigned to Roblox properties.
- **Cloud-backed `AssetId` (optional):** `AssetId` is consumed by `CsgReconstructor` on
  `PartOperation`s (never assigned as an ordinary Instance property, so Strict mode works).
  When no local candidates exist, `options.Services.AssetFetcher` is called as
  `fetcher(assetId, maxSize)` or `fetcher:FetchPartOperationAssetAsync(assetId, maxSize)` and
  must return a non-empty RBXM/RBXMX string within `MaxCloudAssetSize` (or `nil`).
- **Defensive limits (`options.Limits`):** `MaxCsgDepth` (16), `MaxCsgParts` (512 actual
  constituent `BasePart`s including descendants of `Model`/`Folder` containers, enforced during
  nested loading), `MaxCsgOperations` (512), `MaxCsgPayloadSize` (32 MB), and
  `MaxCloudAssetSize` (32 MB).
- **Limitations:** requires `GeometryService` CSG APIs and `PartOperation:SubstituteGeometry`
  at runtime. No built-in network endpoint is assumed for `PartOperationAsset`.
  `tests/Specs/Csg.spec.luau` uses a mock `GeometryService` for orchestration only; real
  geometry/collision correctness requires Roblox Studio verification.
- **Script Source needs SourceMaker or plugin permissions.** `Script.Source` is not writable by normal
  scripts. As in the original, scripts are created through `require(123068958552495)` (SourceMaker by Seraph),
  falling back to direct assignment (works in plugins). If neither works the script is still created
  empty and a `ScriptSource` error is reported. Provide your own via `options.ScriptBuilder`.
- **MeshPart geometry comes from `InsertService:CreateMeshPartAsync`**, which needs network/asset access and
  permission for the asset. Failure is reported (`MeshCreation`) and an empty MeshPart is kept.
- `Color3uint8` per-channel `<R>/<G>/<B>` values are interpreted as bytes (0-255); Roblox does not document this
  form, and packed integers are the common case.
- Services such as `Workspace`/`Lighting` cannot be created: they become Folders (only `Terrain` maps onto
  the existing instance). Classes that no longer exist are substituted the same way, with a warning.
- Model/part pivot properties serialized under internal names (e.g. `WorldPivotData`) are not remapped; they
  are reported as unknown properties.
- `Capabilities`, `UniqueId`, `SourceAssetId` and similar engine-owned properties are skipped by design
  (each skip is listed with a reason).
- `META` metadata is exposed by `parse` but not applied to the loaded Instances.
- **The binary format description is ambiguous in two places; the code follows Studio's files.** The `Faces`
  bit order (bit 0 is Right, verified against Studio's `faces` model) and the `Content` source-type encoding
  (zig-zag integers, as rbx-dom reads them, verified against Studio's `content-mixed` model).
- **Verification status.** All tests run under the Luau CLI against a mock engine, using real Studio files as
  data. **Nothing has been run inside Roblox Studio against the real engine.** The following still need
  verification there: property assignment failure wording and classification, `Content` assignment to real
  `Content`-typed properties, `PhysicalProperties.new` with `AcousticAbsorption`, `Instance.new` failures for
  services and deprecated classes, `CreateMeshPartAsync`, the SourceMaker path, and performance on very large
  places (a 7.9 MB, 60,950-instance published place parsed in about 2 s under the CLI; that is not a Studio
  measurement).
---
Licensed under the [MIT](LICENSE).
