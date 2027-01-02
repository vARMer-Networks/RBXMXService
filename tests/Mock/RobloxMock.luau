--!nonstrict
-- A small stand-in for the Roblox engine, just detailed enough to run vLoader
-- under the standalone Luau CLI: datatypes with value equality, Enums, and a
-- schema-driven Instance that validates property types the way the engine
-- does (so assignment failures are classified realistically).
--
-- It is NOT Roblox. Behaviour that only the real engine can confirm (for
-- example Source capability checks, CreateMeshPartAsync, real class schemas) is
-- approximated and is listed in the README as "needs verification in Studio".

local Mock = {}

local realTypeof = typeof

----------------------------------------------------------------------
-- Datatypes
----------------------------------------------------------------------

local types = {} -- name -> { fields = {...} } for Mock.flatten

local function defineType(name: string, fields: {string}, equals)
	local mt = { __type = name }
	mt.__eq = equals or function(a, b)
		for _, key in ipairs(fields) do
			if a[key] ~= b[key] then
				return false
			end
		end
		return true
	end
	mt.__tostring = function(self)
		local parts = {}
		for _, key in ipairs(fields) do
			table.insert(parts, tostring(self[key]))
		end
		return name .. "(" .. table.concat(parts, ", ") .. ")"
	end
	types[name] = { fields = fields, mt = mt }
	return mt
end

local function make(mt, values)
	return setmetatable(values, mt)
end

local function installTypeof()
	typeof = function(value)
		if type(value) == "table" then
			local mt = getmetatable(value)
			if mt and mt.__type then
				return mt.__type
			end
		end
		return realTypeof(value)
	end
end

----------------------------------------------------------------------
-- Enums
----------------------------------------------------------------------

local EnumTypeMT = { __type = "Enum" }
EnumTypeMT.__tostring = function(self)
	return rawget(self, "_name")
end
EnumTypeMT.__index = function(self, key)
	if key == "GetEnumItems" then
		return function(enum)
			return rawget(enum, "_items")
		end
	end
	return rawget(self, "_byName")[key]
end
local EnumItemMT = { __type = "EnumItem" }
EnumItemMT.__tostring = function(self)
	return "Enum." .. tostring(self.EnumType) .. "." .. self.Name
end

local function defineEnum(name: string, items: {{string | number}})
	local enum = setmetatable({ _name = name, _items = {}, _byName = {} }, EnumTypeMT)
	for _, entry in ipairs(items) do
		local item = setmetatable({ Name = entry[1], Value = entry[2], EnumType = enum }, EnumItemMT)
		table.insert(rawget(enum, "_items"), item)
		rawget(enum, "_byName")[entry[1]] = item
	end
	return enum
end

local function buildEnums()
	return {
		NormalId = defineEnum("NormalId", { { "Right", 0 }, { "Top", 1 }, { "Back", 2 }, { "Left", 3 }, { "Bottom", 4 }, { "Front", 5 } }),
		Axis = defineEnum("Axis", { { "X", 0 }, { "Y", 1 }, { "Z", 2 } }),
		Material = defineEnum("Material", { { "Plastic", 256 }, { "SmoothPlastic", 272 }, { "Neon", 288 }, { "Wood", 512 }, { "Grass", 1280 } }),
		FontWeight = defineEnum("FontWeight", {
			{ "Thin", 100 }, { "ExtraLight", 200 }, { "Light", 300 }, { "Regular", 400 }, { "Medium", 500 },
			{ "SemiBold", 600 }, { "Bold", 700 }, { "ExtraBold", 800 }, { "Heavy", 900 },
		}),
		FontStyle = defineEnum("FontStyle", { { "Normal", 0 }, { "Italic", 1 } }),
		RunContext = defineEnum("RunContext", { { "Legacy", 0 }, { "Server", 1 }, { "Client", 2 }, { "Plugin", 3 } }),
		CollisionFidelity = defineEnum("CollisionFidelity", { { "Default", 0 }, { "Hull", 1 }, { "Box", 2 }, { "PreciseConvexDecomposition", 3 }, { "Tunable", 4 } }),
		RenderFidelity = defineEnum("RenderFidelity", { { "Automatic", 0 }, { "Precise", 1 }, { "Performance", 2 } }),
		PartType = defineEnum("PartType", { { "Ball", 0 }, { "Block", 1 }, { "Cylinder", 2 } }),
		SurfaceType = defineEnum("SurfaceType", { { "Smooth", 0 }, { "Glue", 1 }, { "Weld", 2 }, { "Studs", 3 }, { "Inlet", 4 } }),
	}
end

----------------------------------------------------------------------
-- Datatype constructors
----------------------------------------------------------------------

local function installDatatypes()
	local Vector3MT = defineType("Vector3", { "X", "Y", "Z" })
	Vector3 = { new = function(x, y, z) return make(Vector3MT, { X = x or 0, Y = y or 0, Z = z or 0 }) end }
	local Vector2MT = defineType("Vector2", { "X", "Y" })
	Vector2 = { new = function(x, y) return make(Vector2MT, { X = x or 0, Y = y or 0 }) end }

	local function int16Check(name, ...)
		for _, v in ipairs({ ... }) do
			if v ~= math.floor(v) or v < -32768 or v > 32767 then
				error(name .. " component out of range")
			end
		end
	end
	local V3i16MT = defineType("Vector3int16", { "X", "Y", "Z" })
	Vector3int16 = { new = function(x, y, z) int16Check("Vector3int16", x, y, z) return make(V3i16MT, { X = x, Y = y, Z = z }) end }
	local V2i16MT = defineType("Vector2int16", { "X", "Y" })
	Vector2int16 = { new = function(x, y) int16Check("Vector2int16", x, y) return make(V2i16MT, { X = x, Y = y }) end }

	local UDimMT = defineType("UDim", { "Scale", "Offset" })
	UDim = { new = function(s, o) return make(UDimMT, { Scale = s or 0, Offset = o or 0 }) end }
	local UDim2MT = defineType("UDim2", { "X", "Y" })
	UDim2 = { new = function(xs, xo, ys, yo)
		return make(UDim2MT, { X = UDim.new(xs, xo), Y = UDim.new(ys, yo) })
	end }

	local RectMT = defineType("Rect", { "Min", "Max" })
	Rect = { new = function(a, b, c, d)
		return make(RectMT, { Min = Vector2.new(a, b), Max = Vector2.new(c, d) })
	end }
	local RayMT = defineType("Ray", { "Origin", "Direction" })
	Ray = { new = function(o, d) return make(RayMT, { Origin = o, Direction = d }) end }
	local Color3MT = defineType("Color3", { "R", "G", "B" })
	Color3 = { new = function(r, g, b) return make(Color3MT, { R = r or 0, G = g or 0, B = b or 0 }) end }
	local RangeMT = defineType("NumberRange", { "Min", "Max" })
	NumberRange = { new = function(min, max)
		if max == nil then max = min end
		if min > max then error("NumberRange: invalid range") end
		return make(RangeMT, { Min = min, Max = max })
	end }

	local NSKMT = defineType("NumberSequenceKeypoint", { "Time", "Value", "Envelope" })
	NumberSequenceKeypoint = { new = function(t, v, e) return make(NSKMT, { Time = t, Value = v, Envelope = e or 0 }) end }
	local function listEqual(a, b)
		local ka, kb = a.Keypoints, b.Keypoints
		if #ka ~= #kb then return false end
		for i = 1, #ka do
			if ka[i] ~= kb[i] then return false end
		end
		return true
	end
	local NSMT = defineType("NumberSequence", { "Keypoints" }, listEqual)
	NumberSequence = { new = function(arg)
		if type(arg) == "number" then
			arg = { NumberSequenceKeypoint.new(0, arg), NumberSequenceKeypoint.new(1, arg) }
		end
		if #arg < 2 then error("NumberSequence: requires at least 2 keypoints") end
		return make(NSMT, { Keypoints = arg })
	end }
	local CSKMT = defineType("ColorSequenceKeypoint", { "Time", "Value" })
	ColorSequenceKeypoint = { new = function(t, c) return make(CSKMT, { Time = t, Value = c }) end }
	local CSMT = defineType("ColorSequence", { "Keypoints" }, listEqual)
	ColorSequence = { new = function(arg)
		if typeof(arg) == "Color3" then
			arg = { ColorSequenceKeypoint.new(0, arg), ColorSequenceKeypoint.new(1, arg) }
		end
		if #arg < 2 then error("ColorSequence: requires at least 2 keypoints") end
		return make(CSMT, { Keypoints = arg })
	end }

	local PPMT = defineType("PhysicalProperties", { "Density", "Friction", "Elasticity", "FrictionWeight", "ElasticityWeight", "AcousticAbsorption" })
	PhysicalProperties = { new = function(d, f, e, fw, ew, aa)
		if d < 0 then error("PhysicalProperties: density out of range") end
		return make(PPMT, { Density = d, Friction = f, Elasticity = e, FrictionWeight = fw or 1, ElasticityWeight = ew or 1, AcousticAbsorption = aa or 1 })
	end }

	local FontMT = defineType("Font", { "Family", "Weight", "Style" })
	Font = { new = function(family, weight, style)
		return make(FontMT, { Family = family, Weight = weight or Enum.FontWeight.Regular, Style = style or Enum.FontStyle.Normal })
	end }

	local FacesMT = defineType("Faces", { "Right", "Top", "Back", "Left", "Bottom", "Front" })
	Faces = { new = function(...)
		local f = { Right = false, Top = false, Back = false, Left = false, Bottom = false, Front = false }
		for _, id in ipairs({ ... }) do f[id.Name] = true end
		return make(FacesMT, f)
	end }
	local AxesMT = defineType("Axes", { "X", "Y", "Z" })
	Axes = { new = function(...)
		local a = { X = false, Y = false, Z = false }
		for _, axis in ipairs({ ... }) do a[axis.Name] = true end
		return make(AxesMT, a)
	end }

	local BrickMT = defineType("BrickColor", { "Number" })
	BrickColor = { new = function(n)
		if type(n) ~= "number" or n ~= math.floor(n) or n < 1 or n > 1032 then
			error("BrickColor: invalid palette number")
		end
		return make(BrickMT, { Number = n, Name = "BrickColor" .. n })
	end }

	-- CFrame stores its 12 components: X Y Z R00 R01 R02 R10 R11 R12 R20 R21 R22
	local CFrameMT = defineType("CFrame", { "c" }, function(a, b)
		for i = 1, 12 do
			if a.c[i] ~= b.c[i] then return false end
		end
		return true
	end)
	CFrameMT.__tostring = function(self) return "CFrame(" .. table.concat(self.c, ", ") .. ")" end
	CFrame = { new = function(...)
		local args = { ... }
		local c
		if #args == 12 then
			c = args
		elseif #args == 3 then
			c = { args[1], args[2], args[3], 1, 0, 0, 0, 1, 0, 0, 0, 1 }
		else
			error("CFrame.new: unsupported argument count in the test mock: " .. #args)
		end
		return make(CFrameMT, { c = c, X = c[1], Y = c[2], Z = c[3] })
	end }
	types.CFrame.fields = { "c" }

	local ContentMT = defineType("Content", { "Uri" })
	Content = {
		none = make(ContentMT, { Uri = "" }),
		fromUri = function(uri) return make(ContentMT, { Uri = uri }) end,
	}
end

----------------------------------------------------------------------
-- Instances
----------------------------------------------------------------------

-- property type descriptors: "string" "number" "bool" "Instance?" "enum:Name" or a datatype name
local function checks(Enum)
	return function(descriptor: string, value): boolean
		if descriptor == "string" then
			return type(value) == "string"
		elseif descriptor == "number" then
			return type(value) == "number"
		elseif descriptor == "bool" then
			return type(value) == "boolean"
		elseif descriptor == "Instance?" then
			return value == nil or typeof(value) == "Instance"
		elseif string.sub(descriptor, 1, 5) == "enum:" then
			return typeof(value) == "EnumItem" and value.EnumType == Enum[string.sub(descriptor, 6)]
		end
		return typeof(value) == descriptor
	end
end

local function defaultFor(descriptor: string, Enum)
	if descriptor == "string" then return "" end
	if descriptor == "number" then return 0 end
	if descriptor == "bool" then return false end
	if descriptor == "Instance?" then return nil end
	if string.sub(descriptor, 1, 5) == "enum:" then return rawget(Enum[string.sub(descriptor, 6)], "_items")[1] end
	if descriptor == "Vector3" then return Vector3.new(0, 0, 0) end
	if descriptor == "CFrame" then return CFrame.new(0, 0, 0) end
	if descriptor == "Color3" then return Color3.new(0, 0, 0) end
	if descriptor == "BrickColor" then return BrickColor.new(194) end
	if descriptor == "Ray" then return Ray.new(Vector3.new(0, 0, 0), Vector3.new(0, 0, 0)) end
	if descriptor == "Content" then return Content.none end
	return nil
end

local function buildSchema()
	local base = { Name = "string", Archivable = "bool", Parent = "Instance?" }
	local function with(extra)
		local props = table.clone(base)
		for k, v in pairs(extra) do props[k] = v end
		return props
	end
	local value = function(descriptor) return with({ Value = descriptor }) end
	local scriptProps = function(extra)
		local props = with({ Source = "string", Disabled = "bool" })
		for k, v in pairs(extra or {}) do props[k] = v end
		return props
	end
	return {
		Folder = with({}),
		Configuration = with({}),
		Model = with({ PrimaryPart = "Instance?" }),
		Workspace = with({}),
		Terrain = with({ Decoration = "bool" }),
		Part = with({
			Anchored = "bool", CanCollide = "bool", Size = "Vector3", CFrame = "CFrame", Position = "Vector3",
			Color = "Color3", BrickColor = "BrickColor", Material = "enum:Material", Transparency = "number",
			Shape = "enum:PartType", TopSurface = "enum:SurfaceType", CustomPhysicalProperties = "PhysicalProperties",
		}),
		MeshPart = with({
			Anchored = "bool", Size = "Vector3", MeshId = "string", TextureID = "string",
			CollisionFidelity = "enum:CollisionFidelity", RenderFidelity = "enum:RenderFidelity",
		}),
		UnionOperation = with({
			Anchored = "bool", CanCollide = "bool", Size = "Vector3", CFrame = "CFrame", Position = "Vector3",
			Color = "Color3", BrickColor = "BrickColor", Material = "enum:Material", Transparency = "number",
			CollisionFidelity = "enum:CollisionFidelity", RenderFidelity = "enum:RenderFidelity",
			PivotOffset = "CFrame", InitialSize = "Vector3", UsePartColor = "bool",
		}),
		IntersectOperation = with({
			Anchored = "bool", CanCollide = "bool", Size = "Vector3", CFrame = "CFrame", Position = "Vector3",
			Color = "Color3", BrickColor = "BrickColor", Material = "enum:Material", Transparency = "number",
			CollisionFidelity = "enum:CollisionFidelity", RenderFidelity = "enum:RenderFidelity",
			PivotOffset = "CFrame", InitialSize = "Vector3", UsePartColor = "bool",
		}),
		NegateOperation = with({
			Anchored = "bool", CanCollide = "bool", Size = "Vector3", CFrame = "CFrame", Position = "Vector3",
			Color = "Color3", BrickColor = "BrickColor", Material = "enum:Material", Transparency = "number",
			CollisionFidelity = "enum:CollisionFidelity", RenderFidelity = "enum:RenderFidelity",
			PivotOffset = "CFrame", InitialSize = "Vector3", UsePartColor = "bool",
		}),
		ObjectValue = value("Instance?"),
		StringValue = value("string"),
		IntValue = value("number"),
		NumberValue = value("number"),
		BoolValue = value("bool"),
		Vector3Value = value("Vector3"),
		CFrameValue = value("CFrame"),
		Color3Value = value("Color3"),
		BrickColorValue = value("BrickColor"),
		RayValue = value("Ray"),
		Script = scriptProps({ RunContext = "enum:RunContext" }),
		LocalScript = scriptProps(),
		ModuleScript = scriptProps(),
		ImageLabel = with({ Image = "string", ImageContent = "Content", Size = "UDim2" }),
		Frame = with({ Size = "UDim2", Position = "UDim2" }),
	}
end

local ReadOnly = {
	Source = "Lacking capability Plugin",
}

local function installInstances(world)
	local Enum = world.Enum
	local schema = buildSchema()
	local valid = checks(Enum)
	local InstanceMT = { __type = "Instance" }
	local Methods = {}

	local function field(self, key)
		return rawget(self, key)
	end

	local function describe(self)
		return string.format("%s \"%s\"", rawget(self, "_class"), tostring(rawget(self, "_props").Name))
	end

	InstanceMT.__tostring = function(self)
		return tostring(rawget(self, "_props").Name)
	end

	InstanceMT.__index = function(self, key)
		local class = rawget(self, "_class")
		if key == "ClassName" then
			return class
		elseif key == "Parent" then
			return rawget(self, "_parent")
		elseif Methods[key] then
			return Methods[key]
		end
		local descriptor = schema[class][key]
		if descriptor == nil then
			error(string.format("%s is not a valid member of %s", tostring(key), describe(self)), 2)
		end
		local props = rawget(self, "_props")
		local current = props[key]
		if current == nil and not props["_set_" .. key] then
			return defaultFor(descriptor, Enum)
		end
		return current
	end

	InstanceMT.__newindex = function(self, key, value)
		local class = rawget(self, "_class")
		if key == "ClassName" then
			error("Unable to assign property ClassName. Property is read only", 2)
		end
		if key == "Parent" then
			if value ~= nil and typeof(value) ~= "Instance" then
				error("Unable to assign property Parent. Instance expected, got " .. typeof(value), 2)
			end
			if rawget(self, "_destroyed") then
				error("The Parent property of " .. describe(self) .. " is locked", 2)
			end
			local cursor = value
			while cursor ~= nil do
				if cursor == self then
					error("Attempt to set " .. describe(self) .. " as its own parent or a descendant of itself", 2)
				end
				cursor = rawget(cursor, "_parent")
			end
			local old = rawget(self, "_parent")
			if old then
				local list = rawget(old, "_children")
				table.remove(list, table.find(list, self))
			end
			rawset(self, "_parent", value)
			if value then
				table.insert(rawget(value, "_children"), self)
			end
			return
		end
		local descriptor = schema[class][key]
		if descriptor == nil then
			error(string.format("%s is not a valid member of %s", tostring(key), describe(self)), 2)
		end
		if ReadOnly[key] and not world.sourceWritable then
			error(string.format("Unable to assign property %s. %s, Capability, got Plugin", key, ReadOnly[key]), 2)
		end
		if not valid(descriptor, value) then
			error(string.format("Unable to assign property %s. %s expected, got %s", key, descriptor, typeof(value)), 2)
		end
		local props = rawget(self, "_props")
		props[key] = value
		props["_set_" .. key] = true
	end

	function Methods.Destroy(self)
		rawset(self, "_destroyed", true)
		local old = rawget(self, "_parent")
		if old then
			local list = rawget(old, "_children")
			table.remove(list, table.find(list, self))
			rawset(self, "_parent", nil)
		end
	end
	function Methods.AddTag(self, tag)
		local tags = rawget(self, "_tags")
		if not table.find(tags, tag) then table.insert(tags, tag) end
	end
	function Methods.GetTags(self) return table.clone(rawget(self, "_tags")) end
	function Methods.HasTag(self, tag) return table.find(rawget(self, "_tags"), tag) ~= nil end
	function Methods.GetChildren(self) return table.clone(rawget(self, "_children")) end
	function Methods.FindFirstChildOfClass(self, class)
		for _, child in ipairs(rawget(self, "_children")) do
			if rawget(child, "_class") == class then return child end
		end
		return nil
	end
	function Methods.FindFirstChild(self, name)
		for _, child in ipairs(rawget(self, "_children")) do
			if rawget(child, "_props").Name == name then return child end
		end
		return nil
	end
	function Methods.Clone(self)
		local copy = Instance.new(rawget(self, "_class"))
		local srcProps = rawget(self, "_props")
		local dstProps = rawget(copy, "_props")
		for k, v in pairs(srcProps) do dstProps[k] = v end
		for _, tag in ipairs(rawget(self, "_tags")) do copy:AddTag(tag) end
		return copy
	end
	function Methods.SubstituteGeometry(self, source)
		-- Mirrors Studio: preserves CFrame/Name/Parent/Attributes/Tags/Children,
		-- overwrites Size with source's unscaled Size.
		local props = rawget(self, "_props")
		props.Size = source.Size
		props._set_Size = true
		rawset(self, "_substitutedFrom", source)
	end

	Instance = {
		new = function(class)
			if schema[class] == nil then
				error(string.format("Unable to create an Instance of type \"%s\"", tostring(class)), 2)
			end
			local instance = setmetatable({ _class = class, _props = { Name = class, _set_Name = true }, _children = {}, _tags = {} }, InstanceMT)
			table.insert(world.created, instance)
			return instance
		end,
	}
	world.schema = schema
	world.setSource = function(instance, text)
		rawget(instance, "_props").Source = text
		rawget(instance, "_props")._set_Source = true
	end
end

----------------------------------------------------------------------
-- Public
----------------------------------------------------------------------

-- Installs the globals vLoader expects. Call once before requiring vLoader.
-- Returns the "world": per-test state that `Mock.newWorld()` can reset.
function Mock.install()
	installTypeof()
	installDatatypes()
	local Enums = buildEnums()
	Enum = Enums
	local world = { Enum = Enums, created = {}, sourceWritable = false, warnings = {} }
	installInstances(world)

	task = { wait = function() world.waits = (world.waits or 0) + 1 end }
	warn = function(...) table.insert(world.warnings, table.concat({ ... }, " ")) end

	Mock.world = world
	Mock.newWorld()
	return world
end

-- Fresh game (Workspace with Terrain) and cleared per-test state.
function Mock.newWorld()
	local world = Mock.world
	world.created = {}
	world.warnings = {}
	world.waits = 0
	world.sourceWritable = false
	local workspaceService = Instance.new("Workspace")
	Instance.new("Terrain").Parent = workspaceService
	world.workspace = workspaceService
	game = {
		GetService = function(_, name)
			if name == "Workspace" then
				return workspaceService
			end
			error("'" .. tostring(name) .. "' is not a valid Service name")
		end,
	}
	world.created = {}
	return world
end

-- Plain nested tables for any mock datatype, with numbers rounded to float32
-- (RBXMX stores shortened decimal text, RBXM stores float32 bits; both must
-- land on the same float32).
local function toFloat32(n)
	if n ~= n or n == math.huge or n == -math.huge then return n end
	return (string.unpack("<f", string.pack("<f", n)))
end

function Mock.flatten(value)
	local kind = typeof(value)
	if kind == "number" then
		return toFloat32(value)
	elseif kind == "string" or kind == "boolean" or kind == "nil" then
		return value
	elseif kind == "EnumItem" then
		return { __type = "EnumItem", Enum = tostring(value.EnumType), Value = value.Value }
	elseif kind == "Instance" then
		return { __type = "Instance" }
	elseif types[kind] then
		local out = { __type = kind }
		for _, key in ipairs(types[kind].fields) do
			local inner = value[key]
			if key == "c" then
				local c = {}
				for i = 1, 12 do c[i] = toFloat32(inner[i]) end
				out.c = c
			elseif key == "Keypoints" then
				local list = {}
				for i, kp in ipairs(inner) do list[i] = Mock.flatten(kp) end
				out.Keypoints = list
			else
				out[key] = Mock.flatten(inner)
			end
		end
		return out
	end
	return tostring(value)
end

return Mock
