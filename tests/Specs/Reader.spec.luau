--!nonstrict
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local Reader, B = Lib.Reader, Lib.B
local describe, it, expect = T.describe, T.it, T.expect

local function reader(bytes: string, maxString: number?)
	return Reader.fromString(bytes, "test data", maxString)
end

-- Runs fn and returns the BinaryError it raised.
local function binaryError(fn)
	local ok, err = pcall(fn)
	expect(ok):toBe(false)
	expect(Reader.isError(err)):toBe(true)
	return err
end

describe("Binary Reader", function()
	describe("primitives", function()
		it("reads little-endian integers and tracks position", function()
			local r = reader("\1" .. "\2\1" .. "\4\3\2\1" .. "\255\255\255\255" .. "\254\255")
			expect(r:u8()):toBe(1)
			expect(r:u16()):toBe(258)
			expect(r:u32()):toBe(0x01020304)
			expect(r:i32()):toBe(-1)
			expect(r:i16()):toBe(-2)
			expect(r:position()):toBe(13)
			expect(r:isAtEnd()):toBe(true)
		end)

		it("reads floats", function()
			local r = reader(B.f32(1.5) .. string.pack("<d", -2.25))
			expect(r:f32()):toBe(1.5)
			expect(r:f64()):toBe(-2.25)
		end)

		it("reads raw bytes and length-prefixed strings", function()
			local r = reader("abc" .. B.string("hello") .. B.string(""))
			expect(r:bytes(3)):toBe("abc")
			expect(r:string()):toBe("hello")
			expect(r:string()):toBe("")
		end)

		it("slices a view without copying and without disturbing the parent bounds", function()
			local r = reader("0123456789")
			r:skip(2)
			local view = r:slice(4, "slice")
			expect(view:length()):toBe(4)
			expect(view:bytes(4)):toBe("2345")
			expect(r:bytes(1)):toBe("6")
			expect(binaryError(function() view:u8() end).Category):toBe("Truncated")
		end)

		it("seeks within bounds", function()
			local r = reader("abcdef")
			r:seek(4)
			expect(r:bytes(2)):toBe("ef")
			expect(binaryError(function() r:seek(7) end).Category):toBe("Truncated")
		end)
	end)

	describe("bounds checking", function()
		it("raises a descriptive Truncated error for every primitive", function()
			local cases = {
				function() reader(""):u8() end,
				function() reader("\1"):u16() end,
				function() reader("\1\2\3"):u32() end,
				function() reader("\1\2\3"):i32() end,
				function() reader("\1\2\3"):f32() end,
				function() reader("1234567"):f64() end,
				function() reader("ab"):bytes(3) end,
			}
			for _, case in ipairs(cases) do
				local err = binaryError(case)
				expect(err.Category):toBe("Truncated")
				expect(err.Message):toContain("unexpected end of data")
			end
		end)

		it("names the data and the offset in the message", function()
			local r = Reader.fromString("\1\2", "INST chunk")
			r:u8()
			local err = binaryError(function() r:u32("class ID") end)
			expect(err.Message):toContain("INST chunk")
			expect(err.Message):toContain("class ID")
			expect(err.Message):toContain("offset 1")
			expect(err.Message):toContain("1 remaining")
		end)

		it("rejects a string whose declared length exceeds the remaining bytes", function()
			local err = binaryError(function() reader(B.u32(100) .. "short"):string() end)
			expect(err.Category):toBe("Truncated")
		end)

		it("rejects a string longer than the configured limit before allocating it", function()
			local err = binaryError(function() reader(B.u32(2000) .. string.rep("x", 2000), 1000):string() end)
			expect(err.Category):toBe("LimitExceeded")
		end)

		it("rejects absurd counts without allocating", function()
			local err = binaryError(function() reader("abcd"):interleavedU32(0xFFFFFFFF) end)
			expect(err.Category):toBe("Truncated")
		end)

		it("does not treat ordinary Lua errors as BinaryErrors", function()
			expect(Reader.isError("text")):toBe(false)
			expect(Reader.isError({})):toBe(false)
			expect(Reader.isError(nil)):toBe(false)
		end)
	end)

	describe("interleaved arrays", function()
		it("decodes big-endian unsigned words", function()
			local values = { 0, 1, 255, 256, 65535, 0xDEADBEEF, 4294967295 }
			expect(reader(B.interleaveU32(values)):interleavedU32(#values)):toEqual(values)
		end)

		it("decodes zig-zag signed integers", function()
			local values = { 0, -1, 1, -2, 2, 2147483647, -2147483648, 100, -100 }
			expect(reader(B.interleaveI32(values)):interleavedI32(#values)):toEqual(values)
		end)

		it("accumulates delta-encoded referents", function()
			local values = { 0, 1, 2, 7, 3, -1, 100000 }
			expect(reader(B.referents(values)):referents(#values)):toEqual(values)
		end)

		it("restores rotated floats exactly, including signs and zero", function()
			local values = { 0, -0.0, 1, -1, 3.5, -123.25, 1e-30, 1e30, math.huge, -math.huge }
			local out = reader(B.interleaveF32(values)):interleavedF32(#values)
			for i, value in ipairs(values) do
				-- the file holds float32; compare with the float32-rounded input
				expect(out[i]):toBe((string.unpack("<f", string.pack("<f", value))))
			end
		end)

		it("decodes int64 values and reports ones Luau cannot represent exactly", function()
			local values = { 0, 1, -1, 123456789012, -123456789012 }
			local out, errors = reader(B.interleaveI64(values)):interleavedI64(#values)
			expect(out):toEqual(values)
			expect(errors):toBeNil()

			-- 2^60 zig-zag encoded: hi word 0x20000000 -> far beyond 2^53
			local huge = "\32\0\0\0\0\0\0\0"
			local big, bigErrors = reader(huge):interleavedI64(1)
			expect(big[1]):toBeNil()
			expect(bigErrors[1]):toContain("2^53")
		end)

		it("handles empty arrays", function()
			expect(reader(""):interleavedU32(0)):toEqual({})
			expect(reader(""):referents(0)):toEqual({})
		end)
	end)
end)

