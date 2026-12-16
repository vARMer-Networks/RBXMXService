--!nonstrict
-- Format-independent value construction.
--
-- Both input formats end up here: the XML type handlers parse text into plain
-- numbers, the binary type decoders read bytes into plain numbers, and each
-- then calls the same constructor. Validation rules and error messages are
-- therefore identical for RBXMX and RBXM, and no module needs to know where a
-- value came from.
--
-- Constructors return `value` or `nil, "why"`; they never raise.

local TypeRegistry = require(script.Parent.Parent.Properties.TypeRegistry)
local EnumParser = require(script.Parent.EnumParser)

local Values = {}

----------------------------------------------------------------------
-- Markers (resolved later by PropertyAssigner / ReferenceResolver)
----------------------------------------------------------------------

-- An enum token. Which enum it belongs to depends on the live property, so it
-- is deferred; `.Number` lets callers that know the enum type resolve it.
-- A token marker is immutable and fully determined by its number, and files
-- hold a few hundred distinct values across millions of tokens, so markers are
-- shared (bounded: the numbers come from untrusted files).
local tokenCache = {}
local tokenCacheSize = 0
local TOKEN_CACHE_LIMIT = 4096

function Values.token(number: number)
	local cached = tokenCache[number]
	if cached then
		return cached
	end
	local deferred = TypeRegistry.deferred(function(instance, propertyName)
		return EnumParser.fromInstanceProperty(instance, propertyName, number)
	end)
	deferred.Number = number
	if tokenCacheSize < TOKEN_CACHE_LIMIT then
		tokenCacheSize += 1
		tokenCache[number] = deferred
	end
	return deferred
end

function Values.reference(referent: string)
	return TypeRegistry.reference(referent)
end

-- A Content descriptor: { Kind = "None" } or { Kind = "Uri", Uri = "..." }.
function Values.content(descriptor)
	return { __vLoaderMarker = "Content", Descriptor = descriptor }
end

-- A SharedString identified by an opaque key, looked up in the load context.
function Values.sharedString(key: string)
	return { __vLoaderMarker = "SharedString", Key = key }
end

----------------------------------------------------------------------
-- Scalars and colours
----------------------------------------------------------------------

function Values.brickColor(number: number)
	local ok, color = pcall(BrickColor.new, number)
	if not ok then
		return nil, "invalid BrickColor number " .. tostring(number)
	end
	return color
end

-- Packed 0xAARRGGBB (alpha ignored) -> Color3.
function Values.color3Packed(packed: number)
	return Color3.new(
		bit32.band(bit32.rshift(packed, 16), 255) / 255,
		bit32.band(bit32.rshift(packed, 8), 255) / 255,
		bit32.band(packed, 255) / 255)
end

function Values.color3Bytes(r: number, g: number, b: number)
	return Color3.new(r / 255, g / 255, b / 255)
end

----------------------------------------------------------------------
-- Vectors
----------------------------------------------------------------------

local function int16Problem(values: {number}, names: {string}): string?
	for index, value in ipairs(values) do
		if value ~= math.floor(value) or value < -32768 or value > 32767 then
			return "<" .. names[index] .. "> must be an int16, got " .. tostring(value)
		end
	end
	return nil
end

function Values.vector3int16(x: number, y: number, z: number)
	local problem = int16Problem({ x, y, z }, { "X", "Y", "Z" })
	if problem then
		return nil, problem
	end
	return Vector3int16.new(x, y, z)
end

function Values.vector2int16(x: number, y: number)
	local problem = int16Problem({ x, y }, { "X", "Y" })
	if problem then
		return nil, problem
	end
	return Vector2int16.new(x, y)
end

-- Bit order of the `Faces` mask (bit 0 first). RBXMX and RBXM use the same
-- mask: the binary spec text lists the faces "Front, Bottom, Left, Back, Top,
-- Right", which is bit 5 down to bit 0 - verified against Studio's `faces`
-- test model, where the RBXM bytes equal the RBXMX integers.
Values.FaceOrder = { "Right", "Top", "Back", "Left", "Bottom", "Front" }

function Values.faces(mask: number)
	local args = {}
	for index, name in ipairs(Values.FaceOrder) do
		if bit32.band(mask, bit32.lshift(1, index - 1)) ~= 0 then
			table.insert(args, Enum.NormalId[name])
		end
	end
	return Faces.new(table.unpack(args))
end

local AXIS_ORDER = { "X", "Y", "Z" }

function Values.axes(mask: number)
	local args = {}
	for index, name in ipairs(AXIS_ORDER) do
		if bit32.band(mask, bit32.lshift(1, index - 1)) ~= 0 then
			table.insert(args, Enum.Axis[name])
		end
	end
	return Axes.new(table.unpack(args))
end

----------------------------------------------------------------------
-- CFrame
----------------------------------------------------------------------

Values.CFrameComponents = { "X", "Y", "Z", "R00", "R01", "R02", "R10", "R11", "R12", "R20", "R21", "R22" }

-- `v` holds the 12 components in Values.CFrameComponents order. They are
-- passed through unchanged so the rotation matrix is kept exactly as stored.
function Values.cframe(v: {number})
	for index, n in ipairs(v) do
		if n ~= n or n == math.huge or n == -math.huge then
			return nil, "<" .. Values.CFrameComponents[index] .. "> must be finite"
		end
	end
	return CFrame.new(table.unpack(v))
end

-- Same as Values.cframe for callers that already hold the 12 numbers (the
-- binary decoder), without building a table per value. `n - n == 0` is false
-- for NaN and for +/-infinity.
function Values.cframeFromNumbers(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
	if x - x == 0 and y - y == 0 and z - z == 0
		and r00 - r00 == 0 and r01 - r01 == 0 and r02 - r02 == 0
		and r10 - r10 == 0 and r11 - r11 == 0 and r12 - r12 == 0
		and r20 - r20 == 0 and r21 - r21 == 0 and r22 - r22 == 0 then
		return CFrame.new(x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22)
	end
	return Values.cframe({ x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 }) -- names the bad component
end

----------------------------------------------------------------------
-- Sequences
----------------------------------------------------------------------

local function checkTimes(times: {number}): string?
	if #times < 2 then
		return "a sequence needs at least 2 keypoints, found " .. #times
	end
	if times[1] ~= 0 then
		return "first keypoint time must be 0, got " .. tostring(times[1])
	end
	if times[#times] ~= 1 then
		return "last keypoint time must be 1, got " .. tostring(times[#times])
	end
	for i = 2, #times do
		if times[i] < times[i - 1] then
			return "keypoint times must be in ascending order"
		end
	end
	return nil
end

-- rows: { {time, value, envelope}, ... }
function Values.numberSequence(rows)
	local times = {}
	for i, row in ipairs(rows) do
		times[i] = row[1]
	end
	local problem = checkTimes(times)
	if problem then
		return nil, problem
	end
	local keypoints = {}
	for _, row in ipairs(rows) do
		table.insert(keypoints, NumberSequenceKeypoint.new(row[1], row[2], row[3]))
	end
	local ok, result = pcall(NumberSequence.new, keypoints)
	if not ok then
		return nil, tostring(result)
	end
	return result
end

-- rows: { {time, r, g, b}, ... }
function Values.colorSequence(rows)
	local times = {}
	for i, row in ipairs(rows) do
		times[i] = row[1]
	end
	local problem = checkTimes(times)
	if problem then
		return nil, problem
	end
	local keypoints = {}
	for _, row in ipairs(rows) do
		table.insert(keypoints, ColorSequenceKeypoint.new(row[1], Color3.new(row[2], row[3], row[4])))
	end
	local ok, result = pcall(ColorSequence.new, keypoints)
	if not ok then
		return nil, tostring(result)
	end
	return result
end

function Values.numberRange(min: number, max: number)
	if min > max then
		return nil, "NumberRange minimum is greater than maximum"
	end
	return NumberRange.new(min, max)
end

----------------------------------------------------------------------
-- Physics and fonts
----------------------------------------------------------------------

-- `acousticAbsorption` is only passed when the file stored it.
function Values.physicalProperties(density, friction, elasticity, frictionWeight, elasticityWeight, acousticAbsorption)
	local ok, result
	if acousticAbsorption ~= nil then
		ok, result = pcall(PhysicalProperties.new, density, friction, elasticity, frictionWeight, elasticityWeight, acousticAbsorption)
	else
		ok, result = pcall(PhysicalProperties.new, density, friction, elasticity, frictionWeight, elasticityWeight)
	end
	if not ok then
		return nil, tostring(result)
	end
	return result
end

Values.DefaultFontFamily = "rbxasset://fonts/families/SourceSansPro.json"

-- family: content URI ("" or nil selects the default family); weight/style are
-- Enum.FontWeight / Enum.FontStyle items (nil selects Regular / Normal).
function Values.font(family: string?, weight, style)
	if family == nil or family == "" then
		family = Values.DefaultFontFamily
	end
	local ok, result = pcall(Font.new, family, weight or Enum.FontWeight.Regular, style or Enum.FontStyle.Normal)
	if not ok then
		return nil, tostring(result)
	end
	return result
end

return Values
