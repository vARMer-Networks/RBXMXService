--!nonstrict
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local Vectors = require(script.Parent.Parent.Helpers.Lz4Vectors)
local Compression, B = Lib.Compression, Lib.B
local describe, it, expect = T.describe, T.it, T.expect

local function decode(compressed: string, expectedSize: number)
	local src = buffer.fromstring(compressed)
	local out, err = Compression.lz4(src, 0, #compressed, expectedSize)
	return out and buffer.tostring(out) or nil, err
end

describe("LZ4 block decompression", function()
	describe("vectors from the reference encoder (python lz4)", function()
		for _, vector in ipairs(Vectors) do
			it(vector.Name, function()
				local out, err = decode(vector.Compressed, vector.Size)
				expect(err):toBeNil()
				expect(#out):toBe(vector.Size)
				local sum, weighted = 0, 0
				for i = 1, #out do
					local byte = string.byte(out, i)
					sum += byte
					weighted += i * byte
				end
				expect(sum % 4294967296):toBe(vector.Hash)
				expect(weighted % 4294967296):toBe(vector.Weighted) -- position-sensitive check
				expect(string.sub(out, 1, 16)):toBe(string.sub(vector.First, 1, 16))
				expect(string.sub(out, -16)):toBe(vector.Last)
			end)
		end
	end)

	describe("handcrafted blocks", function()
		it("decodes literals only", function()
			expect(decode(B.lz4Literals("hello world, this is more than fifteen bytes"), 44)):toBe("hello world, this is more than fifteen bytes")
		end)

		it("decodes an overlapping match (offset 1 repeats a byte)", function()
			-- token 0x14: 1 literal 'a', match length 4 + 4 = 8 at offset 1; then a final literal 'z'
			local data = "\20" .. "a" .. "\1\0" .. "\16" .. "z"
			expect(decode(data, 1 + 8 + 1)):toBe("aaaaaaaaaz")
		end)

		it("decodes a pattern match with offset 2", function()
			-- token 0x26: 2 literals "ab", match length 6 + 4 = 10 at offset 2; then a final literal '!'
			local data = "\38" .. "ab" .. "\2\0" .. "\16" .. "!"
			expect(decode(data, 2 + 10 + 1)):toBe("abababababab!")
		end)

		it("decodes extended literal and match lengths", function()
			-- literal nibble 15 + extension 5 = 20 literals; match nibble 15 + extension 3 + 4 = 22 at offset 20
			local data = "\255" .. "\5" .. string.rep("x", 20) .. "\20\0" .. "\3" .. "\16" .. "!"
			expect(decode(data, 20 + 22 + 1)):toBe(string.rep("x", 42) .. "!")
		end)
	end)

	describe("rejects malformed data", function()
		it("an empty input", function()
			local out, err = decode("", 0)
			expect(out):toBeNil()
			expect(err):toContain("ended before")
		end)

		it("a zero match offset", function()
			local out, err = decode("\20a\0\0\16z", 10)
			expect(out):toBeNil()
			expect(err):toContain("offset 0")
		end)

		it("a match offset that points before the output start", function()
			local out, err = decode("\20a\5\0\16z", 10)
			expect(out):toBeNil()
			expect(err):toContain("before the start")
		end)

		it("literals that run past the compressed data", function()
			local out, err = decode("\80ab", 5)
			expect(out):toBeNil()
			expect(err):toContain("literal run")
		end)

		it("a truncated match offset", function()
			local out, err = decode("\16a\1", 10)
			expect(out):toBeNil()
			expect(err):toContain("truncated match offset")
		end)

		it("a truncated extended literal length", function()
			local out, err = decode("\240", 100)
			expect(out):toBeNil()
			expect(err):toContain("truncated literal length")
		end)

		it("a truncated extended match length", function()
			local out, err = decode("\31a\1\0", 100)
			expect(out):toBeNil()
			expect(err):toContain("truncated match length")
		end)

		it("output larger than the declared size", function()
			local out, err = decode(B.lz4Literals("hello"), 3)
			expect(out):toBeNil()
			expect(err):toContain("exceeds the declared size")
		end)

		it("output smaller than the declared size", function()
			local out, err = decode(B.lz4Literals("hello"), 9)
			expect(out):toBeNil()
			expect(err):toContain("size mismatch")
		end)

		it("a stream that ends on a match instead of final literals", function()
			local out, err = decode("\20a\1\0", 9)
			expect(out):toBeNil()
			expect(err):toContain("final literal sequence")
		end)

		it("an implausible expansion ratio (decompression bomb) before allocating", function()
			local out, err = decode(B.lz4Literals("hello"), 100000000)
			expect(out):toBeNil()
			expect(err):toContain("implausible")
		end)
	end)

	describe("Compression.decompress", function()
		it("routes a Zstandard frame to the Zstandard decoder", function()
			-- a frame with one raw block: magic, descriptor (single segment, 4-byte size), size, block header, data
			local payload = "hello zstd"
			local frame = "\40\181\47\253" .. "\160" .. string.pack("<I4", #payload) .. string.pack("<I3", #payload * 8 + 1) .. payload
			local out, err, category = Compression.decompress(buffer.fromstring(frame), 0, #frame, #payload)
			expect(err):toBeNil()
			expect(category):toBeNil()
			expect(buffer.tostring(out)):toBe(payload)
		end)

		it("reports a corrupt Zstandard frame as a decompression failure", function()
			local zstd = "\40\181\47\253" .. string.rep("\0", 16)
			local out, err, category = Compression.decompress(buffer.fromstring(zstd), 0, #zstd, 100)
			expect(out):toBeNil()
			expect(category):toBe("Decompression")
			expect(type(err)):toBe("string")
		end)

		it("rejects an implausible Zstandard expansion before allocating", function()
			local frame = "\40\181\47\253" .. "\0" .. "\0" .. string.pack("<I3", 1)
			local out, err = Compression.zstd(buffer.fromstring(frame), 0, #frame, 500000000)
			expect(out):toBeNil()
			expect(err):toContain("implausible")
		end)

		it("categorizes LZ4 failures as Decompression", function()
			local data = "\20a\0\0\16z"
			local _, _, category = Compression.decompress(buffer.fromstring(data), 0, #data, 10)
			expect(category):toBe("Decompression")
		end)

		it("decodes from the middle of a larger buffer", function()
			local framed = "JUNK" .. B.lz4Literals("payload") .. "TAIL"
			local out = Compression.decompress(buffer.fromstring(framed), 4, #B.lz4Literals("payload"), 7)
			expect(buffer.tostring(out)):toBe("payload")
		end)
	end)
end)
