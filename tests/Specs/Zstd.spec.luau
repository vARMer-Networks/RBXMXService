--!nonstrict
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local Vectors = require(script.Parent.Parent.Data.ZstdVectors)
local Zstd = require(Lib.Root.Binary.Zstd)
local describe, it, expect = T.describe, T.it, T.expect

local function fnv1a(buf: buffer): number
	local hash = 2166136261
	for i = 0, buffer.len(buf) - 1 do
		hash = bit32.bxor(hash, buffer.readu8(buf, i))
		local hi, lo = bit32.rshift(hash, 16), bit32.band(hash, 0xFFFF)
		hash = (lo * 16777619 + bit32.lshift(bit32.band(hi * 16777619, 0xFFFF), 16)) % 4294967296
	end
	return hash
end

local function decode(bytes: string, size: number)
	local src = buffer.fromstring(bytes)
	return Zstd.decode(src, 0, #bytes, size)
end

local Canonical = require(script.Parent.Parent.Helpers.Canonical)
local B = Lib.B

-- A valid frame whose payload sits in raw blocks (no compressor needed).
local function rawFrame(payload: string, opts)
	opts = opts or {}
	local parts = { "\40\181\47\253" }
	local descriptor = 0xA0 -- single segment, 4-byte content size
	if opts.Checksum then descriptor += 4 end
	table.insert(parts, string.char(opts.Descriptor or descriptor))
	table.insert(parts, string.pack("<I4", opts.ContentSize or #payload))
	local pos = 1
	repeat
		local size = math.min(131072, #payload - pos + 1)
		local last = (pos + size > #payload) and 1 or 0
		table.insert(parts, string.pack("<I3", size * 8 + last))
		table.insert(parts, string.sub(payload, pos, pos + size - 1))
		pos += size
	until last == 1
	if opts.Checksum then table.insert(parts, "\0\0\0\0") end
	return table.concat(parts)
end

describe("Zstandard decoder", function()
	describe("libzstd known-answer vectors", function()
		for _, vector in ipairs(Vectors) do
			local name, file, compressed, size, hash, note = table.unpack(vector)
			it(string.format("%s (%s)", name, note), function()
				local bytes = Lib.Fixtures["zstd/" .. file]
				expect(#bytes):toBe(compressed)
				local out, err = decode(bytes, size)
				expect(err):toBeNil()
				expect(buffer.len(out)):toBe(size)
				expect(fnv1a(out)):toBe(hash)
			end)
		end
	end)

	describe("frames", function()
		it("decodes raw blocks, including several blocks and an empty frame", function()
			local big = string.rep("abcdefghij", 20000) -- 200,000 bytes: two blocks
			local out, err = decode(rawFrame(big), #big)
			expect(err):toBeNil()
			expect(buffer.tostring(out)):toBe(big)
			local empty = decode(rawFrame(""), 0)
			expect(buffer.len(empty)):toBe(0)
		end)

		it("skips a skippable frame and decodes concatenated frames", function()
			local data = "\80\42\77\24" .. string.pack("<I4", 3) .. "xyz" .. rawFrame("first ") .. rawFrame("second")
			local out, err = decode(data, 12)
			expect(err):toBeNil()
			expect(buffer.tostring(out)):toBe("first second")
		end)

		it("accepts a content checksum (it is not verified)", function()
			local out = decode(rawFrame("checked", { Checksum = true }), 7)
			expect(buffer.tostring(out)):toBe("checked")
		end)
	end)

	describe("rejects malformed frames", function()
		local function rejects(bytes, size, expectedText)
			local out, err = decode(bytes, size)
			expect(out):toBeNil()
			expect(err):toContain(expectedText)
		end

		it("bad magic, empty and truncated input", function()
			rejects("not zstd at all", 10, "bad magic")
			rejects("", 1, "size mismatch")
			rejects("\40\181\47", 1, "truncated")
			rejects(string.sub(rawFrame("hello"), 1, 9), 5, "truncated")
		end)

		it("a declared size that does not match the data", function()
			rejects(rawFrame("hello"), 9, "size mismatch") -- the frame holds 5 bytes, 9 are expected
			rejects(rawFrame("hello", { ContentSize = 4 }), 5, "declares 4 bytes")
			rejects(rawFrame("hello") .. rawFrame("!!"), 6, "output exceeds") -- 7 bytes in total, 6 expected
		end)

		it("a frame announcing more content than expected is rejected before allocating", function()
			local frame = rawFrame("x", { ContentSize = 2000000000 })
			rejects(frame, 10, "announces 2000000000")
		end)

		it("a dictionary, reserved bits and reserved block types", function()
			local dict = "\40\181\47\253" .. string.char(0x20 + 0x01) .. "\5" .. "\7" .. string.pack("<I3", 1)
			rejects(dict, 7, "dictionary")
			rejects(rawFrame("hello", { Descriptor = 0xA8 }), 5, "reserved frame header bit")
			local reserved = "\40\181\47\253" .. string.char(0xA0) .. string.pack("<I4", 5) .. string.pack("<I3", 5 * 8 + 6 + 1) .. "hello"
			rejects(reserved, 5, "reserved block type")
		end)

		it("a block larger than 128 KiB and a raw block that runs past the data", function()
			local huge = "\40\181\47\253" .. string.char(0xA0) .. string.pack("<I4", 200000) .. string.pack("<I3", 200000 * 8 + 1) .. "x"
			rejects(huge, 200000, "larger than 128 KiB")
			local short = "\40\181\47\253" .. string.char(0xA0) .. string.pack("<I4", 100) .. string.pack("<I3", 100 * 8 + 1) .. "only a little"
			rejects(short, 100, "extends past")
		end)

		it("a match that points outside what has been decoded", function()
			-- Hand-built compressed block: 0 literals, 1 sequence, predefined tables, ML/OF/LL states all
			-- zero, offset code 2 (so offset 4 + 0) with nothing decoded yet.
			local frame = "\40\181\47\253" .. string.char(0xA0) .. string.pack("<I4", 8)
				.. string.pack("<I3", 7 * 8 + 4 + 1) .. "\0" .. "\1" .. "\0" .. string.char(0x00, 0x00, 0x00, 0x00, 0x04)
			local out, err = decode(frame, 8)
			expect(out):toBeNil()
			expect(type(err)):toBe("string")
		end)
	end)

	describe("compressed Studio models", function()
		for _, name in ipairs({ "three-nested-folders", "default-inserted-part", "sharedstring", "cframe-special-cases", "three-uigradients" }) do
			it(name .. " loads exactly like its LZ4 original", function()
				local zstdData = Lib.Fixtures["zstd-models/" .. name .. ".rbxm"]
				local zstdModel, err = Lib.Document.read(zstdData)
				expect(err):toBeNil()
				expect(zstdModel.Chunks[1].Compression):toBe("zstd")
				local original = Lib.Document.read(Lib.binaryFixture(name))
				local differences = Canonical.diff(Canonical.of(original), Canonical.of(zstdModel))
				expect(differences):toEqual({})
				-- and through the public API
				local roots, report = Lib.vLoader.loadBinary(zstdData, { WaitInterval = 0 })
				expect(#roots >= 1):toBe(true)
				expect(report.Format):toBe("binary")
			end)
		end

		it("a Zstandard chunk that expands to the wrong size fails with the chunk named", function()
			local data = B.header(0, 0) .. B.chunk("INST", "12345", { CompressedPayload = rawFrame("12345"), UncompressedLength = 6 }) .. B.endChunk()
			local model, err, category = Lib.BinaryDocument.read(data, Lib.limits())
			expect(model):toBeNil()
			expect(category):toBe("Decompression")
			expect(err):toContain("chunk 'INST'")
		end)
	end)

	describe("hostile input never raises", function()
		local function assertNoRaise(bytes, size)
			local ok, a, b = pcall(decode, bytes, size)
			if not ok then
				error({ AssertionFailure = true, Message = "Zstd.decode raised: " .. tostring(a) }, 0)
			end
		end

		it("truncating real frames at every offset", function()
			for _, vector in ipairs(Vectors) do
				local name, file, compressed, size = table.unpack(vector)
				if compressed <= 3000 then
					local bytes = Lib.Fixtures["zstd/" .. file]
					for cut = 0, #bytes - 1 do
						assertNoRaise(string.sub(bytes, 1, cut), size)
					end
				end
			end
		end)

		it("flipping bytes of real frames", function()
			local seed = 424242
			local function nextRandom(n)
				seed = (seed * 1103515245 + 12345) % 2147483648
				return seed % n + 1
			end
			for _, vector in ipairs(Vectors) do
				local name, file, compressed, size = table.unpack(vector)
				if compressed <= 9000 then
					local original = Lib.Fixtures["zstd/" .. file]
					for _ = 1, 60 do
						local copy = buffer.fromstring(original)
						for _ = 1, nextRandom(3) do
							buffer.writeu8(copy, nextRandom(#original) - 1, nextRandom(256) - 1)
						end
						assertNoRaise(buffer.tostring(copy), size)
					end
				end
			end
		end)

		it("random bytes behind a valid frame header", function()
			local seed = 99
			for _ = 1, 300 do
				local parts = { "\40\181\47\253", string.char(0xA0), string.pack("<I4", 5000) }
				for _ = 1, 60 do
					seed = (seed * 1103515245 + 12345) % 2147483648
					table.insert(parts, string.char(seed % 256))
				end
				assertNoRaise(table.concat(parts), 5000)
			end
		end)
	end)
end)
