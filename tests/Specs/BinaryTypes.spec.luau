--!nonstrict
-- Binary property decoders on handcrafted columns: edge cases that real files
-- rarely contain (real-file coverage is in Equivalence.spec).
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local B, Reader = Lib.B, Lib.Reader
local describe, it, expect = T.describe, T.it, T.expect

local registry = Lib.TypeDecoder.createRegistry()
local TypeRegistry = Lib.vLoader.TypeRegistry

local function decode(typeId: number, bytes: string, count: number)
	local entry = registry:get(typeId)
	local reader = Reader.fromString(bytes, "column")
	local values, errors = entry.Decode(reader, count)
	return values, errors, reader
end

local function raises(typeId: number, bytes: string, count: number)
	local ok, err = pcall(decode, typeId, bytes, count)
	expect(ok):toBe(false)
	expect(Reader.isError(err)):toBe(true)
	return err
end

describe("Binary type decoders", function()
	describe("registry", function()
		it("knows every type of the format specification by its ID", function()
			local expected = {
				[0x01] = "String", [0x02] = "bool", [0x03] = "int", [0x04] = "float", [0x05] = "double",
				[0x06] = "UDim", [0x07] = "UDim2", [0x08] = "Ray", [0x09] = "Faces", [0x0A] = "Axes",
				[0x0B] = "BrickColor", [0x0C] = "Color3", [0x0D] = "Vector2", [0x0E] = "Vector3",
				[0x10] = "CFrame", [0x12] = "token", [0x13] = "Ref", [0x14] = "Vector3int16",
				[0x15] = "NumberSequence", [0x16] = "ColorSequence", [0x17] = "NumberRange", [0x18] = "Rect",
				[0x19] = "PhysicalProperties", [0x1A] = "Color3uint8", [0x1B] = "int64", [0x1C] = "SharedString",
				[0x1D] = "Bytecode", [0x1E] = "OptionalCoordinateFrame", [0x1F] = "UniqueId", [0x20] = "Font",
				[0x21] = "SecurityCapabilities", [0x22] = "Content", [0x23] = "AssetContentMap",
			}
			for id, name in pairs(expected) do
				expect(registry:get(id) ~= nil):toBe(true)
				expect(registry:get(id).Name):toBe(name)
			end
			expect(#registry:list()):toBe(33)
			expect(registry:get(0x0F)):toBeNil() -- not assigned in the specification
			expect(registry:get(0x11)):toBeNil()
		end)

		it("lists IDs in order and allows registering, replacing and removing", function()
			local custom = Lib.TypeDecoder.newRegistry()
			custom:register(9, "Nine", function() return {} end)
			custom:register(2, "Two", function() return {} end)
			expect(custom:list()):toEqual({ 2, 9 })
			expect(function() custom:register(2, "Again", function() end) end):toThrow("already registered")
			custom:register(2, "Replaced", function() return {} end, true)
			expect(custom:get(2).Name):toBe("Replaced")
			custom:unregister(2)
			expect(custom:get(2)):toBeNil()
		end)

		it("validates registration arguments", function()
			local custom = Lib.TypeDecoder.newRegistry()
			expect(function() custom:register(300, "x", function() end) end):toThrow("type ID")
			expect(function() custom:register(1, "", function() end) end):toThrow("type name")
			expect(function() custom:register(1, "x", "nope") end):toThrow("decoder must be a function")
		end)

		it("marks recognised-but-undecoded types with the reason", function()
			for _, id in ipairs({ 0x1D, 0x1F, 0x23 }) do
				local entry = registry:get(id)
				expect(entry.Decode):toBeNil()
				expect(entry.Unsupported):toContain("recognised but not decoded")
			end
			expect(registry:get(0x1D).Unsupported):toContain("never interpreted")
		end)
	end)

	describe("scalars and strings", function()
		it("decodes strings, including an empty one", function()
			expect(decode(0x01, B.strings({ "a", "", "xyz" }), 3)):toEqual({ "a", "", "xyz" })
		end)

		it("rejects a string column whose count cannot fit the data", function()
			expect(raises(0x01, "\0\0\0\0", 100).Category):toBe("Truncated")
		end)

		it("decodes doubles", function()
			expect(decode(0x05, string.pack("<dd", 1.25, -3e100), 2)):toEqual({ 1.25, -3e100 })
		end)

		it("decodes bool, rejecting other bytes per value", function()
			local values, errors = decode(0x02, "\0\1\2", 3)
			expect(values[1]):toBe(false)
			expect(values[2]):toBe(true)
			expect(values[3]):toBeNil()
			expect(errors[3]):toContain("got 2")
		end)

		it("decodes int64 and reports values beyond 2^53 per value", function()
			local values, errors = decode(0x1B, B.interleaveI64({ 5, -9 }), 2)
			expect(values):toEqual({ 5, -9 })
			expect(errors):toBeNil()
			local huge = "\32\0\0\0\0\0\0\0" -- zig-zag encoded 2^60
			local v2, e2 = decode(0x1B, huge, 1)
			expect(v2[1]):toBeNil()
			expect(e2[1]):toContain("2^53")
		end)

		it("decodes SecurityCapabilities as a number", function()
			expect(decode(0x21, B.interleaveI64({ 0, 2882400000 }), 2)):toEqual({ 0, 2882400000 })
		end)
	end)

	describe("enums, referents and shared strings", function()
		it("produces deferred tokens that remember their number", function()
			local values = decode(0x12, B.interleaveU32({ 272, 0 }), 2)
			expect(TypeRegistry.markerOf(values[1])):toBe("Deferred")
			expect(values[1].Number):toBe(272)
			expect(values[2].Number):toBe(0)
		end)

		it("produces reference markers with RBX names and the null referent", function()
			local values = decode(0x13, B.referents({ 3, -1, 0 }), 3)
			expect(values[1].Referent):toBe("RBX3")
			expect(values[2].Referent):toBe("null")
			expect(values[3].Referent):toBe("RBX0")
			expect(TypeRegistry.markerOf(values[1])):toBe("Reference")
		end)

		it("produces SharedString markers keyed by index", function()
			local values = decode(0x1C, B.interleaveU32({ 4, 0 }), 2)
			expect(TypeRegistry.markerOf(values[1])):toBe("SharedString")
			expect(values[1].Key):toBe("4")
			expect(values[2].Key):toBe("0")
		end)

		it("rejects an invalid BrickColor number for that value only", function()
			local values, errors = decode(0x0B, B.interleaveU32({ 194, 99999 }), 2)
			expect(values[1]):toBe(BrickColor.new(194))
			expect(errors[2]):toContain("invalid BrickColor number 99999")
		end)
	end)

	describe("math types", function()
		it("decodes UDim, UDim2, Vector2, Vector3, Color3 exactly", function()
			expect(decode(0x06, B.interleaveF32({ 0.5 }) .. B.interleaveI32({ -4 }), 1)[1]):toBe(UDim.new(0.5, -4))
			expect(decode(0x07, B.interleaveF32({ 0.25 }) .. B.interleaveF32({ 0.75 }) .. B.interleaveI32({ 3 }) .. B.interleaveI32({ -8 }), 1)[1])
				:toBe(UDim2.new(0.25, 3, 0.75, -8))
			expect(decode(0x0D, B.interleaveF32({ 1, 3 }) .. B.interleaveF32({ 2, 4 }), 2)[2]):toBe(Vector2.new(3, 4))
			expect(decode(0x0E, B.vector3s({ { 1, 2, 3 } }), 1)[1]):toBe(Vector3.new(1, 2, 3))
			expect(decode(0x0C, B.interleaveF32({ 1 }) .. B.interleaveF32({ 0.5 }) .. B.interleaveF32({ 0 }), 1)[1]):toBe(Color3.new(1, 0.5, 0))
		end)

		it("decodes Rect and Ray", function()
			local rect = decode(0x18, B.interleaveF32({ 1 }) .. B.interleaveF32({ 2 }) .. B.interleaveF32({ 3 }) .. B.interleaveF32({ 4 }), 1)[1]
			expect(rect):toBe(Rect.new(1, 2, 3, 4))
			local ray = decode(0x08, B.f32(1) .. B.f32(2) .. B.f32(3) .. B.f32(0) .. B.f32(1) .. B.f32(0), 1)[1]
			expect(ray):toBe(Ray.new(Vector3.new(1, 2, 3), Vector3.new(0, 1, 0)))
		end)

		it("decodes Vector3int16 and Color3uint8", function()
			local values = decode(0x14, string.pack("<hhhhhh", -1, 2, 32767, 5, 6, -32768), 2)
			expect(values[1]):toBe(Vector3int16.new(-1, 2, 32767))
			expect(values[2]):toBe(Vector3int16.new(5, 6, -32768))
			expect(decode(0x1A, "\255\0" .. "\0\128" .. "\0\255", 2)):toEqual({ Color3.new(1, 0, 0), Color3.new(0, 128 / 255, 1) })
		end)

		it("decodes Faces with bit 0 as Right (verified against Studio) and Axes with bit 0 as X", function()
			local faces = decode(0x09, "\1\3\32\0", 4)
			expect(faces[1]):toBe(Faces.new(Enum.NormalId.Right))
			expect(faces[2]):toBe(Faces.new(Enum.NormalId.Right, Enum.NormalId.Top))
			expect(faces[3]):toBe(Faces.new(Enum.NormalId.Front))
			expect(faces[4]):toBe(Faces.new())
			local axes = decode(0x0A, "\1\6\7", 3)
			expect(axes[1]):toBe(Axes.new(Enum.Axis.X))
			expect(axes[2]):toBe(Axes.new(Enum.Axis.Y, Enum.Axis.Z))
			expect(axes[3]):toBe(Axes.new(Enum.Axis.X, Enum.Axis.Y, Enum.Axis.Z))
		end)
	end)

	describe("CFrame", function()
		local identity = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }

		it("decodes an explicit rotation matrix and the special-case IDs", function()
			local explicit = "\0" .. string.pack("<fffffffff", table.unpack(identity)) .. "\2"
			local positions = B.interleaveF32({ 1, 4 }) .. B.interleaveF32({ 2, 5 }) .. B.interleaveF32({ 3, 6 })
			local values = decode(0x10, explicit .. positions, 2)
			expect(values[1]):toBe(CFrame.new(1, 2, 3, 1, 0, 0, 0, 1, 0, 0, 0, 1))
			expect(values[2]):toBe(CFrame.new(4, 5, 6, 1, 0, 0, 0, 1, 0, 0, 0, 1)) -- ID 2 = identity
		end)

		it("flags an unknown rotation ID for that value only", function()
			local data = "\2\127" .. B.interleaveF32({ 0, 0 }) .. B.interleaveF32({ 0, 0 }) .. B.interleaveF32({ 0, 0 })
			local values, errors = decode(0x10, data, 2)
			expect(values[1] ~= nil):toBe(true)
			expect(values[2]):toBeNil()
			expect(errors[2]):toContain("unknown CFrame rotation id 0x7F")
		end)

		it("rejects non-finite components the same way RBXMX does", function()
			local data = "\2" .. B.interleaveF32({ math.huge }) .. B.interleaveF32({ 0 }) .. B.interleaveF32({ 0 })
			local values, errors = decode(0x10, data, 1)
			expect(values[1]):toBeNil()
			expect(errors[1]):toBe("<X> must be finite")
		end)

		it("decodes the 24 special rotations as orthonormal matrices", function()
			local ids = {}
			for id = 0x02, 0x23 do ids[#ids + 1] = id end
			local present = {}
			for _, id in ipairs(ids) do
				local data = string.char(id) .. B.interleaveF32({ 0 }) .. B.interleaveF32({ 0 }) .. B.interleaveF32({ 0 })
				local values = decode(0x10, data, 1)
				if values[1] then
					local c = values[1].c
					-- rows are unit length and mutually orthogonal
					for r = 0, 2 do
						local len = c[4 + r * 3] ^ 2 + c[5 + r * 3] ^ 2 + c[6 + r * 3] ^ 2
						expect(len):toBeCloseTo(1, 1e-9)
					end
					local dot = c[4] * c[7] + c[5] * c[8] + c[6] * c[9]
					expect(dot):toBeCloseTo(0, 1e-9)
					present[#present + 1] = id
				end
			end
			expect(#present):toBe(24)
		end)
	end)

	describe("OptionalCoordinateFrame", function()
		local function column(flags)
			local positions = B.interleaveF32({ 1, 2 }) .. B.interleaveF32({ 0, 0 }) .. B.interleaveF32({ 0, 0 })
			return "\16" .. "\2\2" .. positions .. "\2" .. flags
		end

		it("yields the CFrame when the flag is set and NoValue otherwise", function()
			local values = decode(0x1E, column("\1\0"), 2)
			expect(values[1]):toBe(CFrame.new(1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1))
			expect(values[2]):toBe(TypeRegistry.NoValue)
		end)

		it("requires the embedded CFrame and bool type markers", function()
			expect(raises(0x1E, "\1" .. column("\1\0"):sub(2), 2).Message):toContain("CFrame column (0x10)")
			local bad = column("\1\0"):sub(1, -4) .. "\9\1\0"
			expect(raises(0x1E, bad, 2).Message):toContain("bool column (0x02)")
		end)
	end)

	describe("sequences and ranges", function()
		it("decodes a NumberSequence and flags an invalid one per value", function()
			local good = B.u32(2) .. B.f32(0) .. B.f32(1) .. B.f32(0) .. B.f32(1) .. B.f32(2) .. B.f32(0)
			local bad = B.u32(2) .. B.f32(0.5) .. B.f32(1) .. B.f32(0) .. B.f32(1) .. B.f32(2) .. B.f32(0)
			local values, errors = decode(0x15, good .. bad, 2)
			expect(#values[1].Keypoints):toBe(2)
			expect(values[2]):toBeNil()
			expect(errors[2]):toContain("first keypoint time must be 0")
		end)

		it("rejects a keypoint count larger than the data", function()
			expect(raises(0x15, B.u32(1000), 1).Category):toBe("Truncated")
			expect(raises(0x16, B.u32(1000), 1).Category):toBe("Truncated")
		end)

		it("decodes a ColorSequence ignoring the unused envelope", function()
			local keypoint = function(t, r, g, b) return B.f32(t) .. B.f32(r) .. B.f32(g) .. B.f32(b) .. B.f32(0) end
			local values = decode(0x16, B.u32(2) .. keypoint(0, 1, 0, 0) .. keypoint(1, 0, 0, 1), 1)
			expect(values[1].Keypoints[2].Value):toBe(Color3.new(0, 0, 1))
		end)

		it("decodes NumberRange and rejects min > max", function()
			local values, errors = decode(0x17, B.f32(1) .. B.f32(2) .. B.f32(5) .. B.f32(3), 2)
			expect(values[1]):toBe(NumberRange.new(1, 2))
			expect(errors[2]):toContain("minimum is greater than maximum")
		end)
	end)

	describe("PhysicalProperties", function()
		local custom = B.f32(2) .. B.f32(0.5) .. B.f32(0.25) .. B.f32(1) .. B.f32(3)

		it("treats the default flag as nothing to assign", function()
			expect(decode(0x19, "\0", 1)[1]):toBe(TypeRegistry.NoValue)
			expect(decode(0x19, "\2", 1)[1]):toBe(TypeRegistry.NoValue) -- acoustic flag alone carries no data
		end)

		it("decodes the custom values without and with AcousticAbsorption", function()
			local plain = decode(0x19, "\1" .. custom, 1)[1]
			expect(plain.Density):toBe(2)
			expect(plain.ElasticityWeight):toBe(3)
			local acoustic = decode(0x19, "\3" .. custom .. B.f32(0.75), 1)[1]
			expect(acoustic.AcousticAbsorption):toBe(0.75)
			local _, _, reader = decode(0x19, "\1" .. custom .. "\0", 2)
			expect(reader:isAtEnd()):toBe(true)
		end)

		it("rejects a truncated custom block", function()
			expect(raises(0x19, "\1" .. B.f32(1), 1).Category):toBe("Truncated")
		end)

		it("reports invalid values (negative density) per value", function()
			local values, errors = decode(0x19, "\1" .. B.f32(-1) .. B.f32(0) .. B.f32(0) .. B.f32(1) .. B.f32(1), 1)
			expect(values[1]):toBeNil()
			expect(type(errors[1])):toBe("string")
		end)
	end)

	describe("Font", function()
		local function font(family, weight, style)
			return B.string(family) .. B.u16(weight) .. B.u8(style) .. B.string("")
		end

		it("decodes family, weight and style and substitutes the default family", function()
			local values = decode(0x20, font("rbxasset://fonts/families/Arial.json", 700, 1) .. font("", 400, 0), 2)
			expect(values[1].Weight):toBe(Enum.FontWeight.Bold)
			expect(values[1].Style):toBe(Enum.FontStyle.Italic)
			expect(values[2].Family):toBe("rbxasset://fonts/families/SourceSansPro.json")
		end)

		it("flags an unknown weight or style per value", function()
			local values, errors = decode(0x20, font("f", 450, 0) .. font("f", 400, 9) .. font("f", 400, 0), 3)
			expect(errors[1]):toContain("Weight:")
			expect(errors[2]):toContain("Style:")
			expect(values[3] ~= nil):toBe(true)
		end)
	end)

	describe("Content", function()
		local function content(kinds, uris, objects)
			return B.interleaveI32(kinds) .. B.u32(#uris) .. B.strings(uris) .. B.u32(objects or 0) .. B.referents({}) .. B.u32(0)
		end

		it("decodes none, uri and empty-uri values", function()
			local values = decode(0x22, content({ 0, 1, 1 }, { "rbxassetid://9", "" }), 3)
			expect(TypeRegistry.markerOf(values[1])):toBe("Content")
			expect(values[1].Descriptor):toEqual({ Kind = "None" })
			expect(values[2].Descriptor):toEqual({ Kind = "Uri", Uri = "rbxassetid://9" })
			expect(values[3].Descriptor):toEqual({ Kind = "None" })
		end)

		it("reports object-backed and unknown content per value", function()
			local values, errors = decode(0x22, content({ 2, 7 }, {}), 2)
			expect(values[1]):toBeNil()
			expect(errors[1]):toContain("fromObject")
			expect(errors[2]):toContain("unknown Content source type 7")
		end)

		it("reports a uri value without a uri in the chunk", function()
			local _, errors = decode(0x22, content({ 1 }, {}), 1)
			expect(errors[1]):toContain("not present")
		end)

		it("rejects counts larger than the data", function()
			expect(raises(0x22, B.interleaveI32({ 0 }) .. B.u32(100000), 1).Category):toBe("Truncated")
		end)
	end)
end)
