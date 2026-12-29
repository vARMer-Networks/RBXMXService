--!nonstrict
-- CSG serialization inspection and reconstruction orchestration tests.
-- Note: Mock GeometryService tests orchestration only; real geometry
-- correctness is verified in live Roblox Studio.

local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local B = Lib.B
local vLoader, Mock = Lib.vLoader, Lib.Mock
local CsgInspector = require(script.Parent.Parent.Parent.vLoader.Serialization.CsgInspector)
local describe, it, expect = T.describe, T.it, T.expect

local function xorEncode(plain: string): string
	local key = CsgInspector.XOR_KEY
	local out = table.create(#plain)
	for i = 1, #plain do
		out[i] = string.char(bit32.bxor(string.byte(plain, i), key[((i - 1) % #key) + 1]))
	end
	return table.concat(out)
end

local function partRbxm(names: {string}, tags: {string}?)
	local refs = {}
	for i = 1, #names do refs[i] = i - 1 end
	local props = {
		{ 0, "Name", 0x01, B.strings(names) },
	}
	if tags then
		table.insert(props, { 0, "Tags", 0x01, B.strings(tags) })
	end
	return B.file({
		classes = { { 0, "Part", refs } },
		props = props,
		parents = {},
	})
end

local function fakeGeometry(log)
	local function record(method, base, others, options)
		local names = { base.Name }
		for _, o in ipairs(others) do table.insert(names, o.Name) end
		table.insert(log, { Method = method, Base = base.Name, Others = names, Options = options })
		local out = Instance.new(method == "IntersectAsync" and "IntersectOperation" or "UnionOperation")
		out.Name = "GS_" .. method
		out.Size = Vector3.new(2, 2, 2)
		return { out }
	end
	return {
		UnionAsync = function(_, base, others, opts) return record("UnionAsync", base, others, opts) end,
		IntersectAsync = function(_, base, others, opts) return record("IntersectAsync", base, others, opts) end,
		SubtractAsync = function(_, base, others, opts) return record("SubtractAsync", base, others, opts) end,
	}
end

local function load(data, options)
	options = options or {}
	options.WaitInterval = 0
	return vLoader.load(data, options)
end

describe("CSG inspector", function()
	it("decodes 31-byte XOR CSGMDL v2 and v4 headers", function()
		local v2 = xorEncode("CSGMDL\x02\x00\x00\x00" .. string.rep("\0", 32))
		local info2 = CsgInspector.inspectMesh(v2)
		expect(info2.Kind):toBe("CSGMDL")
		expect(info2.Version):toBe(2)
		expect(info2.Obfuscated):toBe(true)
		expect(info2.Supported):toBe(true)

		local v4 = xorEncode("CSGMDL\x04\x00\x00\x00" .. string.rep("\0", 32))
		local info4 = CsgInspector.inspectMesh(v4)
		expect(info4.Kind):toBe("CSGMDL")
		expect(info4.Version):toBe(4)
		expect(info4.BodyFormat):toBe("Legacy")
		expect(info4.VertexStride):toBe(84)
	end)

	it("detects un-obfuscated CSGMDL8 without assuming legacy XOR body", function()
		local v8 = "CSGMDL\x08\x00\x00\x00" .. string.rep("\xAB", 20)
		local info = CsgInspector.inspectMesh(v8)
		expect(info.Kind):toBe("CSGMDL")
		expect(info.Version):toBe(8)
		expect(info.Obfuscated):toBe(false)
		expect(info.BodyFormat):toBe("CSGMDL8")
		expect(info.Supported):toBe(true)
	end)

	it("recognizes CSGK keys and unsupported CSGMDL versions", function()
		local k = CsgInspector.inspectMesh("CSGKabcdef")
		expect(k.Kind):toBe("CSGK")
		expect(k.Key):toBe("abcdef")

		local bad = CsgInspector.inspectMesh("CSGMDL\x63\x00\x00\x00")
		expect(bad.Kind):toBe("CSGMDL")
		expect(bad.Supported):toBe(false)
	end)

	it("classifies CSGPHS v0 BLOCK and v6/v8 payloads", function()
		local b = CsgInspector.inspectPhysics("CSGPHS\x00\x00\x00\x00BLOCK")
		expect(b.Kind):toBe("CSGPHS")
		expect(b.Version):toBe(0)
		expect(b.Block):toBe(true)

		local p6 = CsgInspector.inspectPhysics("CSGPHS\x06\x00\x00\x00data")
		expect(p6.Kind):toBe("CSGPHS")
		expect(p6.Version):toBe(6)
		expect(p6.Supported):toBe(true)
	end)

	it("parses AssetId URIs and ignores empty/null values", function()
		expect(CsgInspector.parseAssetId("rbxassetid://12345")):toBe(12345)
		expect(CsgInspector.parseAssetId("https://www.roblox.com//asset/?id=2892119179")):toBe(2892119179)
		expect(CsgInspector.parseAssetId("null")):toBeNil()
		expect(CsgInspector.parseAssetId("")):toBeNil()
	end)

	it("selects first valid child payload when primary is empty", function()
		local rbxm = partRbxm({ "A", "B" })
		local selected, inspected = CsgInspector.selectChildPayload({
			{ Name = "ChildData", Data = "" },
			{ Name = "ChildData2", Data = rbxm },
		})
		expect(selected ~= nil):toBe(true)
		expect(selected.Name):toBe("ChildData2")
		expect(selected.Format):toBe("binary")
		expect(inspected[1].Kind):toBe("Empty")
		expect(inspected[2].Kind):toBe("RBXM")
	end)
end)

describe("CSG reconstruction orchestration", function()
	it("reconstructs UnionOperation from ChildData and preserves Name and Size", function()
		local log = {}
		local inner = partRbxm({ "PosA", "PosB" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "Name", 0x01, B.strings({ "MyUnion" }) },
				{ 0, "size", 0x0E, B.vector3s({ { 8, 4, 2 } }) },
				{ 0, "ChildData", 0x01, B.strings({ inner }) },
			},
			parents = { { 0, -1 } },
		})
		local roots, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(#roots):toBe(1)
		expect(roots[1].Name):toBe("MyUnion")
		expect(roots[1].Size):toBe(Vector3.new(8, 4, 2))
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(#log):toBe(1)
		expect(log[1].Method):toBe("UnionAsync")
	end)

	it("falls back to ChildData2 when ChildData is empty", function()
		local log = {}
		local inner = partRbxm({ "P1", "P2" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "ChildData", 0x01, B.strings({ "" }) },
				{ 0, "ChildData2", 0x01, B.strings({ inner }) },
			},
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(log[1].Method):toBe("UnionAsync")
	end)

	it("uses IntersectAsync for IntersectOperation", function()
		local log = {}
		local inner = partRbxm({ "A", "B" })
		local outer = B.file({
			classes = { { 0, "IntersectOperation", { 0 } } },
			props = { { 0, "ChildData2", 0x01, B.strings({ inner }) } },
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(log[1].Method):toBe("IntersectAsync")
	end)

	it("subtracts rbxNegated tagged parts from UnionOperation", function()
		local log = {}
		local inner = partRbxm({ "Body", "Cut" }, { "", "rbxNegated" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = { { 0, "ChildData2", 0x01, B.strings({ inner }) } },
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(log[1].Method):toBe("SubtractAsync")
	end)

	it("reconstructs cloud-backed AssetId through injectable AssetFetcher", function()
		local log = {}
		local fetched = nil
		local inner = partRbxm({ "C1", "C2" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "AssetId", 0x01, B.strings({ "https://www.roblox.com//asset/?id=777" }) },
			},
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, {
			Services = {
				GeometryService = fakeGeometry(log),
				AssetFetcher = function(id)
					fetched = id
					return inner
				end,
			},
		})
		expect(fetched):toBe(777)
		expect(report.Statistics.CsgReconstructed):toBe(1)
	end)

	it("warns gracefully when cloud AssetFetcher is missing", function()
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = { { 0, "AssetId", 0x01, B.strings({ "rbxassetid://999" }) } },
			parents = { { 0, -1 } },
		})
		local roots, report = load(outer)
		expect(#roots):toBe(1)
		expect(report.Statistics.CsgReconstructed):toBe(0)
		expect(#report.Warnings >= 1):toBe(true)
	end)

	it("enforces CSG payload size limit and strict mode rollback", function()
		local inner = partRbxm({ "A", "B" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = { { 0, "ChildData", 0x01, B.strings({ inner }) } },
			parents = { { 0, -1 } },
		})
		expect(function()
			load(outer, { Strict = true, Limits = { MaxCsgPayloadSize = 10 } })
		end):toThrow("CsgLimitExceeded")
	end)
end)
