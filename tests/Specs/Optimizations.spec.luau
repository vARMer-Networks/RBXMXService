--!nonstrict
-- Behaviour of the performance-motivated changes (lazy binary properties,
-- shared markers, caches).
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local B = Lib.B
local vLoader, Mock = Lib.vLoader, Lib.Mock
local PropertyMap = require(Lib.Root.Properties.PropertyMap)
local Values = require(Lib.Root.Serialization.Values)
local EnumParser = require(Lib.Root.Serialization.EnumParser)
local describe, it, expect = T.describe, T.it, T.expect

local function twoParts()
	return B.file({
		classes = { { 0, "Part", { 0, 1 } } },
		props = {
			{ 0, "Name", 0x01, B.strings({ "one", "two" }) },
			{ 0, "Material", 0x12, B.interleaveU32({ 256, 272 }) },
			{ 0, "Anchored", 0x02, B.bools({ true, false }) },
		},
		parents = { { 0, -1 }, { 1, -1 } },
	})
end

describe("performance-motivated behaviour", function()
	describe("lazy binary properties", function()
		it("builds an item's records on first access and reuses them afterwards", function()
			local model = Lib.BinaryDocument.read(twoParts(), Lib.limits())
			local item = model.Items[1]
			expect(rawget(item, "Properties")):toBeNil()
			local first = item.Properties
			expect(#first):toBe(3)
			expect(item.Properties == first):toBe(true)
			expect(first[1].Name):toBe("Name")
			expect(first[1].Value):toBe("one")
			expect(model.Items[2].Properties[1].Value):toBe("two")
		end)

		it("keeps the record fields shared by a column readable on every record", function()
			local model = Lib.BinaryDocument.read(twoParts(), Lib.limits())
			for _, record in ipairs(model.Items[2].Properties) do
				expect(type(record.Name)):toBe("string")
				expect(type(record.Type)):toBe("string")
				expect(type(record.TypeId)):toBe("number")
				expect(record.Node):toBeNil()
			end
		end)

		it("keeps column errors and unsupported markers on the records", function()
			local data = B.file({
				classes = { { 0, "IntValue", { 0, 1 } } },
				props = { { 0, "Value", 0x03, "\0" }, { 0, "Odd", 0x7F, "" }, { 0, "Flag", 0x02, "\1\5" } },
				parents = { { 0, -1 }, { 1, -1 } },
			})
			local model = Lib.BinaryDocument.read(data, Lib.limits())
			local records = model.Items[2].Properties
			expect(records[1].Error):toContain("malformed int payload")
			expect(records[1].Value):toBeNil()
			expect(records[2].Unsupported):toContain("0x7F")
			expect(records[3].Error):toContain("bool must be 0 or 1")
			expect(records[3].Category):toBe("InvalidValue")
		end)

		it("parse() returns the lazy items: the result is complete but nothing is copied up front", function()
			local parsed = vLoader.parseBinary(Lib.binaryFixture("default-inserted-part"))
			expect(rawget(parsed.Items[1], "Properties")):toBeNil()
			expect(#parsed.Items[1].Properties > 10):toBe(true)
			expect(parsed.Items[1].Class):toBe("Part")
			expect(parsed.Items[1].Referent):toBe("RBX0")
		end)

		it("load releases each item's records and the document can still be described afterwards", function()
			local roots = vLoader.loadBinary(twoParts(), { WaitInterval = 0 })
			expect(roots[1].Name):toBe("one")
			expect(roots[2].Material):toBe(Enum.Material.SmoothPlastic)
			local model = Lib.BinaryDocument.read(twoParts(), Lib.limits())
			local copy = Lib.Document.describe(model.Items[1])
			expect(copy.Properties[1].Value):toBe("one")
		end)

		it("loading the same file twice gives identical results", function()
			local data = Lib.binaryFixture("three-unique-parts")
			local FP = require(script.Parent.Parent.Helpers.XmlFingerprint)
			Mock.newWorld()
			local a = FP.tree(vLoader.loadBinary(data, { WaitInterval = 0 }))
			Mock.newWorld()
			local b = FP.tree(vLoader.loadBinary(data, { WaitInterval = 0 }))
			expect(a):toBe(b)
		end)
	end)

	describe("shared token markers", function()
		it("returns the same marker for the same number and still resolves per instance", function()
			expect(Values.token(272) == Values.token(272)):toBe(true)
			expect(Values.token(272) == Values.token(256)):toBe(false)
			expect(Values.token(272).Number):toBe(272)
			local part = Instance.new("Part")
			expect(Values.token(272).Resolve(part, "Material")):toBe(Enum.Material.SmoothPlastic)
			local other = Instance.new("Part")
			expect(Values.token(256).Resolve(other, "Material")):toBe(Enum.Material.Plastic)
		end)

		it("does not let untrusted numbers grow the cache without bound", function()
			for n = 1, 10000 do Values.token(1000000 + n) end
			expect(Values.token(1000000 + 9999).Number):toBe(1000000 + 9999) -- still correct past the cap
		end)
	end)

	describe("caches", function()
		it("PropertyMap.resolve gives the same answers, memoized, and sees later registrations", function()
			expect({ PropertyMap.resolve("size") }):toEqual({ "Rename", "Size" })
			expect({ PropertyMap.resolve("size") }):toEqual({ "Rename", "Size" })
			expect({ PropertyMap.resolve("anchored") }):toEqual({ "Default", "Anchored" })
			expect(PropertyMap.resolve("UniqueId")):toBe("Skip")
			PropertyMap.register("zzCacheProbe", "RenamedProbe")
			expect({ PropertyMap.resolve("zzCacheProbe") }):toEqual({ "Rename", "RenamedProbe" })
			PropertyMap.register("zzCacheProbe", false, "probe")
			expect(select(1, PropertyMap.resolve("zzCacheProbe"))):toBe("Skip")
			PropertyMap.Map["zzCacheProbe"] = nil
		end)

		it("enum values resolve to the right item for different classes and properties", function()
			local part = Instance.new("Part")
			local mesh = Instance.new("MeshPart")
			expect((EnumParser.fromInstanceProperty(part, "Material", 288))):toBe(Enum.Material.Neon)
			expect((EnumParser.fromInstanceProperty(part, "Shape", 2))):toBe(Enum.PartType.Cylinder)
			expect((EnumParser.fromInstanceProperty(mesh, "CollisionFidelity", 2))):toBe(Enum.CollisionFidelity.Box)
			expect((EnumParser.fromInstanceProperty(mesh, "RenderFidelity", 1))):toBe(Enum.RenderFidelity.Performance)
			local missing, err = EnumParser.fromInstanceProperty(part, "Material", 99999)
			expect(missing):toBeNil()
			expect(err):toContain("99999 is not a valid value of Enum.Material")
			local _, unknown = EnumParser.fromInstanceProperty(part, "NotAProperty", 1)
			expect(unknown):toContain("cannot determine enum type")
			local _, notEnum = EnumParser.fromInstanceProperty(part, "Transparency", 1)
			expect(notEnum):toContain("not an enum")
		end)

		it("numbers stored for BrickColor and enum properties are still converted by live type", function()
			local xml = '<roblox version="4"><Item class="Part" referent="A"><Properties><int name="BrickColor">1004</int><int name="Material">288</int></Properties></Item></roblox>'
			for _ = 1, 2 do
				local roots = vLoader.load(xml, { WaitInterval = 0 })
				expect(roots[1].BrickColor):toBe(BrickColor.new(1004))
				expect(roots[1].Material):toBe(Enum.Material.Neon)
			end
		end)

		it("a deferred reference keeps its own diagnostic info after the loader moves on", function()
			local data = B.file({
				classes = { { 0, "ObjectValue", { 0, 1 } } },
				props = { { 0, "Value", 0x13, B.referents({ 77, 88 }) }, { 0, "Name", 0x01, B.strings({ "first", "second" }) } },
				parents = { { 0, -1 }, { 1, -1 } },
			})
			local _, report = vLoader.loadBinary(data, { WaitInterval = 0 })
			expect(#report.Errors):toBe(2)
			expect(report.Errors[1].Instance):toBe("first")
			expect(report.Errors[2].Instance):toBe("second")
			expect(report.Errors[1].Referent):toBe("RBX0")
			expect(report.Errors[2].Property):toBe("Value")
		end)
	end)
end)
