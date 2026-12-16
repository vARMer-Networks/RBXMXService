--!nonstrict
-- Studio saved each fixture model as RBXMX and as RBXM. After both pass through
-- their own parser + adapter, the normalized models must carry the same
-- classes, hierarchy, property names and values.
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local Canonical = require(script.Parent.Parent.Helpers.Canonical)
local describe, it, expect = T.describe, T.it, T.expect

-- Properties that legitimately differ because the two files were not saved from
-- one document. "default-inserted-part": the README says the part was inserted
-- from Studio's UI, and the RBXMX and RBXM were saved from separate insertions
-- (different position).
local KnownDifferences = {
	["default-inserted-part"] = { ["Part.CFrame"] = true },
}

local function withoutKnown(name, canonical)
	local known = KnownDifferences[name]
	if not known then
		return canonical
	end
	for _, item in ipairs(canonical.Items) do
		for property in pairs(item.Properties) do
			if known[item.Class .. "." .. property] then
				item.Properties[property] = nil
			end
		end
	end
	return canonical
end

describe("RBXMX and RBXM of the same Studio model", function()
	for _, name in ipairs(Lib.fixtureNames()) do
		it(name .. " decodes identically", function()
			local xml = Lib.Document.read(Lib.xmlFixture(name))
			local binary, err = Lib.Document.read(Lib.binaryFixture(name))
			expect(err):toBeNil()
			expect(xml.Format):toBe("xml")
			expect(binary.Format):toBe("binary")
			local differences = Canonical.diff(withoutKnown(name, Canonical.of(xml)), withoutKnown(name, Canonical.of(binary)))
			if #differences > 0 then
				error({ AssertionFailure = true, Message = #differences .. "+ difference(s):\n" .. table.concat(differences, "\n") }, 0)
			end
		end)
	end
end)

describe("equivalence checking itself", function()
	it("compares a meaningful amount of data", function()
		local items, properties, kinds = 0, 0, {}
		for _, name in ipairs(Lib.fixtureNames()) do
			local canonical = Canonical.of(Lib.Document.read(Lib.binaryFixture(name)))
			items += #canonical.Items
			for _, item in ipairs(canonical.Items) do
				for _, value in pairs(item.Properties) do
					properties += 1
					if type(value) == "table" and value.__type then
						kinds[value.__type] = true
					end
				end
			end
		end
		expect(items > 150):toBeTruthy()
		expect(properties > 1500):toBeTruthy()
		-- every datatype the decoders produce is exercised by a real file
		for _, kind in ipairs({ "Vector3", "CFrame", "Color3", "UDim2", "Rect", "Ray", "NumberSequence", "ColorSequence",
			"NumberRange", "Faces", "Axes", "Font", "PhysicalProperties", "Vector3int16" }) do
			expect(kinds[kind]):toBe(true)
		end
	end)

	it("detects a changed value, class, depth and missing property", function()
		local base = Canonical.of(Lib.Document.read(Lib.binaryFixture("three-vector3values")))
		local other = Canonical.of(Lib.Document.read(Lib.binaryFixture("three-vector3values")))
		expect(#Canonical.diff(base, other)):toBe(0)

		other.Items[1].Properties.Value.X += 1
		expect(#Canonical.diff(base, other)):toBe(1)
		other.Items[1].Properties.Value.X -= 1
		other.Items[2].Class = "Other"
		expect(#Canonical.diff(base, other)):toBe(1)
		other.Items[2].Class = base.Items[2].Class
		other.Items[3].Properties.Name = nil
		expect(#Canonical.diff(base, other) >= 1):toBeTruthy()
	end)

	it("detects a differently ordered hierarchy", function()
		local a = Canonical.of(Lib.Document.read(Lib.binaryFixture("three-nested-folders")))
		local b = Canonical.of(Lib.Document.read(Lib.binaryFixture("three-nested-folders")))
		b.Items[2].Depth += 1
		expect(#Canonical.diff(a, b) >= 1):toBeTruthy()
	end)
end)
