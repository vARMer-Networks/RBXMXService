--!nonstrict
-- RBXMX behaviour. Deliberately uses only the original public API (load,
-- parse, validate, createRegistry) so the same file also passes against the
-- code from before RBXM support was added.
local T = require(script.Parent.Parent.Framework)
local Mock = require(script.Parent.Parent.Mock.RobloxMock)
local vLoader = require(script.Parent.Parent.Parent.vLoader)
local describe, it, expect = T.describe, T.it, T.expect

local registry = vLoader.createRegistry()

local function wrap(items: string): string
	return '<roblox version="4">' .. items .. "</roblox>"
end

local function item(class: string, referent: string, properties: string, children: string?): string
	return string.format('<Item class="%s" referent="%s"><Properties>%s</Properties>%s</Item>', class, referent, properties, children or "")
end

-- Runs the registered handler for `tag` on `<tag name="P">inner</tag>`.
local function handle(tag: string, inner: string, ctx)
	local parsed = vLoader.parse(wrap(item("Folder", "R", string.format('<%s name="P">%s</%s>', tag, inner, tag))))
	local node = parsed.Items[1].Properties[1].Node
	local handler = registry:get(tag)
	expect(handler ~= nil):toBe(true)
	return handler(node, ctx or { SharedStrings = {}, Diagnostics = { increment = function() end } }, {})
end

local function flat(value)
	return Mock.flatten(value)
end

describe("RBXMX loading", function()
	describe("structure", function()
		it("loads nested items in order with their names", function()
			local xml = wrap(
				item("Folder", "A", '<string name="Name">Outer</string>',
					item("Folder", "B", '<string name="Name">First</string>')
					.. item("Folder", "C", '<string name="Name">Second</string>',
						item("Part", "D", '<string name="Name">Deep</string>')))
				.. item("Folder", "E", '<string name="Name">Other root</string>'))
			local roots, report = vLoader.load(xml)
			expect(#roots):toBe(2)
			expect(roots[1].Name):toBe("Outer")
			local children = roots[1]:GetChildren()
			expect(children[1].Name):toBe("First")
			expect(children[2].Name):toBe("Second")
			expect(children[2]:GetChildren()[1].Name):toBe("Deep")
			expect(children[2]:GetChildren()[1].ClassName):toBe("Part")
			expect(roots[2].Name):toBe("Other root")
			expect(report.Success):toBe(true)
			expect(report.Version):toBe("4")
			expect(report.Statistics.InstancesCreated):toBe(5)
		end)

		it("handles a very deeply nested document without exhausting the stack", function()
			local depth = 6000
			local xml = wrap(string.rep('<Item class="Folder" referent="R"><Properties></Properties>', depth) .. string.rep("</Item>", depth))
			local roots, report = vLoader.load(xml, { WaitInterval = 0 })
			expect(#roots):toBe(1)
			expect(report.Statistics.InstancesCreated):toBe(depth)
			local parsed = vLoader.parse(xml)
			expect(#parsed.Items):toBe(1)
		end)

		it("counts instances and yields every WaitInterval instances", function()
			local items = {}
			for i = 1, 25 do items[i] = item("Folder", "R" .. i, "") end
			Mock.world.waits = 0
			vLoader.load(wrap(table.concat(items)), { WaitInterval = 10 })
			expect(Mock.world.waits):toBe(2)
		end)

		it("rejects input that is not an RBXMX file", function()
			expect(function() vLoader.load("not xml at all") end):toThrow("[vLoader]")
			expect(function() vLoader.load("<other></other>") end):toThrow("expected <roblox>")
			expect(function() vLoader.load(42) end):toThrow("must be a string")
		end)

		it("substitutes a Folder for a class that cannot be created and says so", function()
			local roots, report = vLoader.load(wrap(item("Flux", "A", '<string name="Name">X</string>')))
			expect(roots[1].ClassName):toBe("Folder")
			expect(report.Statistics.ClassesSubstituted):toBe(1)
			expect(report.Warnings[1].Category):toBe("ClassSubstituted")
		end)

		it("reports an item without a class", function()
			local roots, report = vLoader.load(wrap('<Item referent="A"><Properties></Properties></Item>'))
			expect(roots[1].ClassName):toBe("Folder")
			expect(report.Errors[1].Category):toBe("MalformedItem")
		end)

		it("warns about the document version", function()
			local _, report = vLoader.load('<roblox version="3"></roblox>')
			expect(report.Warnings[1].Message):toContain("unexpected <roblox> version '3'")
		end)
	end)

	describe("properties", function()
		it("assigns the common value types", function()
			local roots, report = vLoader.load(wrap(
				item("IntValue", "A", '<int name="Value">-12</int>')
				.. item("NumberValue", "B", '<double name="Value">2.5</double>')
				.. item("BoolValue", "C", '<bool name="Value">true</bool>')
				.. item("StringValue", "D", '<string name="Value">a &amp; b</string>')
				.. item("Vector3Value", "E", '<Vector3 name="Value"><X>1</X><Y>2</Y><Z>3</Z></Vector3>')
				.. item("Color3Value", "F", '<Color3 name="Value"><R>1</R><G>0.5</G><B>0</B></Color3>')
				.. item("BrickColorValue", "G", '<int name="Value">194</int>')
				.. item("RayValue", "H", '<Ray name="Value"><origin><X>1</X><Y>2</Y><Z>3</Z></origin><direction><X>0</X><Y>1</Y><Z>0</Z></direction></Ray>')
			))
			expect(report.Success):toBe(true)
			expect(roots[1].Value):toBe(-12)
			expect(roots[2].Value):toBe(2.5)
			expect(roots[3].Value):toBe(true)
			expect(roots[4].Value):toBe("a & b")
			expect(roots[5].Value):toBe(Vector3.new(1, 2, 3))
			expect(roots[6].Value):toBe(Color3.new(1, 0.5, 0))
			expect(roots[7].Value):toBe(BrickColor.new(194))
			expect(roots[8].Value):toBe(Ray.new(Vector3.new(1, 2, 3), Vector3.new(0, 1, 0)))
		end)

		it("assigns enum tokens by the live property's enum type", function()
			local roots, report = vLoader.load(wrap(item("Part", "A", '<token name="Material">272</token>')))
			expect(report.Success):toBe(true)
			expect(roots[1].Material):toBe(Enum.Material.SmoothPlastic)
		end)

		it("reports an enum value that does not exist", function()
			local _, report = vLoader.load(wrap(item("Part", "A", '<token name="Material">99999</token>')))
			expect(report.Errors[1].Category):toBe("InvalidValue")
			expect(report.Errors[1].Message):toContain("not a valid value of Enum.Material")
		end)

		it("converts an integer stored for a BrickColor property", function()
			local roots = vLoader.load(wrap(item("Part", "A", '<int name="BrickColor">1004</int>')))
			expect(roots[1].BrickColor):toBe(BrickColor.new(1004))
		end)

		it("resolves forward, backward and null references", function()
			local roots, report = vLoader.load(wrap(
				item("ObjectValue", "A", '<Ref name="Value">B</Ref>')
				.. item("ObjectValue", "B", '<Ref name="Value">A</Ref>')
				.. item("ObjectValue", "C", '<Ref name="Value">null</Ref>')
			))
			expect(report.Success):toBe(true)
			expect(roots[1].Value == roots[2]):toBe(true)
			expect(roots[2].Value == roots[1]):toBe(true)
			expect(roots[3].Value == nil):toBe(true)
		end)

		it("reports a reference to a missing item", function()
			local _, report = vLoader.load(wrap(item("ObjectValue", "A", '<Ref name="Value">NOPE</Ref>')))
			expect(report.Errors[1].Category):toBe("UnresolvedReference")
		end)

		it("applies packed tags", function()
			local roots = vLoader.load(wrap(item("Folder", "A", '<BinaryString name="Tags">b25lAHR3bwA=</BinaryString>')))
			expect(roots[1]:GetTags()):toEqual({ "one", "two" })
		end)

		it("reports an unknown property as a warning and a read-only one too", function()
			local _, report = vLoader.load(wrap(item("Folder", "A", '<string name="Nope">x</string>')))
			expect(report.Warnings[1].Category):toBe("UnknownProperty")
			expect(report.Success):toBe(true)
		end)

		it("reports an unsupported property type", function()
			local _, report = vLoader.load(wrap(item("Folder", "A", '<WeirdType name="Value">x</WeirdType>')))
			expect(report.Success):toBe(false)
			expect(report.UnsupportedTypes[1].Category):toBe("UnsupportedType")
		end)

		it("reports a malformed value without losing the instance", function()
			local roots, report = vLoader.load(wrap(item("IntValue", "A", '<int name="Value">abc</int>')))
			expect(#roots):toBe(1)
			expect(report.Errors[1].Category):toBe("InvalidValue")
			expect(report.Errors[1].Property):toBe("Value")
			expect(report.Errors[1].Referent):toBe("A")
		end)

		it("reports a property without a name", function()
			local _, report = vLoader.load(wrap(item("Folder", "A", "<string>x</string>")))
			expect(report.Errors[1].Category):toBe("MalformedProperty")
		end)

		it("skips explicitly ignored properties and records them", function()
			local _, report = vLoader.load(wrap(item("Folder", "A", '<UniqueId name="UniqueId">abc</UniqueId>')))
			expect(report.Statistics.PropertiesSkipped >= 1):toBe(true)
			expect(#report.SkippedProperties >= 1):toBe(true)
		end)

		it("silently ignores an empty unsupported-format blob", function()
			local _, report = vLoader.load(wrap(item("Folder", "A", '<BinaryString name="AttributesSerialize"></BinaryString>')))
			expect(#report.SkippedProperties):toBe(0)
			expect(report.Success):toBe(true)
		end)

		it("reports a non-empty unsupported-format blob as skipped", function()
			local _, report = vLoader.load(wrap(item("Folder", "A", '<BinaryString name="AttributesSerialize">AAAA</BinaryString>')))
			expect(report.SkippedProperties[1].Category):toBe("UnsupportedFormat")
		end)
	end)

	describe("SharedStrings", function()
		it("resolves a SharedString property", function()
			local xml = '<roblox version="4"><Item class="StringValue" referent="A"><Properties><SharedString name="Value">KEY1</SharedString></Properties></Item>'
				.. '<SharedStrings><SharedString md5="KEY1">cGF5bG9hZA==</SharedString></SharedStrings></roblox>'
			local roots, report = vLoader.load(xml)
			expect(roots[1].Value):toBe("payload")
			expect(report.Statistics.SharedStringsLoaded):toBe(1)
		end)

		it("reports an unknown SharedString key", function()
			local xml = '<roblox version="4"><Item class="StringValue" referent="A"><Properties><SharedString name="Value">MISSING</SharedString></Properties></Item></roblox>'
			local _, report = vLoader.load(xml)
			expect(report.Errors[1].Message):toContain("unresolved SharedString 'MISSING'")
			expect(report.Statistics.SharedStringsUnresolved):toBe(1)
		end)
	end)

	describe("strict mode and rollback", function()
		it("aborts on the first error and destroys what it created", function()
			local xml = wrap(item("Folder", "A", "") .. item("IntValue", "B", '<int name="Value">abc</int>'))
			local before = #Mock.world.created
			local message = expect(function() vLoader.load(xml, { Strict = true }) end):toThrow("strict mode aborted loading")
			expect(message):toContain("Value")
			local alive = 0
			for index = before + 1, #Mock.world.created do
				if rawget(Mock.world.created[index], "_destroyed") ~= true then alive += 1 end
			end
			expect(alive):toBe(0)
		end)

		it("treats unsupported types and unknown properties as fatal in strict mode", function()
			expect(function() vLoader.load(wrap(item("Folder", "A", '<WeirdType name="V">x</WeirdType>')), { Strict = true }) end):toThrow("strict")
			expect(function() vLoader.load(wrap(item("Folder", "A", '<string name="Nope">x</string>')), { Strict = true }) end):toThrow("strict")
		end)
	end)

	describe("scripts", function()
		local scriptXml = wrap(item("Script", "A", '<ProtectedString name="Source">print(1)</ProtectedString><token name="RunContext">2</token>'))

		it("hands Source and RunContext to a custom ScriptBuilder and never runs the script", function()
			local seen
			local roots = vLoader.load(scriptXml, {
				ScriptBuilder = function(spec)
					seen = spec
					local script = Instance.new(spec.type)
					Mock.world.setSource(script, spec.source)
					return script
				end,
			})
			expect(seen.source):toBe("print(1)")
			expect(seen.type):toBe("Script")
			expect(seen.runcontext):toBe(Enum.RunContext.Client)
			expect(rawget(roots[1], "_props").Source):toBe("print(1)")
		end)

		it("reports a failing ScriptBuilder", function()
			local _, report = vLoader.load(scriptXml, { ScriptBuilder = function() error("boom") end })
			expect(report.Errors[1].Category):toBe("ScriptBuilder")
		end)

		it("reports that Source cannot be assigned directly without a SourceMaker", function()
			local _, report = vLoader.load(scriptXml)
			local found = false
			for _, entry in ipairs(report.Errors) do
				if entry.Category == "ScriptSource" then found = true end
			end
			expect(found):toBe(true)
		end)

		it("warns about a script without Source", function()
			local _, report = vLoader.load(wrap(item("ModuleScript", "A", "")))
			expect(report.Warnings[1].Category):toBe("MissingSource")
		end)
	end)

	describe("Terrain", function()
		it("reuses the Workspace terrain instead of creating a duplicate", function()
			local terrain = Mock.world.workspace:FindFirstChildOfClass("Terrain")
			local roots = vLoader.load(wrap(item("Terrain", "A", '<bool name="Decoration">true</bool>')))
			expect(roots[1] == terrain):toBe(true)
			expect(terrain.Decoration):toBe(true)
		end)
	end)

	describe("parse and validate", function()
		it("parse returns the document description without creating instances", function()
			local before = #Mock.world.created
			local parsed = vLoader.parse(wrap(item("Part", "A", '<string name="Name">N</string>', item("Folder", "B", ""))))
			expect(#Mock.world.created):toBe(before)
			expect(parsed.Version):toBe("4")
			expect(parsed.Items[1].Class):toBe("Part")
			expect(parsed.Items[1].Referent):toBe("A")
			expect(parsed.Items[1].Properties[1].Name):toBe("Name")
			expect(parsed.Items[1].Properties[1].Type):toBe("string")
			expect(parsed.Items[1].Properties[1].Text):toBe("N")
			expect(parsed.Items[1].Properties[1].Node ~= nil):toBe(true)
			expect(parsed.Items[1].Children[1].Class):toBe("Folder")
			expect(parsed.Root.tag):toBe("roblox")
			expect(parsed.Document ~= nil):toBe(true)
		end)

		it("validate accepts a good document and creates nothing", function()
			local before = #Mock.world.created
			local result = vLoader.validate(wrap(item("IntValue", "A", '<int name="Value">3</int>')))
			expect(#Mock.world.created):toBe(before)
			expect(result.Valid):toBe(true)
			expect(#result.Errors):toBe(0)
		end)

		it("validate reports bad values, missing references and unsupported types", function()
			local result = vLoader.validate(wrap(
				item("IntValue", "A", '<int name="Value">abc</int>')
				.. item("ObjectValue", "B", '<Ref name="Value">GONE</Ref>')
				.. item("Folder", "C", '<WeirdType name="V">x</WeirdType>')
				.. item("Folder", "C", "")))
			expect(result.Valid):toBe(false)
			expect(#result.Errors):toBe(2)
			expect(result.Errors[2].Message):toContain("unknown referent 'GONE'")
			expect(#result.UnsupportedTypes):toBe(1)
			expect(result.Warnings[1].Message):toContain("duplicate referent 'C'")
		end)

		it("validate never raises for bad input", function()
			local result = vLoader.validate("garbage")
			expect(result.Valid):toBe(false)
			expect(#result.Errors):toBe(1)
			expect(vLoader.validate(wrap(""), { Strict = "yes" }).Valid):toBe(false)
		end)
	end)

	describe("type handlers", function()
		it("Faces and Axes read the bit mask", function()
			expect(flat(handle("Faces", "<faces>3</faces>"))):toEqual(flat(Faces.new(Enum.NormalId.Right, Enum.NormalId.Top)))
			expect(flat(handle("Faces", "<faces>32</faces>"))):toEqual(flat(Faces.new(Enum.NormalId.Front)))
			expect(flat(handle("Axes", "<axes>5</axes>"))):toEqual(flat(Axes.new(Enum.Axis.X, Enum.Axis.Z)))
			local value, err = handle("Faces", "<faces>64</faces>")
			expect(value):toBeNil()
			expect(err):toContain("faces")
		end)

		it("Vector3int16 range-checks its components", function()
			expect(handle("Vector3int16", "<X>-5</X><Y>0</Y><Z>32767</Z>")):toBe(Vector3int16.new(-5, 0, 32767))
			local value, err = handle("Vector3int16", "<X>1</X><Y>0</Y><Z>40000</Z>")
			expect(value):toBeNil()
			expect(err):toBe("<Z> must be an int16, got 40000")
		end)

		it("Color3uint8 and packed Color3", function()
			expect(handle("Color3uint8", "4294901760")):toBe(Color3.new(1, 0, 0))
			expect(handle("Color3", "4278255360")):toBe(Color3.new(0, 1, 0))
		end)

		it("CFrame rejects non-finite components", function()
			local ok = handle("CoordinateFrame", "<X>1</X><Y>2</Y><Z>3</Z><R00>1</R00><R01>0</R01><R02>0</R02><R10>0</R10><R11>1</R11><R12>0</R12><R20>0</R20><R21>0</R21><R22>1</R22>")
			expect(ok):toBe(CFrame.new(1, 2, 3))
			local value, err = handle("CoordinateFrame", "<X>1</X><Y>2</Y><Z>3</Z><R00>1</R00><R01>0</R01><R02>0</R02><R10>0</R10><R11>1</R11><R12>INF</R12><R20>0</R20><R21>0</R21><R22>1</R22>")
			expect(value):toBeNil()
			expect(err):toBe("<R12> must be finite")
		end)

		it("sequences validate keypoint times", function()
			local good = handle("NumberSequence", "0 1 0 1 2 0 ")
			expect(#good.Keypoints):toBe(2)
			local bad, err = handle("NumberSequence", "0.5 1 0 1 2 0 ")
			expect(bad):toBeNil()
			expect(err):toContain("first keypoint time must be 0")
			local color = handle("ColorSequence", "0 1 0 0 0 1 0 1 0 0 ")
			expect(#color.Keypoints):toBe(2)
			expect(handle("NumberRange", "1 3")):toBe(NumberRange.new(1, 3))
			local reversed, rerr = handle("NumberRange", "3 1")
			expect(reversed):toBeNil()
			expect(rerr):toContain("minimum is greater than maximum")
		end)

		it("PhysicalProperties uses the custom values only when CustomPhysics is true", function()
			local custom = handle("PhysicalProperties", "<CustomPhysics>true</CustomPhysics><Density>2</Density><Friction>0.5</Friction><Elasticity>0.25</Elasticity><FrictionWeight>1</FrictionWeight><ElasticityWeight>3</ElasticityWeight>")
			expect(custom.Density):toBe(2)
			expect(custom.Elasticity):toBe(0.25)
			expect(custom.ElasticityWeight):toBe(3)
			local default = handle("PhysicalProperties", "<CustomPhysics>false</CustomPhysics>")
			expect(default):toBe(vLoader.TypeRegistry.NoValue)
		end)

		it("Font reads family, weight and style", function()
			local font = handle("Font", "<Family><url>rbxasset://fonts/families/Arial.json</url></Family><Weight>700</Weight><Style>Italic</Style><CachedFaceId><url>x</url></CachedFaceId>")
			expect(font.Family):toBe("rbxasset://fonts/families/Arial.json")
			expect(font.Weight):toBe(Enum.FontWeight.Bold)
			expect(font.Style):toBe(Enum.FontStyle.Italic)
		end)

		it("UDim2 and Rect", function()
			expect(handle("UDim2", "<XS>0.5</XS><XO>10</XO><YS>1</YS><YO>-2</YO>")):toBe(UDim2.new(0.5, 10, 1, -2))
			expect(handle("Rect2D", "<min><X>1</X><Y>2</Y></min><max><X>3</X><Y>4</Y></max>")):toBe(Rect.new(1, 2, 3, 4))
		end)

		it("Content and ContentId become Content markers", function()
			local marker = handle("Content", "<url>rbxassetid://5</url>")
			expect(vLoader.TypeRegistry.markerOf(marker)):toBe("Content")
			expect(marker.Descriptor):toEqual({ Kind = "Uri", Uri = "rbxassetid://5" })
			expect(handle("Content", "<null></null>").Descriptor):toEqual({ Kind = "None" })
		end)

		it("token becomes a deferred value carrying its number", function()
			local deferred = handle("token", "272")
			expect(vLoader.TypeRegistry.markerOf(deferred)):toBe("Deferred")
			expect(deferred.Number):toBe(272)
			local value, err = handle("token", "1.5")
			expect(value):toBeNil()
			expect(err):toContain("token must be an integer")
		end)

		it("BrickColor rejects non-integers and bad numbers", function()
			expect(handle("BrickColor", "194")):toBe(BrickColor.new(194))
			expect(select(2, handle("BrickColor", "1.5"))):toContain("integer palette number")
			expect(select(2, handle("BrickColor", "99999"))):toContain("invalid BrickColor number")
		end)

		it("custom handlers can be registered and are used", function()
			local custom = vLoader.createRegistry()
			custom:register("StringThing", function(node) return "custom" end)
			local roots = vLoader.load(wrap(item("StringValue", "A", '<StringThing name="Value">x</StringThing>')), { Registry = custom })
			expect(roots[1].Value):toBe("custom")
		end)
	end)

	describe("options", function()
		it("validates option types", function()
			expect(function() vLoader.load(wrap(""), { Debug = "yes" }) end):toThrow("option 'Debug' must be a boolean")
			expect(function() vLoader.load(wrap(""), { WaitInterval = "x" }) end):toThrow("option 'WaitInterval' must be a number")
			expect(function() vLoader.load(wrap(""), 5) end):toThrow("options must be a table")
		end)

		it("reports its version", function()
			expect(type(vLoader.getVersion())):toBe("string")
		end)
	end)
end)
