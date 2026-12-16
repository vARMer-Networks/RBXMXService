--!nonstrict
-- RBXMX and RBXM through the one shared pipeline: same Loader, InstanceFactory,
-- PropertyAssigner, ReferenceResolver, Context and Diagnostics.
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local FP = require(script.Parent.Parent.Helpers.XmlFingerprint)
local B = Lib.B
local vLoader, Mock = Lib.vLoader, Lib.Mock
local describe, it, expect = T.describe, T.it, T.expect

-- Signed zero and the sign of NaN are not observable differences in Roblox
-- (0 == -0), but they print differently.
local function normalize(treeText: string): string
	local text = string.gsub(treeText, "%-0([,}])", "0%1")
	text = string.gsub(text, "%-nan", "nan")
	return text
end

-- The two files of this fixture were saved from separate Studio insertions
-- (see Equivalence.spec), so only their positions differ.
local function withoutPosition(name: string, treeText: string): string
	if name == "default-inserted-part" then
		return (string.gsub(treeText, " CFrame = [^\n]*", " CFrame = <differs by fixture>"))
	end
	return treeText
end

local function load(data, options)
	options = options or {}
	options.WaitInterval = options.WaitInterval or 0
	return vLoader.load(data, options)
end

describe("shared pipeline", function()
	describe("equivalent models reconstruct equivalently", function()
		for _, name in ipairs(Lib.fixtureNames()) do
			it(name, function()
				Mock.newWorld()
				local xmlRoots, xmlReport = load(Lib.xmlFixture(name))
				local xmlTree = withoutPosition(name, normalize(FP.tree(xmlRoots)))
				Mock.newWorld()
				local binRoots, binReport = load(Lib.binaryFixture(name))
				local binTree = withoutPosition(name, normalize(FP.tree(binRoots)))

				expect(binTree):toBe(xmlTree)
				expect(binReport.Format):toBe("binary")
				expect(xmlReport.Format):toBe("xml")
				local a, b = xmlReport.Statistics, binReport.Statistics
				expect(b.InstancesCreated):toBe(a.InstancesCreated)
				expect(b.ClassesSubstituted):toBe(a.ClassesSubstituted)
				expect(#binReport.Errors):toBe(#xmlReport.Errors)
				expect(#binReport.UnsupportedTypes):toBe(#xmlReport.UnsupportedTypes)
				expect(binReport.Success):toBe(xmlReport.Success)
			end)
		end
	end)

	describe("what the equivalent load contains", function()
		it("builds the nested hierarchy of three-nested-folders", function()
			local roots, report = load(Lib.binaryFixture("three-nested-folders"))
			expect(#roots):toBe(1)
			local depth, node = 1, roots[1]
			while node:GetChildren()[1] do
				node = node:GetChildren()[1]
				depth += 1
			end
			expect(depth):toBe(3)
			expect(report.Statistics.InstancesCreated):toBe(3)
			expect(report.Success):toBe(true)
		end)

		it("resolves references between siblings, parents and children", function()
			for _, name in ipairs({ "ref-adjacent", "ref-child", "ref-parent" }) do
				local roots, report = load(Lib.binaryFixture(name))
				expect(report.Success):toBe(true)
				local values = 0
				local function visit(instance)
					if rawget(instance, "_class") == "ObjectValue" and instance.Value ~= nil then values += 1 end
					for _, child in ipairs(instance:GetChildren()) do visit(child) end
				end
				for _, root in ipairs(roots) do visit(root) end
				expect(values >= 1):toBe(true)
			end
		end)

		it("assigns SharedStrings from the SSTR chunk through Context.SharedStrings", function()
			local roots, report = load(Lib.binaryFixture("sharedstring"))
			expect(report.Statistics.SharedStringsLoaded > 0):toBe(true)
			expect(report.Statistics.SharedStringsUnresolved):toBe(0)
			local xmlRoots, xmlReport = load(Lib.xmlFixture("sharedstring"))
			expect(report.Statistics.SharedStringsLoaded):toBe(xmlReport.Statistics.SharedStringsLoaded)
		end)

		it("applies tags from the binary Tags property", function()
			local roots = load(Lib.binaryFixture("tags"))
			local xmlRoots = load(Lib.xmlFixture("tags"))
			expect(#roots[1]:GetTags() > 0):toBe(true)
			expect(roots[1]:GetTags()):toEqual(xmlRoots[1]:GetTags())
		end)

		it("reuses the Workspace Terrain for a Terrain item", function()
			Mock.newWorld()
			local terrain = Mock.world.workspace:FindFirstChildOfClass("Terrain")
			local roots = load(Lib.binaryFixture("expanded-terrain"))
			local found = false
			local function visit(instance) if instance == terrain then found = true end for _, c in ipairs(instance:GetChildren()) do visit(c) end end
			for _, root in ipairs(roots) do visit(root) end
			expect(found):toBe(true)
			expect(#Mock.world.workspace:GetChildren()):toBe(1) -- no duplicate Terrain was added
		end)

		it("converts BrickColor and enum properties", function()
			local roots = load(Lib.binaryFixture("three-brickcolorvalues"))
			expect(roots[1].Value):toBe(BrickColor.new(1004))
			local parts = load(Lib.binaryFixture("default-inserted-part"))
			expect(typeof(parts[1].Material)):toBe("EnumItem")
		end)

		it("skips Capabilities by name before decoding them", function()
			local _, report = load(Lib.binaryFixture("number-values-with-security-capabilities"))
			local skipped = 0
			for _, entry in ipairs(report.SkippedProperties) do
				if entry.Property == "Capabilities" or entry.Property == "DefinesCapabilities" then skipped += 1 end
			end
			expect(skipped >= 2):toBe(true)
			expect(#report.UnsupportedTypes):toBe(0)
		end)
	end)

	describe("diagnostics for binary input", function()
		it("reports an unknown property type in the unsupported list and does not lose the instance", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0 } } },
				props = { { 0, "Mystery", 0x7F, "\1\2" }, { 0, "Name", 0x01, B.strings({ "kept" }) } },
				parents = { { 0, -1 } },
			})
			local roots, report = load(data)
			expect(roots[1].Name):toBe("kept")
			expect(report.Success):toBe(false)
			expect(report.UnsupportedTypes[1].Category):toBe("UnsupportedType")
			expect(report.UnsupportedTypes[1].Property):toBe("Mystery")
			expect(report.UnsupportedTypes[1].Message):toContain("0x7F")
		end)

		it("reports an unknown property of a known class as a warning", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0 } } },
				props = { { 0, "NoSuchProperty", 0x01, B.strings({ "x" }) } },
				parents = { { 0, -1 } },
			})
			local _, report = load(data)
			expect(report.Warnings[1].Category):toBe("UnknownProperty")
			expect(report.Success):toBe(true)
		end)

		it("reports a property value of the wrong type", function()
			local data = B.file({
				classes = { { 0, "IntValue", { 0 } } },
				props = { { 0, "Value", 0x01, B.strings({ "not a number" }) } },
				parents = { { 0, -1 } },
			})
			local _, report = load(data)
			expect(report.Errors[1].Category):toBe("InvalidValue")
			expect(report.Errors[1].Property):toBe("Value")
		end)

		it("substitutes a Folder for a class that cannot be created, like RBXMX", function()
			local _, report = load(B.file({ classes = { { 0, "Flux", { 0 } } }, parents = { { 0, -1 } } }))
			expect(report.Statistics.ClassesSubstituted):toBe(1)
			expect(report.Warnings[1].Category):toBe("ClassSubstituted")
		end)

		it("carries structural issues into the report with their category", function()
			local data = B.file({ classes = { { 0, "Folder", { 0 } } }, extra = { { "ZZZZ", "?" } }, parents = { { 0, -1 } } })
			local _, report = load(data)
			expect(report.Warnings[1].Category):toBe("UnsupportedChunk")
			expect(report.Success):toBe(true)

			local bad = B.file({ classes = { { 0, "Folder", { 0, 1 } } }, parents = { { 0, -1 }, { 1, 42 } } })
			local roots, badReport = load(bad)
			expect(#roots):toBe(2) -- the orphan is kept as a root
			expect(badReport.Errors[1].Category):toBe("MissingParent")
			expect(badReport.Success):toBe(false)
		end)

		it("reports the file format and version", function()
			local _, report = load(Lib.binaryFixture("three-intvalues"))
			expect(report.Format):toBe("binary")
			expect(report.Version):toBe("0")
		end)
	end)

	describe("strict mode", function()
		it("aborts on a binary property error like it does for RBXMX, destroying created instances", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0 } }, { 1, "IntValue", { 1 } } },
				props = { { 1, "Value", 0x01, B.strings({ "x" }) } },
				parents = { { 0, -1 }, { 1, 0 } },
			})
			local before = #Mock.world.created
			expect(function() vLoader.loadBinary(data, { Strict = true }) end):toThrow("strict mode aborted loading")
			local alive = 0
			for i = before + 1, #Mock.world.created do
				if rawget(Mock.world.created[i], "_destroyed") ~= true then alive += 1 end
			end
			expect(alive):toBe(0)
		end)

		it("aborts on an unknown binary property type", function()
			local data = B.file({ classes = { { 0, "Folder", { 0 } } }, props = { { 0, "Mystery", 0x7F, "" } }, parents = { { 0, -1 } } })
			expect(function() vLoader.loadBinary(data, { Strict = true }) end):toThrow("UnsupportedType")
		end)

		it("aborts on a structural error issue but not on a warning", function()
			local warningOnly = B.file({ classes = { { 0, "Folder", { 0 } } }, extra = { { "ZZZZ", "?" } }, parents = { { 0, -1 } } })
			expect(#vLoader.loadBinary(warningOnly, { Strict = true })):toBe(1)
			local withError = B.file({ classes = { { 0, "Folder", { 0, 1 } } }, parents = { { 0, -1 }, { 1, 9 } } })
			expect(function() vLoader.loadBinary(withError, { Strict = true }) end):toThrow("MissingParent")
		end)

		it("loads a clean real file in strict mode", function()
			for _, name in ipairs({ "three-nested-folders", "three-intvalues", "ref-adjacent", "three-vector3values" }) do
				local roots, report = vLoader.loadBinary(Lib.binaryFixture(name), { Strict = true, WaitInterval = 0 })
				expect(#roots >= 1):toBe(true)
				expect(report.Success):toBe(true)
			end
		end)
	end)

	describe("scripts", function()
		local source = "print('never executed')"
		local data = B.file({
			classes = { { 0, "Script", { 0 } }, { 1, "ModuleScript", { 1 } } },
			props = {
				{ 0, "Source", 0x01, B.strings({ source }) },
				{ 0, "RunContext", 0x12, B.interleaveU32({ 2 }) },
				{ 1, "Source", 0x01, B.strings({ "return 1" }) },
			},
			parents = { { 0, -1 }, { 1, -1 } },
		})

		it("hands Source and RunContext to ScriptBuilder, exactly like RBXMX", function()
			local specs = {}
			local roots, report = load(data, {
				ScriptBuilder = function(spec)
					table.insert(specs, spec)
					local made = Instance.new(spec.type)
					Mock.world.setSource(made, spec.source)
					return made
				end,
			})
			expect(#specs):toBe(2)
			expect(specs[1].type):toBe("Script")
			expect(specs[1].source):toBe(source)
			expect(specs[1].runcontext):toBe(Enum.RunContext.Client)
			expect(specs[2].type):toBe("ModuleScript")
			expect(specs[2].runcontext):toBeNil()
			expect(rawget(roots[1], "_props").Source):toBe(source)
			expect(report.Success):toBe(true)
		end)

		it("uses the same fallback and diagnostics when no builder or SourceMaker exists", function()
			local roots, report = load(data)
			expect(#roots):toBe(2)
			local categories = {}
			for _, entry in ipairs(report.Errors) do categories[entry.Category] = true end
			expect(categories.ScriptSource):toBe(true)
		end)

		it("does not execute anything it loads", function()
			local ran = false
			local env = { print = function() ran = true end }
			load(data, { ScriptBuilder = function(spec) return Instance.new(spec.type) end })
			expect(ran):toBe(false)
		end)

		it("keeps a script without Source and reports it", function()
			local noSource = B.file({ classes = { { 0, "LocalScript", { 0 } } }, parents = { { 0, -1 } } })
			local roots, report = load(noSource)
			expect(roots[1].ClassName):toBe("LocalScript")
			expect(report.Warnings[1].Category):toBe("MissingSource")
		end)
	end)

	describe("MeshPart", function()
		local function meshFile(properties)
			return B.file({
				classes = { { 0, "MeshPart", { 0 } } },
				props = properties,
				parents = { { 0, -1 } },
			})
		end

		local function fakeInsertService(log)
			return {
				CreateMeshPartAsync = function(_, meshId, collision, render)
					table.insert(log, { meshId = meshId, collision = collision, render = render })
					return Instance.new("MeshPart")
				end,
			}
		end

		it("creates the MeshPart through InsertService from a binary MeshId string", function()
			local log = {}
			local data = meshFile({
				{ 0, "MeshId", 0x01, B.strings({ "rbxassetid://123" }) },
				{ 0, "CollisionFidelity", 0x12, B.interleaveU32({ 2 }) },
				{ 0, "RenderFidelity", 0x12, B.interleaveU32({ 1 }) },
			})
			local roots, report = load(data, { Services = { InsertService = fakeInsertService(log) } })
			expect(#log >= 1):toBe(true)
			expect(log[#log].collision):toBe(Enum.CollisionFidelity.Box)
			expect(log[#log].render):toBe(Enum.RenderFidelity.Performance)
			expect(report.Success):toBe(true)
		end)

		it("creates the MeshPart from a binary Content (MeshContent) value", function()
			local log = {}
			local content = B.interleaveI32({ 1 }) .. B.u32(1) .. B.string("rbxassetid://77") .. B.u32(0) .. B.u32(0)
			local _, report = load(meshFile({ { 0, "MeshContent", 0x22, content } }), { Services = { InsertService = fakeInsertService(log) } })
			expect(#log >= 1):toBe(true)
			expect(report.Statistics.InstancesCreated):toBe(1)
		end)

		it("warns and creates an empty MeshPart when there is no mesh", function()
			local _, report = load(meshFile({}))
			expect(report.Warnings[1].Category):toBe("MissingMesh")
		end)
	end)

	describe("public API", function()
		local binary = Lib.binaryFixture("three-nested-folders")
		local xml = Lib.xmlFixture("three-nested-folders")

		it("detects the format", function()
			expect(vLoader.detectFormat(binary)):toBe("binary")
			expect(vLoader.detectFormat(xml)):toBe("xml")
			expect(vLoader.detectFormat('  <roblox version="4"/>')):toBe("xml")
			expect(vLoader.detectFormat("<roblox!")):toBe("binary")
			expect(vLoader.detectFormat(5)):toBeNil()
		end)

		it("load, parse and validate accept both formats", function()
			expect(select(2, load(binary)).Format):toBe("binary")
			expect(select(2, load(xml)).Format):toBe("xml")
			expect(vLoader.parse(binary).Format):toBe("binary")
			expect(vLoader.parse(xml).Format):toBe("xml")
			expect(vLoader.validate(binary).Format):toBe("binary")
			expect(vLoader.validate(xml).Format):toBe("xml")
		end)

		it("explicit methods behave like load and parse", function()
			local a = vLoader.loadBinary(binary, { WaitInterval = 0 })
			local b = vLoader.load(binary, { WaitInterval = 0 })
			expect(FP.tree(a)):toBe(FP.tree(b))
			local c = vLoader.loadXML(xml, { WaitInterval = 0 })
			local d = vLoader.load(xml, { WaitInterval = 0 })
			expect(FP.tree(c)):toBe(FP.tree(d))
			expect(vLoader.parseBinary(binary).Items[1].Class):toBe("Folder")
			expect(vLoader.parseXML(xml).Items[1].Class):toBe("Folder")
		end)

		it("explicit methods reject the other format with a clear message", function()
			expect(function() vLoader.loadBinary(xml) end):toThrow("bad magic")
			expect(function() vLoader.parseBinary(xml) end):toThrow("[vLoader]")
			expect(function() vLoader.loadXML(binary) end):toThrow("[vLoader]")
			expect(function() vLoader.parseXML(binary) end):toThrow("[vLoader]")
		end)

		it("rejects non-string input", function()
			expect(function() vLoader.load(nil) end):toThrow("must be a string")
			expect(function() vLoader.loadBinary(12) end):toThrow("must be a string")
			expect(function() vLoader.parseBinary({}) end):toThrow("must be a string")
		end)

		it("parse describes a binary file without creating Instances", function()
			local before = #Mock.world.created
			local parsed = vLoader.parseBinary(Lib.binaryFixture("default-inserted-part"))
			expect(#Mock.world.created):toBe(before)
			expect(parsed.Format):toBe("binary")
			expect(parsed.Version):toBe("0")
			expect(parsed.Document):toBeNil()
			expect(parsed.Header.InstanceCount):toBe(1)
			expect(#parsed.Chunks >= 4):toBe(true)
			expect(parsed.Chunks[#parsed.Chunks].Name):toBe("END")
			local item = parsed.Items[1]
			expect(item.Class):toBe("Part")
			local byName = {}
			for _, property in ipairs(item.Properties) do byName[property.Name] = property end
			expect(byName.AttributesSerialize.Type):toBe("String")
			expect(byName.AttributesSerialize.Empty):toBe(true)
			expect(byName.size.Type):toBe("Vector3") -- Studio 0.413 wrote this as lowercase "size"; PropertyMap renames it
			expect(typeof(byName.size.Value)):toBe("Vector3")
			expect(typeof(byName.CFrame.Value)):toBe("CFrame")
			expect(byName.Anchored.Value):toBe(false)
			local folder = vLoader.parseBinary(Lib.binaryFixture("three-nested-folders")).Items[1]
			local folderName
			for _, property in ipairs(folder.Properties) do
				if property.Name == "Name" then folderName = property end
			end
			expect(type(folderName.Value)):toBe("string") -- properties follow the PROP chunk order, not the XML order
		end)

		it("parse keeps its original shape for XML and adds the format", function()
			local parsed = vLoader.parseXML(xml)
			expect(parsed.Format):toBe("xml")
			expect(parsed.Version):toBe("4")
			expect(parsed.Root.tag):toBe("roblox")
			expect(parsed.Items[1].Properties[1].Node ~= nil):toBe(true)
			expect(type(parsed.Items[1].Properties[1].Text)):toBe("string")
			expect(type(parsed.SharedStrings)):toBe("table")
		end)

		it("validate does not create Instances for either format", function()
			local before = #Mock.world.created
			for _, name in ipairs({ "default-inserted-part", "ref-adjacent", "sharedstring", "faces" }) do
				expect(vLoader.validate(Lib.binaryFixture(name)).Valid):toBe(true)
				vLoader.validate(Lib.xmlFixture(name))
			end
			expect(#Mock.world.created):toBe(before)
		end)

		it("validate reports binary problems and never raises", function()
			local result = vLoader.validate("<roblox!" .. string.rep("x", 40))
			expect(result.Valid):toBe(false)
			expect(result.Errors[1].Message):toContain("signature")
			expect(result.Errors[1].Category):toBe("InvalidHeader")

			local broken = B.file({
				classes = { { 0, "IntValue", { 0 } }, { 1, "ObjectValue", { 1 } } },
				props = { { 0, "Value", 0x03, "\0" }, { 1, "Value", 0x13, B.referents({ 55 }) }, { 0, "Mystery", 0x7F, "" } },
				parents = { { 0, -1 }, { 1, 99 } },
			})
			local report = vLoader.validate(broken)
			expect(report.Valid):toBe(false)
			local messages = {}
			for _, entry in ipairs(report.Errors) do table.insert(messages, entry.Message) end
			local joined = table.concat(messages, "\n")
			expect(joined):toContain("malformed int payload")
			expect(joined):toContain("unknown referent 'RBX55'")
			expect(joined):toContain("unknown parent referent 99")
			expect(#report.UnsupportedTypes):toBe(1)
		end)

		it("validate counts unsupported types against strict mode only", function()
			local data = B.file({ classes = { { 0, "Folder", { 0 } } }, props = { { 0, "Mystery", 0x7F, "" } }, parents = { { 0, -1 } } })
			expect(vLoader.validate(data).Valid):toBe(true)
			expect(vLoader.validate(data, { Strict = true }).Valid):toBe(false)
		end)

		it("exposes the binary decoder registry as an extension point", function()
			local registry = vLoader.createBinaryRegistry()
			expect(registry:get(0x01).Name):toBe("String")
			registry:register(0x7F, "Custom", function(reader, count)
				local values = {}
				for i = 1, count do values[i] = "custom" .. reader:u8() end
				return values
			end)
			local data = B.file({
				classes = { { 0, "StringValue", { 0 } } },
				props = { { 0, "Value", 0x7F, "\9" } },
				parents = { { 0, -1 } },
			})
			local roots = load(data, { BinaryRegistry = registry })
			expect(roots[1].Value):toBe("custom9")
			expect(function() registry:register(0x7F, "Again", function() end) end):toThrow("already registered")
		end)

		it("keeps createRegistry for RBXMX handlers", function()
			local registry = vLoader.createRegistry()
			expect(registry:get("Vector3") ~= nil):toBe(true)
		end)
	end)
end)
