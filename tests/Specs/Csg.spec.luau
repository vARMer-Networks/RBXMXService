--!nonstrict
-- CSG serialization inspection, PartOperationAsset decoding, and reconstruction
-- orchestration tests.
-- Note: Mock GeometryService tests orchestration only; actual geometry,
-- collision, and SubstituteGeometry behavior require Roblox Studio verification.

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

local function modelWithPartsRbxm(names: {string})
	local partRefs = {}
	local parents = { { 0, -1 } }
	for i = 1, #names do
		partRefs[i] = i
		table.insert(parents, { i, 0 })
	end
	return B.file({
		classes = { { 0, "Model", { 0 } }, { 1, "Part", partRefs } },
		props = { { 1, "Name", 0x01, B.strings(names) } },
		parents = parents,
	})
end

local function partOperationAssetRbxm(childData: string?, childData2: string?)
	local props = {}
	if childData ~= nil then
		table.insert(props, { 0, "ChildData", 0x01, B.strings({ childData }) })
	end
	if childData2 ~= nil then
		table.insert(props, { 0, "ChildData2", 0x01, B.strings({ childData2 }) })
	end
	return B.file({
		classes = { { 0, "PartOperationAsset", { 0 } } },
		props = props,
		parents = { { 0, -1 } },
	})
end

local function fakeGeometry(log, shouldFail: boolean?)
	local function record(method, base, others, options)
		local names = { base.Name }
		local classes = { base.ClassName }
		for _, o in ipairs(others) do
			table.insert(names, o.Name)
			table.insert(classes, o.ClassName)
		end
		table.insert(log, { Method = method, Base = base.Name, Others = names, Classes = classes, Options = options })
		if shouldFail then
			error("simulated GeometryService failure")
		end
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

	it("recognizes CSGK keys and unsupported CSGMDL / CSGPHS versions", function()
		local k = CsgInspector.inspectMesh("CSGKabcdef")
		expect(k.Kind):toBe("CSGK")
		expect(k.Key):toBe("abcdef")

		local badMesh = CsgInspector.inspectMesh("CSGMDL\x63\x00\x00\x00")
		expect(badMesh.Kind):toBe("CSGMDL")
		expect(badMesh.Supported):toBe(false)

		local badPhs = CsgInspector.inspectPhysics("CSGPHS\x63\x00\x00\x00")
		expect(badPhs.Kind):toBe("CSGPHS")
		expect(badPhs.Supported):toBe(false)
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

	it("collects all header-recognized candidates in priority order", function()
		local rbxm = partRbxm({ "A", "B" })
		local valid, inspected = CsgInspector.collectChildCandidates({
			{ Name = "ChildData", Data = "" },
			{ Name = "ChildData2", Data = "<roblox!CORRUPT" },
			{ Name = "AssetData", Data = rbxm },
		})
		expect(#valid):toBe(2)
		expect(valid[1].Name):toBe("ChildData2")
		expect(valid[2].Name):toBe("AssetData")
		expect(inspected[1].Kind):toBe("Empty")
	end)
end)

describe("CSG reconstruction orchestration", function()
	it("reconstructs UnionOperation from ChildData and preserves Name, Size, CFrame and PivotOffset", function()
		local log = {}
		local inner = partRbxm({ "PosA", "PosB" })
		local cf = CFrame.new(10, 20, 30)
		local pivot = CFrame.new(1, -2, 3)
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "Name", 0x01, B.strings({ "MyUnion" }) },
				{ 0, "size", 0x0E, B.vector3s({ { 8, 4, 2 } }) },
				{ 0, "CFrame", 0x10, B.cframes({ { cf.X, cf.Y, cf.Z, 1, 0, 0, 0, 1, 0, 0, 0, 1 } }) },
				{ 0, "PivotOffset", 0x10, B.cframes({ { pivot.X, pivot.Y, pivot.Z, 1, 0, 0, 0, 1, 0, 0, 0, 1 } }) },
				{ 0, "ChildData", 0x01, B.strings({ inner }) },
			},
			parents = { { 0, -1 } },
		})
		local roots, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(#roots):toBe(1)
		expect(roots[1].Name):toBe("MyUnion")
		expect(roots[1].Size):toBe(Vector3.new(8, 4, 2))
		expect(roots[1].CFrame):toBe(cf)
		expect(roots[1].PivotOffset):toBe(pivot)
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(#log):toBe(1)
		expect(log[1].Method):toBe("UnionAsync")
	end)

	it("falls back to ChildData2 when ChildData has a corrupt RBXM header", function()
		local log = {}
		local inner = partRbxm({ "P1", "P2" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "ChildData", 0x01, B.strings({ "<roblox!CORRUPT" }) },
				{ 0, "ChildData2", 0x01, B.strings({ inner }) },
			},
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(log[1].Method):toBe("UnionAsync")
		local sawRejected = false
		for _, w in ipairs(report.Warnings) do
			if w.Category == "CsgCandidateRejected" then sawRejected = true end
		end
		expect(sawRejected):toBe(true)
	end)

	it("decodes PartOperationAsset envelopes from AssetData", function()
		local log = {}
		local inner = partRbxm({ "A1", "A2" })
		local envelope = partOperationAssetRbxm("", inner)
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "AssetData", 0x01, B.strings({ envelope }) },
			},
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(log[1].Method):toBe("UnionAsync")
	end)

	it("warns on malformed AssetData PartOperationAsset envelope", function()
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = { { 0, "AssetData", 0x01, B.strings({ "<roblox!CORRUPT" }) } },
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry({}) } })
		expect(report.Statistics.CsgReconstructed):toBe(0)
		expect(report.Warnings[1].Category):toBe("CsgAssetInvalid")
	end)

	it("reconstructs cloud-backed PartOperationAsset via AssetFetcher in Strict mode", function()
		local log = {}
		local fetched = nil
		local inner = partRbxm({ "C1", "C2" })
		local envelope = partOperationAssetRbxm(inner)
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "AssetId", 0x01, B.strings({ "https://www.roblox.com//asset/?id=777" }) },
			},
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, {
			Strict = true,
			Services = {
				GeometryService = fakeGeometry(log),
				AssetFetcher = function(id)
					fetched = id
					return envelope
				end,
			},
		})
		expect(fetched):toBe(777)
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(report.Success):toBe(true)
	end)

	it("handles invalid AssetFetcher return values gracefully", function()
		for _, badReturn in ipairs({ 12345, {}, "" }) do
			local outer = B.file({
				classes = { { 0, "UnionOperation", { 0 } } },
				props = { { 0, "AssetId", 0x01, B.strings({ "rbxassetid://888" }) } },
				parents = { { 0, -1 } },
			})
			local _, report = load(outer, {
				Services = {
					GeometryService = fakeGeometry({}),
					AssetFetcher = function() return badReturn end,
				},
			})
			expect(report.Statistics.CsgReconstructed):toBe(0)
			expect(#report.Warnings >= 1):toBe(true)
		end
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

	it("unwraps nested NegateOperation so SubtractAsync never receives NegateOperation directly", function()
		local log = {}
		local negInner = partRbxm({ "Hole" })
		local unionInner = B.file({
			classes = {
				{ 0, "Part", { 0 } },
				{ 1, "NegateOperation", { 1 } },
			},
			props = {
				{ 0, "Name", 0x01, B.strings({ "Body" }) },
				{ 1, "Name", 0x01, B.strings({ "NegativePart" }) },
				{ 1, "ChildData2", 0x01, B.strings({ negInner }) },
			},
			parents = {},
		})
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = { { 0, "ChildData2", 0x01, B.strings({ unionInner }) } },
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(report.Statistics.CsgReconstructed):toBe(2)
		expect(#log):toBe(1)
		expect(log[1].Method):toBe("SubtractAsync")
		expect(log[1].Classes[1]):toBe("Part")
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

	it("collects constituent BaseParts inside Model containers and enforces MaxCsgParts on descendants", function()
		local log = {}
		local inner = modelWithPartsRbxm({ "M1", "M2", "M3" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = { { 0, "ChildData2", 0x01, B.strings({ inner }) } },
			parents = { { 0, -1 } },
		})
		local _, okReport = load(outer, {
			Services = { GeometryService = fakeGeometry(log) },
			Limits = { MaxCsgParts = 3 },
		})
		expect(okReport.Statistics.CsgReconstructed):toBe(1)
		expect(log[1].Method):toBe("UnionAsync")

		expect(function()
			load(outer, {
				Strict = true,
				Services = { GeometryService = fakeGeometry({}) },
				Limits = { MaxCsgParts = 2 },
			})
		end):toThrow("CsgLimitExceeded")
	end)

	it("cleans up temporary instances when GeometryService fails", function()
		Mock.newWorld()
		local inner = partRbxm({ "A", "B" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = { { 0, "ChildData2", 0x01, B.strings({ inner }) } },
			parents = { { 0, -1 } },
		})
		local roots = load(outer, { Services = { GeometryService = fakeGeometry({}, true) } })
		local alive = 0
		for _, inst in ipairs(Mock.world.created) do
			if inst ~= roots[1] and rawget(inst, "_destroyed") ~= true then
				alive += 1
			end
		end
		expect(alive):toBe(0)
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

	it("passes serialized CollisionFidelity and RenderFidelity to GeometryService", function()
		local inner = partRbxm({ "A", "B" })
		local cases = {
			{ cfNum = 0, cf = Enum.CollisionFidelity.Default, rfNum = 0, rf = Enum.RenderFidelity.Automatic },
			{ cfNum = 1, cf = Enum.CollisionFidelity.Hull, rfNum = 1, rf = Enum.RenderFidelity.Precise },
			{ cfNum = 2, cf = Enum.CollisionFidelity.Box, rfNum = 2, rf = Enum.RenderFidelity.Performance },
			{ cfNum = 3, cf = Enum.CollisionFidelity.PreciseConvexDecomposition, rfNum = 1, rf = Enum.RenderFidelity.Precise },
			{ cfNum = 4, cf = Enum.CollisionFidelity.Tunable, rfNum = 0, rf = Enum.RenderFidelity.Automatic },
		}
		for _, case in ipairs(cases) do
			local log = {}
			local outer = B.file({
				classes = { { 0, "UnionOperation", { 0 } } },
				props = {
					{ 0, "CollisionFidelity", 0x12, B.interleaveU32({ case.cfNum }) },
					{ 0, "RenderFidelity", 0x12, B.interleaveU32({ case.rfNum }) },
					{ 0, "ChildData2", 0x01, B.strings({ inner }) },
				},
				parents = { { 0, -1 } },
			})
			local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
			expect(report.Statistics.CsgReconstructed):toBe(1)
			expect(log[1].Options.CollisionFidelity):toBe(case.cf)
			expect(log[1].Options.RenderFidelity):toBe(case.rf)
		end
	end)

	it("falls back safely and reports diagnostics for invalid serialized fidelity values", function()
		local log = {}
		local inner = partRbxm({ "A", "B" })
		local outer = B.file({
			classes = { { 0, "UnionOperation", { 0 } } },
			props = {
				{ 0, "CollisionFidelity", 0x12, B.interleaveU32({ 99 }) },
				{ 0, "RenderFidelity", 0x12, B.interleaveU32({ 99 }) },
				{ 0, "ChildData2", 0x01, B.strings({ inner }) },
			},
			parents = { { 0, -1 } },
		})
		local _, report = load(outer, { Services = { GeometryService = fakeGeometry(log) } })
		expect(report.Statistics.CsgReconstructed):toBe(1)
		expect(log[1].Options.CollisionFidelity):toBe(Enum.CollisionFidelity.Default)
		expect(log[1].Options.RenderFidelity):toBe(Enum.RenderFidelity.Automatic)
		expect(#report.Errors >= 2):toBe(true)
	end)

	it("rolls back part accounting when a candidate fails after constructing BaseParts", function()
		local CsgReconstructor = require(script.Parent.Parent.Parent.vLoader.Core.CsgReconstructor)
		local Context = require(script.Parent.Parent.Parent.vLoader.Core.Context)

		Mock.newWorld()
		local log = {}
		local ctx = Context.new({
			Limits = { MaxCsgParts = 3 },
			Services = { GeometryService = fakeGeometry(log) },
		})

		-- Seed one previously counted instance from an earlier successful load.
		local prior = Instance.new("Part")
		ctx:track(prior)
		ctx._csg = {
			Depth = 0,
			Operations = 0,
			Parts = 1,
			NegatedSolids = {},
			Counted = { [prior] = true },
		}

		local target = Instance.new("UnionOperation")
		target.Name = "FallbackUnion"
		local inner = partRbxm({ "P1", "P2" })
		local item = {
			Class = "UnionOperation",
			Referent = "RBX0",
			Properties = {
				{ Name = "ChildData", Type = "String", Value = inner },
				{ Name = "ChildData2", Type = "String", Value = inner },
				{ Name = "AssetData", Type = "String", Value = inner },
			},
		}

		local attempt = 0
		local failedCreated = {}
		local ok = CsgReconstructor.reconstruct(ctx, target, item, function(nestedCtx, _, _, onConstruct)
			attempt += 1
			if attempt <= 2 then
				-- Fail twice after constructing 2 parts each time; without rollback
				-- this would exhaust MaxCsgParts (1 + 2 = 3, then 4 > 3).
				local p1 = Instance.new("Part")
				nestedCtx:track(p1)
				table.insert(failedCreated, p1)
				onConstruct(p1)
				local p2 = Instance.new("Part")
				nestedCtx:track(p2)
				table.insert(failedCreated, p2)
				onConstruct(p2)
				error("simulated candidate parse failure #" .. attempt, 0)
			end
			local a = Instance.new("Part")
			local b = Instance.new("Part")
			nestedCtx:track(a)
			nestedCtx:track(b)
			onConstruct(a)
			onConstruct(b)
			return { a, b }
		end)

		expect(ok):toBe(true)
		expect(attempt):toBe(3)
		-- Prior instance stays counted; only the 2 parts from candidate #3 were added.
		expect(ctx._csg.Parts):toBe(3)
		expect(ctx._csg.Counted[prior]):toBe(true)
		for _, inst in ipairs(failedCreated) do
			expect(rawget(inst, "_destroyed")):toBe(true)
			expect(ctx._csg.Counted[inst]):toBeNil()
		end
		expect(rawget(prior, "_destroyed")):toBeNil()
		expect(#log):toBe(1)
		expect(log[1].Method):toBe("UnionAsync")
	end)
end)
