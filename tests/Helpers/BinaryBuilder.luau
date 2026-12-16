--!nonstrict
-- Builds RBXM bytes for tests. Used for malformed-input and edge-case tests;
-- format coverage against real files comes from tests/Fixtures (Studio output).
-- Every encoder follows docs/binary.md of rojo-rbx/rbx-dom.

local B = {}

function B.u8(n) return string.char(n) end
function B.u16(n) return string.pack("<I2", n) end
function B.u32(n) return string.pack("<I4", n) end
function B.i32(n) return string.pack("<i4", n) end
function B.f32(n) return string.pack("<f", n) end
function B.string(s) return B.u32(#s) .. s end

-- Byte-interleaves big-endian words of `width` bytes.
local function interleave(words: {number}, width: number): string
	local count = #words
	local out = {}
	for i = 1, count do
		local word = words[i]
		for j = 0, width - 1 do
			local shift = (width - 1 - j) * 8
			local byte = math.floor(word / 2 ^ shift) % 256
			out[j * count + i] = string.char(byte)
		end
	end
	return table.concat(out)
end

function B.interleaveU32(values) return interleave(values, 4) end

local function zigzag32(n: number): number
	if n >= 0 then return n * 2 end
	return -n * 2 - 1
end

function B.interleaveI32(values)
	local words = {}
	for i, n in ipairs(values) do words[i] = zigzag32(n) end
	return interleave(words, 4)
end

-- Delta + zig-zag + interleave
function B.referents(values)
	local deltas, last = {}, 0
	for i, n in ipairs(values) do
		deltas[i] = n - last
		last = n
	end
	return B.interleaveI32(deltas)
end

function B.interleaveF32(values)
	local words = {}
	for i, x in ipairs(values) do
		local bits = string.unpack("<I4", string.pack("<f", x))
		words[i] = bit32.bor(bit32.lshift(bits, 1), bit32.rshift(bits, 31))
	end
	return interleave(words, 4)
end

-- int64 zig-zag + interleave (small magnitudes only; used for tests)
function B.interleaveI64(values)
	local words = {}
	for i, n in ipairs(values) do
		words[i] = n
	end
	local out, count = {}, #values
	for i, n in ipairs(values) do
		local z = n >= 0 and n * 2 or -n * 2 - 1
		local hi, lo = math.floor(z / 4294967296), z % 4294967296
		local bytes = {
			math.floor(hi / 16777216) % 256, math.floor(hi / 65536) % 256, math.floor(hi / 256) % 256, hi % 256,
			math.floor(lo / 16777216) % 256, math.floor(lo / 65536) % 256, math.floor(lo / 256) % 256, lo % 256,
		}
		for j = 0, 7 do out[j * count + i] = string.char(bytes[j + 1]) end
	end
	return table.concat(out)
end

----------------------------------------------------------------------
-- LZ4 (block format) helpers
----------------------------------------------------------------------

-- A valid LZ4 block holding only literals (one sequence, no match).
function B.lz4Literals(data: string): string
	local length = #data
	local token, extra
	if length >= 15 then
		token = 15 * 16
		local rest = length - 15
		local parts = {}
		while rest >= 255 do
			table.insert(parts, "\255")
			rest -= 255
		end
		table.insert(parts, string.char(rest))
		extra = table.concat(parts)
	else
		token = length * 16
		extra = ""
	end
	return string.char(token) .. extra .. data
end

----------------------------------------------------------------------
-- File and chunk framing
----------------------------------------------------------------------

-- opts: Version, Reserved (8 bytes), Magic, Signature
function B.header(classCount: number, instanceCount: number, opts)
	opts = opts or {}
	return (opts.Magic or "<roblox!")
		.. (opts.Signature or "\137\255\13\10\26\10")
		.. B.u16(opts.Version or 0)
		.. B.i32(classCount)
		.. B.i32(instanceCount)
		.. (opts.Reserved or string.rep("\0", 8))
end

-- opts.Compress = "lz4" stores the payload as an LZ4 literal block;
-- opts.CompressedPayload / opts.CompressedLength / opts.UncompressedLength
-- override what is written (to build malformed chunks); opts.Reserved is a u32.
function B.chunk(name: string, payload: string, opts)
	opts = opts or {}
	name = name .. string.rep("\0", 4 - #name)
	local compressed = 0
	local data = payload
	if opts.Compress == "lz4" then
		data = opts.CompressedPayload or B.lz4Literals(payload)
		compressed = opts.CompressedLength or #data
	elseif opts.CompressedPayload then
		data = opts.CompressedPayload
		compressed = opts.CompressedLength or #data
	elseif opts.CompressedLength then
		compressed = opts.CompressedLength
	end
	return name .. B.u32(compressed) .. B.u32(opts.UncompressedLength or #payload) .. B.u32(opts.Reserved or 0) .. data
end

function B.endChunk()
	return B.chunk("END", "</roblox>")
end

----------------------------------------------------------------------
-- Chunk payloads
----------------------------------------------------------------------

function B.meta(entries)
	local parts = { B.u32(#entries) }
	for _, entry in ipairs(entries) do
		table.insert(parts, B.string(entry[1]))
		table.insert(parts, B.string(entry[2]))
	end
	return table.concat(parts)
end

function B.sstr(strings, version)
	local parts = { B.u32(version or 0), B.u32(#strings) }
	for _, s in ipairs(strings) do
		table.insert(parts, string.rep("\0", 16))
		table.insert(parts, B.string(s))
	end
	return table.concat(parts)
end

function B.inst(classId: number, className: string, referents, service: boolean?)
	local parts = { B.u32(classId), B.string(className), B.u8(service and 1 or 0), B.u32(#referents), B.referents(referents) }
	if service then
		table.insert(parts, string.rep("\1", #referents))
	end
	return table.concat(parts)
end

function B.prop(classId: number, name: string, typeId: number, values: string)
	return B.u32(classId) .. B.string(name) .. B.u8(typeId) .. values
end

function B.prnt(children, parents, version)
	return B.u8(version or 0) .. B.u32(#children) .. B.referents(children) .. B.referents(parents)
end

----------------------------------------------------------------------
-- Value columns
----------------------------------------------------------------------

function B.strings(values)
	local parts = {}
	for i, s in ipairs(values) do parts[i] = B.string(s) end
	return table.concat(parts)
end

function B.bools(values)
	local parts = {}
	for i, v in ipairs(values) do parts[i] = v and "\1" or "\0" end
	return table.concat(parts)
end

function B.vector3s(values)
	local xs, ys, zs = {}, {}, {}
	for i, v in ipairs(values) do xs[i], ys[i], zs[i] = v[1], v[2], v[3] end
	return B.interleaveF32(xs) .. B.interleaveF32(ys) .. B.interleaveF32(zs)
end

----------------------------------------------------------------------
-- Whole files
----------------------------------------------------------------------

-- spec = {
--   classes = { { id, name, referents, service? } },
--   props   = { { classId, name, typeId, valuesBytes } },
--   parents = { {child, parent}, ... },          -- omit for no PRNT chunk
--   shared  = { "string", ... },                  -- SSTR
--   meta    = { {key, value}, ... },
--   extra   = { { "NAME", payload } },            -- extra chunks before END
--   compress = true,                              -- LZ4-literal compress every chunk
--   header  = { classCount =, instanceCount =, ... overrides },
-- }
function B.file(spec)
	local classes = spec.classes or {}
	local total = 0
	for _, class in ipairs(classes) do total += #class[3] end
	local h = spec.header or {}
	local opts = spec.compress and { Compress = "lz4" } or nil
	local parts = { B.header(h.classCount or #classes, h.instanceCount or total, h) }
	if spec.meta then table.insert(parts, B.chunk("META", B.meta(spec.meta), opts)) end
	if spec.shared then table.insert(parts, B.chunk("SSTR", B.sstr(spec.shared), opts)) end
	for _, class in ipairs(classes) do
		table.insert(parts, B.chunk("INST", B.inst(class[1], class[2], class[3], class[4]), opts))
	end
	for _, prop in ipairs(spec.props or {}) do
		table.insert(parts, B.chunk("PROP", B.prop(prop[1], prop[2], prop[3], prop[4]), opts))
	end
	for _, extra in ipairs(spec.extra or {}) do
		table.insert(parts, B.chunk(extra[1], extra[2], opts))
	end
	if spec.parents then
		local children, parents = {}, {}
		for i, pair in ipairs(spec.parents) do children[i], parents[i] = pair[1], pair[2] end
		table.insert(parts, B.chunk("PRNT", B.prnt(children, parents), opts))
	end
	table.insert(parts, B.endChunk())
	return table.concat(parts)
end

return B
