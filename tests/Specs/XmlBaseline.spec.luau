--!nonstrict
-- Loading every Studio RBXMX fixture must still produce exactly what the
-- original (pre-RBXM) loader produced. tests/Data/XmlBaseline.luau holds the
-- fingerprints recorded from that original code; regenerate with
-- tools/gen-xml-baseline.py only when an XML behaviour change is intended.
local T = require(script.Parent.Parent.Framework)
local Mock = require(script.Parent.Parent.Mock.RobloxMock)
local Fixtures = require(script.Parent.Parent.FixtureData)
local Fingerprint = require(script.Parent.Parent.Helpers.XmlFingerprint)
local Baseline = require(script.Parent.Parent.Data.XmlBaseline)
local vLoader = require(script.Parent.Parent.Parent.vLoader)
local describe, it, expect = T.describe, T.it, T.expect

local names = {}
for path in pairs(Fixtures) do
	local name = string.match(path, "^models/([^/]+)/xml%.rbxmx$")
	if name then table.insert(names, name) end
end
table.sort(names)

-- Intentional XML behaviour changes since the baseline was recorded.
local Changed = {
	-- PhysicalProperties now honours <AcousticAbsorption> (it used to be dropped).
	["physical-properties-acoustics"] = true,
}

describe("XML baseline", function()
	it("dumps fingerprints for generating the baseline", function()
		if not __DUMP_BASELINE then
			return
		end
		for _, name in ipairs(names) do
			Mock.newWorld()
			print("BASELINE " .. name .. " " .. Fingerprint.of(vLoader, Fixtures["models/" .. name .. "/xml.rbxmx"]))
		end
	end)

	for _, name in ipairs(names) do
		it(name .. " loads exactly as the original loader did", function()
			if __DUMP_BASELINE then
				return
			end
			local expected = Baseline[name]
			expect(expected ~= nil):toBe(true)
			if Changed[name] then
				return
			end
			expect(Fingerprint.of(vLoader, Fixtures["models/" .. name .. "/xml.rbxmx"])):toBe(expected)
		end)
	end

	it("covers every fixture", function()
		if __DUMP_BASELINE then
			return
		end
		expect(#names > 40):toBe(true)
		for _, name in ipairs(names) do
			expect(Baseline[name] ~= nil):toBe(true)
		end
	end)

	it("now honours AcousticAbsorption", function()
		if __DUMP_BASELINE then
			return
		end
		local roots = vLoader.load(Fixtures["models/physical-properties-acoustics/xml.rbxmx"], { WaitInterval = 0 })
		local found = false
		for _, root in ipairs(roots) do
			local physics = rawget(root, "_props").CustomPhysicalProperties
			if physics and physics.AcousticAbsorption ~= 1 then found = true end
		end
		expect(found):toBe(true)
	end)
end)
