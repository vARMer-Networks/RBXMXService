--!nonstrict
-- Binary property type decoders.
--
-- A PROP chunk stores one property for *all* instances of a class as a single
-- column, so a decoder reads `count` values at once. It returns `values`
-- (array of `count`) and optionally `errors` (index -> message) for values that
-- are individually malformed. Structural damage (a truncated column) raises a
-- BinaryError, which Parser turns into an error on the whole column.
--
-- Decoders produce the same normalized values as the XML handlers - Roblox
-- datatypes plus the TypeRegistry markers (token -> Deferred, Ref -> Reference,
-- Content, SharedString) - by calling Serialization/Values. They never create
-- Instances and never resolve references.
--
-- Type IDs follow the RBXM format specification (rojo-rbx/rbx-dom docs/binary.md)
-- and were cross-checked against rbx-dom's rbx_binary reader. The binary format
-- does not distinguish string-like types: String, BinaryString, ProtectedString,
-- ContentId and Tags all use ID 0x01, so it is decoded as "String".

local Reader = require(script.Parent.Reader)
local Values = require(script.Parent.Parent.Serialization.Values)
local EnumParser = require(script.Parent.Parent.Serialization.EnumParser)
local TypeRegistry = require(script.Parent.Parent.Properties.TypeRegistry)

local TypeDecoder = {}

-- Binary referents are integers; -1 is the null referent. The shared loader
-- and ReferenceResolver identify instances by string.
function TypeDecoder.referentName(referent: number): string
	if referent == -1 then
		return "null"
	end
	return "RBX" .. tostring(referent)
end

function TypeDecoder.hex(id: number): string
	return string.format("0x%02X", id)
end

----------------------------------------------------------------------
-- Registry
----------------------------------------------------------------------

local Registry = {}
Registry.__index = Registry

function TypeDecoder.newRegistry()
	return setmetatable({ _entries = {} }, Registry)
end

-- decode(reader, count) -> values, errors?
function Registry:register(id: number, name: string, decode, overwrite: boolean?)
	assert(type(id) == "number" and id >= 0 and id <= 255 and id == math.floor(id), "type ID must be an integer 0-255")
	assert(type(name) == "string" and name ~= "", "type name must be a non-empty string")
	assert(type(decode) == "function", "decoder must be a function")
	if self._entries[id] and not overwrite then
		error(("a decoder for type %s is already registered (pass overwrite = true to replace it)"):format(TypeDecoder.hex(id)), 2)
	end
	self._entries[id] = { Id = id, Name = name, Decode = decode }
end

-- A type the format defines but this loader deliberately does not decode.
function Registry:registerUnsupported(id: number, name: string, reason: string, overwrite: boolean?)
	if self._entries[id] and not overwrite then
		error(("a decoder for type %s is already registered (pass overwrite = true to replace it)"):format(TypeDecoder.hex(id)), 2)
	end
	self._entries[id] = {
		Id = id,
		Name = name,
		Unsupported = ("binary type '%s' (%s) is recognised but not decoded: %s"):format(name, TypeDecoder.hex(id), reason),
	}
end

function Registry:unregister(id: number)
	self._entries[id] = nil
end

function Registry:get(id: number)
	return self._entries[id]
end

function Registry:list()
	local ids = {}
	for id in pairs(self._entries) do
		table.insert(ids, id)
	end
	table.sort(ids)
	return ids
end

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function setError(errors, index: number, message: string)
	errors = errors or {}
	errors[index] = message
	return errors
end

-- Maps each result of `build(i)` (value or nil, message) into values/errors.
local function collect(count: number, build)
	local values = table.create(count)
	local errors = nil
	for i = 1, count do
		local value, message = build(i)
		if value == nil then
			errors = setError(errors, i, message or "malformed value")
		else
			values[i] = value
		end
	end
	return values, errors
end

local function decodeBools(reader, count: number)
	reader:need(count, "bool values")
	local values = table.create(count)
	local errors = nil
	for i = 1, count do
		local byte = reader:u8()
		if byte == 0 then
			values[i] = false
		elseif byte == 1 then
			values[i] = true
		else
			errors = setError(errors, i, string.format("bool must be 0 or 1, got %d", byte))
		end
	end
	return values, errors
end

-- Rotation matrices for the 24 CFrame "special case" IDs (row-major R00..R22).
-- Taken from rbx-dom (rbx_types, MIT license) and verified against Studio's
-- cframe-special-cases test model.
local CFRAME_ROTATIONS = {
	[0x02] = { 1, 0, 0, 0, 1, 0, 0, 0, 1 },
	[0x03] = { 1, 0, 0, 0, 0, -1, 0, 1, 0 },
	[0x05] = { 1, 0, 0, 0, -1, 0, 0, 0, -1 },
	[0x06] = { 1, 0, 0, 0, 0, 1, 0, -1, 0 },
	[0x07] = { 0, 1, 0, 1, 0, 0, 0, 0, -1 },
	[0x09] = { 0, 0, 1, 1, 0, 0, 0, 1, 0 },
	[0x0A] = { 0, -1, 0, 1, 0, 0, 0, 0, 1 },
	[0x0C] = { 0, 0, -1, 1, 0, 0, 0, -1, 0 },
	[0x0D] = { 0, 1, 0, 0, 0, 1, 1, 0, 0 },
	[0x0E] = { 0, 0, -1, 0, 1, 0, 1, 0, 0 },
	[0x10] = { 0, -1, 0, 0, 0, -1, 1, 0, 0 },
	[0x11] = { 0, 0, 1, 0, -1, 0, 1, 0, 0 },
	[0x14] = { -1, 0, 0, 0, 1, 0, 0, 0, -1 },
	[0x15] = { -1, 0, 0, 0, 0, 1, 0, 1, 0 },
	[0x17] = { -1, 0, 0, 0, -1, 0, 0, 0, 1 },
	[0x18] = { -1, 0, 0, 0, 0, -1, 0, -1, 0 },
	[0x19] = { 0, 1, 0, -1, 0, 0, 0, 0, 1 },
	[0x1B] = { 0, 0, -1, -1, 0, 0, 0, 1, 0 },
	[0x1C] = { 0, -1, 0, -1, 0, 0, 0, 0, -1 },
	[0x1E] = { 0, 0, 1, -1, 0, 0, 0, -1, 0 },
	[0x1F] = { 0, 1, 0, 0, 0, -1, -1, 0, 0 },
	[0x20] = { 0, 0, 1, 0, 1, 0, -1, 0, 0 },
	[0x22] = { 0, -1, 0, 0, 0, 1, -1, 0, 0 },
	[0x23] = { 0, 0, -1, 0, -1, 0, -1, 0, 0 },
}

local function decodeCFrames(reader, count: number)
	local rotations = table.create(count)
	local errors = nil
	reader:need(count, "CFrame rotation ids")
	for i = 1, count do
		local id = reader:u8("CFrame rotation id")
		if id == 0 then
			reader:need(36, "CFrame orientation")
			local source, at = reader:buffer(), reader:absolutePosition()
			rotations[i] = {
				buffer.readf32(source, at), buffer.readf32(source, at + 4), buffer.readf32(source, at + 8),
				buffer.readf32(source, at + 12), buffer.readf32(source, at + 16), buffer.readf32(source, at + 20),
				buffer.readf32(source, at + 24), buffer.readf32(source, at + 28), buffer.readf32(source, at + 32),
			}
			reader:skip(36)
		else
			local matrix = CFRAME_ROTATIONS[id]
			if matrix then
				rotations[i] = matrix
			else
				errors = setError(errors, i, string.format("unknown CFrame rotation id %s", TypeDecoder.hex(id)))
			end
		end
	end
	local xs = reader:interleavedF32(count, "CFrame X positions")
	local ys = reader:interleavedF32(count, "CFrame Y positions")
	local zs = reader:interleavedF32(count, "CFrame Z positions")
	local values = table.create(count)
	for i = 1, count do
		local m = rotations[i]
		if m then
			local value, message = Values.cframeFromNumbers(xs[i], ys[i], zs[i], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9])
			if value == nil then
				errors = setError(errors, i, message)
			else
				values[i] = value
			end
		end
	end
	return values, errors
end

----------------------------------------------------------------------
-- Built-in decoders
----------------------------------------------------------------------

-- The built-in decoders, built once. Only Parser uses this instance (callers get
-- their own copy from createRegistry), so nothing can change it between loads.
local defaultRegistry

function TypeDecoder.default()
	if defaultRegistry == nil then
		defaultRegistry = TypeDecoder.createRegistry()
	end
	return defaultRegistry
end

function TypeDecoder.createRegistry()
	local registry = TypeDecoder.newRegistry()

	registry:register(0x01, "String", function(reader, count)
		reader:need(count * 4, "string values")
		local values = table.create(count)
		for i = 1, count do
			values[i] = reader:string("string value")
		end
		return values
	end)

	registry:register(0x02, "bool", decodeBools)

	registry:register(0x03, "int", function(reader, count)
		return reader:interleavedI32(count, "int values")
	end)

	registry:register(0x04, "float", function(reader, count)
		return reader:interleavedF32(count, "float values")
	end)

	registry:register(0x05, "double", function(reader, count)
		reader:need(count * 8, "double values")
		local values = table.create(count)
		for i = 1, count do
			values[i] = reader:f64()
		end
		return values
	end)

	registry:register(0x06, "UDim", function(reader, count)
		local scale = reader:interleavedF32(count, "UDim scales")
		local offset = reader:interleavedI32(count, "UDim offsets")
		local values = table.create(count)
		for i = 1, count do
			values[i] = UDim.new(scale[i], offset[i])
		end
		return values
	end)

	registry:register(0x07, "UDim2", function(reader, count)
		local xs = reader:interleavedF32(count, "UDim2 X scales")
		local ys = reader:interleavedF32(count, "UDim2 Y scales")
		local xo = reader:interleavedI32(count, "UDim2 X offsets")
		local yo = reader:interleavedI32(count, "UDim2 Y offsets")
		local values = table.create(count)
		for i = 1, count do
			values[i] = UDim2.new(xs[i], xo[i], ys[i], yo[i])
		end
		return values
	end)

	registry:register(0x08, "Ray", function(reader, count)
		reader:need(count * 24, "Ray values")
		return collect(count, function()
			local ox, oy, oz = reader:f32(), reader:f32(), reader:f32()
			local dx, dy, dz = reader:f32(), reader:f32(), reader:f32()
			return Ray.new(Vector3.new(ox, oy, oz), Vector3.new(dx, dy, dz))
		end)
	end)

	registry:register(0x09, "Faces", function(reader, count)
		reader:need(count, "Faces values")
		return collect(count, function()
			return Values.faces(bit32.band(reader:u8(), 0x3F))
		end)
	end)

	registry:register(0x0A, "Axes", function(reader, count)
		reader:need(count, "Axes values")
		return collect(count, function()
			return Values.axes(bit32.band(reader:u8(), 0x07))
		end)
	end)

	registry:register(0x0B, "BrickColor", function(reader, count)
		local numbers = reader:interleavedU32(count, "BrickColor values")
		return collect(count, function(i)
			return Values.brickColor(numbers[i])
		end)
	end)

	registry:register(0x0C, "Color3", function(reader, count)
		local r = reader:interleavedF32(count, "Color3 R")
		local g = reader:interleavedF32(count, "Color3 G")
		local b = reader:interleavedF32(count, "Color3 B")
		local values = table.create(count)
		for i = 1, count do
			values[i] = Color3.new(r[i], g[i], b[i])
		end
		return values
	end)

	registry:register(0x0D, "Vector2", function(reader, count)
		local x = reader:interleavedF32(count, "Vector2 X")
		local y = reader:interleavedF32(count, "Vector2 Y")
		local values = table.create(count)
		for i = 1, count do
			values[i] = Vector2.new(x[i], y[i])
		end
		return values
	end)

	registry:register(0x0E, "Vector3", function(reader, count)
		local x = reader:interleavedF32(count, "Vector3 X")
		local y = reader:interleavedF32(count, "Vector3 Y")
		local z = reader:interleavedF32(count, "Vector3 Z")
		local values = table.create(count)
		for i = 1, count do
			values[i] = Vector3.new(x[i], y[i], z[i])
		end
		return values
	end)

	registry:register(0x10, "CFrame", decodeCFrames)

	registry:register(0x12, "token", function(reader, count)
		local numbers = reader:interleavedU32(count, "Enum values")
		local values = table.create(count)
		for i = 1, count do
			values[i] = Values.token(numbers[i])
		end
		return values
	end)

	registry:register(0x13, "Ref", function(reader, count)
		local referents = reader:referents(count, "Referent values")
		local values = table.create(count)
		for i = 1, count do
			values[i] = Values.reference(TypeDecoder.referentName(referents[i]))
		end
		return values
	end)

	registry:register(0x14, "Vector3int16", function(reader, count)
		reader:need(count * 6, "Vector3int16 values")
		return collect(count, function()
			return Values.vector3int16(reader:i16(), reader:i16(), reader:i16())
		end)
	end)

	registry:register(0x15, "NumberSequence", function(reader, count)
		local values = table.create(count)
		local errors = nil
		for i = 1, count do
			local keypoints = reader:u32("NumberSequence keypoint count")
			reader:need(keypoints * 12, "NumberSequence keypoints")
			local rows = table.create(keypoints)
			for k = 1, keypoints do
				rows[k] = { reader:f32(), reader:f32(), reader:f32() }
			end
			local value, message = Values.numberSequence(rows)
			if value == nil then
				errors = setError(errors, i, message)
			else
				values[i] = value
			end
		end
		return values, errors
	end)

	registry:register(0x16, "ColorSequence", function(reader, count)
		local values = table.create(count)
		local errors = nil
		for i = 1, count do
			local keypoints = reader:u32("ColorSequence keypoint count")
			reader:need(keypoints * 20, "ColorSequence keypoints")
			local rows = table.create(keypoints)
			for k = 1, keypoints do
				local time, r, g, b = reader:f32(), reader:f32(), reader:f32(), reader:f32()
				reader:f32() -- envelope: serialized but unused
				rows[k] = { time, r, g, b }
			end
			local value, message = Values.colorSequence(rows)
			if value == nil then
				errors = setError(errors, i, message)
			else
				values[i] = value
			end
		end
		return values, errors
	end)

	registry:register(0x17, "NumberRange", function(reader, count)
		reader:need(count * 8, "NumberRange values")
		return collect(count, function()
			return Values.numberRange(reader:f32(), reader:f32())
		end)
	end)

	registry:register(0x18, "Rect", function(reader, count)
		local minX = reader:interleavedF32(count, "Rect Min.X")
		local minY = reader:interleavedF32(count, "Rect Min.Y")
		local maxX = reader:interleavedF32(count, "Rect Max.X")
		local maxY = reader:interleavedF32(count, "Rect Max.Y")
		return collect(count, function(i)
			return Rect.new(minX[i], minY[i], maxX[i], maxY[i])
		end)
	end)

	registry:register(0x19, "PhysicalProperties", function(reader, count)
		local values = table.create(count)
		local errors = nil
		for i = 1, count do
			local flags = reader:u8("PhysicalProperties flags")
			if bit32.band(flags, 1) == 0 then
				values[i] = TypeRegistry.NoValue -- default physics: leave the property untouched
			else
				local acoustic = bit32.band(flags, 2) ~= 0
				reader:need(acoustic and 24 or 20, "custom physical properties")
				local density, friction, elasticity = reader:f32(), reader:f32(), reader:f32()
				local frictionWeight, elasticityWeight = reader:f32(), reader:f32()
				local absorption = acoustic and reader:f32() or nil
				local value, message = Values.physicalProperties(density, friction, elasticity, frictionWeight, elasticityWeight, absorption)
				if value == nil then
					errors = setError(errors, i, message)
				else
					values[i] = value
				end
			end
		end
		return values, errors
	end)

	registry:register(0x1A, "Color3uint8", function(reader, count)
		reader:need(count * 3, "Color3uint8 values")
		local r = reader:bytes(count)
		local g = reader:bytes(count)
		local b = reader:bytes(count)
		return collect(count, function(i)
			return Values.color3Bytes(string.byte(r, i), string.byte(g, i), string.byte(b, i))
		end)
	end)

	registry:register(0x1B, "int64", function(reader, count)
		return reader:interleavedI64(count, "int64 values")
	end)

	-- Index into the SSTR chunk. Resolved later through Context.SharedStrings,
	-- exactly like an RBXMX SharedString identifier.
	registry:register(0x1C, "SharedString", function(reader, count)
		local indices = reader:interleavedU32(count, "SharedString indices")
		local values = table.create(count)
		for i = 1, count do
			values[i] = Values.sharedString(tostring(indices[i]))
		end
		return values
	end)

	registry:registerUnsupported(0x1D, "Bytecode",
		"precompiled Luau bytecode is never interpreted or loaded (unsigned bytecode is unsafe)")

	registry:register(0x1E, "OptionalCoordinateFrame", function(reader, count)
		local inner = reader:u8("OptionalCoordinateFrame inner type")
		if inner ~= 0x10 then
			Reader.raise("InvalidValue", string.format("OptionalCoordinateFrame must embed a CFrame column (0x10), found %s", TypeDecoder.hex(inner)))
		end
		local frames, frameErrors = decodeCFrames(reader, count)
		local flagType = reader:u8("OptionalCoordinateFrame flag type")
		if flagType ~= 0x02 then
			Reader.raise("InvalidValue", string.format("OptionalCoordinateFrame must end with a bool column (0x02), found %s", TypeDecoder.hex(flagType)))
		end
		local flags, flagErrors = decodeBools(reader, count)
		local values = table.create(count)
		local errors = nil
		for i = 1, count do
			if flagErrors and flagErrors[i] then
				errors = setError(errors, i, flagErrors[i])
			elseif flags[i] then
				if frames[i] ~= nil then
					values[i] = frames[i]
				else
					errors = setError(errors, i, frameErrors and frameErrors[i] or "malformed CFrame")
				end
			else
				values[i] = TypeRegistry.NoValue
			end
		end
		return values, errors
	end)

	registry:registerUnsupported(0x1F, "UniqueId",
		"engine-assigned identifiers are not assignable from scripts")

	registry:register(0x20, "Font", function(reader, count)
		local values = table.create(count)
		local errors = nil
		for i = 1, count do
			local family = reader:string("Font family")
			local weightNumber = reader:u16("Font weight")
			local styleNumber = reader:u8("Font style")
			reader:string("Font cached face ID") -- not exposed by any API
			local weight, werr = EnumParser.fromEnum(Enum.FontWeight, weightNumber)
			local style, serr = EnumParser.fromEnum(Enum.FontStyle, styleNumber)
			if not weight then
				errors = setError(errors, i, "Weight: " .. tostring(werr))
			elseif not style then
				errors = setError(errors, i, "Style: " .. tostring(serr))
			else
				local value, message = Values.font(family, weight, style)
				if value == nil then
					errors = setError(errors, i, message)
				else
					values[i] = value
				end
			end
		end
		return values, errors
	end)

	-- Capability bit flags: an interleaved zig-zag int64 array like Int64, as
	-- rbx-dom's reader does; checked against Studio's
	-- number-values-with-security-capabilities model. Assigning capabilities
	-- needs security permission, so PropertyMap skips these by name anyway.
	registry:register(0x21, "SecurityCapabilities", function(reader, count)
		return reader:interleavedI64(count, "SecurityCapabilities values")
	end)

	-- Content: per-value kind (zig-zag int: 0 none, 1 uri, 2 object), then the
	-- URI strings, the object referents and the (ignored) external referents.
	registry:register(0x22, "Content", function(reader, count)
		local kinds = reader:interleavedI32(count, "Content source types")
		local uriCount = reader:u32("Content URI count")
		reader:need(uriCount * 4, "Content URIs")
		local uris = table.create(uriCount)
		for i = 1, uriCount do
			uris[i] = reader:string("Content URI")
		end
		local objectCount = reader:u32("Content object count")
		reader:referents(objectCount, "Content object referents")
		local externalCount = reader:u32("Content external object count")
		reader:skip(externalCount * 4, "Content external object referents")

		local uriIndex = 0
		local values = table.create(count)
		local errors = nil
		for i = 1, count do
			local kind = kinds[i]
			if kind == 0 then
				values[i] = Values.content({ Kind = "None" })
			elseif kind == 1 then
				uriIndex += 1
				local uri = uris[uriIndex]
				if uri == nil then
					errors = setError(errors, i, "Content value refers to a URI that is not present in the chunk")
				elseif uri == "" then
					values[i] = Values.content({ Kind = "None" })
				else
					values[i] = Values.content({ Kind = "Uri", Uri = uri })
				end
			elseif kind == 2 then
				errors = setError(errors, i, "Content.fromObject references are not supported (object-backed content cannot be reconstructed)")
			else
				errors = setError(errors, i, string.format("unknown Content source type %d", kind))
			end
		end
		return values, errors
	end)

	registry:registerUnsupported(0x23, "AssetContentMap",
		"voxel/bundle content maps are opaque and cannot be assigned from scripts")

	return registry
end

return TypeDecoder
