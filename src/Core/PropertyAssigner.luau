--!nonstrict
-- Maps, validates and assigns one serialized property onto an Instance.
-- Distinguishes: explicitly skipped, unsupported type, malformed value,
-- unknown property, read-only property, and other assignment failures. Every
-- outcome is recorded in Diagnostics; nothing is swallowed.
--
-- It works on normalized property records (see Core/Document), so the same
-- code assigns properties that came from RBXMX and from RBXM.

local PropertyMap = require(script.Parent.Parent.Properties.PropertyMap)
local PropertyParser = require(script.Parent.Parent.Serialization.PropertyParser)
local ContentParser = require(script.Parent.Parent.Serialization.ContentParser)
local EnumParser = require(script.Parent.Parent.Serialization.EnumParser)

local PropertyAssigner = {}

-- Maps a Roblox error message onto a failure category.
function PropertyAssigner.classify(message: string): string
	local lower = string.lower(tostring(message))
	if string.find(lower, "is not a valid member", 1, true) then
		return "UnknownProperty"
	elseif string.find(lower, "read only", 1, true) or string.find(lower, "read-only", 1, true)
		or string.find(lower, "lacking capability", 1, true) or string.find(lower, "cannot be assigned", 1, true)
		or string.find(lower, "cannot write", 1, true) then
		return "ReadOnly"
	elseif string.find(lower, "expected", 1, true) or string.find(lower, "invalid argument", 1, true)
		or string.find(lower, "out of range", 1, true) then
		return "InvalidValue"
	end
	return "AssignmentFailed"
end

local function readProperty(instance, property)
	return instance[property]
end

local function writeProperty(instance, property, value)
	instance[property] = value
end

-- What a property currently holds decides how serialized numbers/content are
-- adapted. That depends only on class + property, so the (pcall'd) read is done
-- once per class/property: class name -> property -> { Kind, EnumType }, or
-- false when the property cannot be read.
local liveTypes = {}

local function liveType(instance, property)
	local className = instance.ClassName
	local byProperty = liveTypes[className]
	if byProperty == nil then
		byProperty = {}
		liveTypes[className] = byProperty
	end
	local entry = byProperty[property]
	if entry == nil then
		local ok, current = pcall(readProperty, instance, property)
		if ok then
			local kind = typeof(current)
			entry = { Kind = kind, EnumType = kind == "EnumItem" and current.EnumType or nil }
		else
			entry = false
		end
		byProperty[property] = entry
	end
	if entry then
		return entry.Kind, entry.EnumType
	end
	return nil, nil
end

-- Converts a Content descriptor to whatever the live property expects.
local function adaptContent(instance, property: string, descriptor)
	local kind = liveType(instance, property)
	if kind == "Content" then
		local content = ContentParser.toContent(descriptor)
		if content == nil then
			return nil, "Content datatype is not available in this environment"
		end
		return content
	elseif kind == "string" then
		return ContentParser.toString(descriptor)
	end
	-- property unreadable: fall back on the API naming convention
	if string.sub(property, -7) == "Content" then
		local content = ContentParser.toContent(descriptor)
		if content ~= nil then
			return content
		end
	end
	return ContentParser.toString(descriptor)
end

-- Integers serialized for BrickColor / enum properties (older files).
local function adaptNumber(instance, property: string, value: number)
	local kind, current = liveType(instance, property) -- (current = the EnumType for enum properties)
	if kind == "BrickColor" then
		local ok, color = pcall(BrickColor.new, value)
		if ok then
			return color
		end
		return nil, "invalid BrickColor number " .. tostring(value)
	elseif kind == "EnumItem" then
		return EnumParser.fromEnum(current, value)
	end
	return value
end

local function applyTags(instance, packed: string)
	for tag in string.gmatch(packed, "[^%z]+") do
		instance:AddTag(tag)
	end
end

local function record(ctx, info, category: string, message: string)
	local diagnostics = ctx.Diagnostics
	diagnostics:increment("PropertiesFailed")
	if category == "UnknownProperty" or category == "ReadOnly" then
		-- common with files from other Roblox versions: a warning, but strict
		-- mode treats it as fatal
		if ctx.Options.Strict then
			diagnostics:fail(info, category, message)
		else
			diagnostics:warn(info, category, message)
		end
	else
		diagnostics:fail(info, category, message)
	end
end

-- Tags are a null-separated list stored in a string-like property. RBXMX tags
-- the type "BinaryString"; the binary format has a single string type, which the
-- decoder reports as "String".
local function isPackedTags(serializedName: string, ptype: string?): boolean
	return serializedName == "Tags" and (ptype == "BinaryString" or ptype == "String")
end

-- `prop` is a normalized property record; `consumed` is the set of
-- serialized names InstanceFactory already applied.
function PropertyAssigner.assign(ctx, instance, prop, info, consumed)
	local diagnostics = ctx.Diagnostics
	local serializedName = prop.Name
	local ptype = prop.Type
	-- `info` is the caller's per-item table. Diagnostics copy what they need from
	-- it, so it is updated in place rather than cloned for every property; code
	-- that keeps it beyond this call (deferred references) takes its own copy.
	info.Property = serializedName
	info.Type = ptype

	if not serializedName then
		diagnostics:increment("PropertiesFailed")
		diagnostics:fail(info, "MalformedProperty", "<" .. tostring(ptype) .. "> property has no name")
		return
	end
	if consumed and consumed[serializedName] then
		return
	end

	local action, target, unsupported = PropertyMap.resolve(serializedName)
	if action == "Skip" then
		if unsupported and PropertyParser.isEmpty(prop) then
			return -- empty blob: nothing is lost
		end
		diagnostics:skip(info, unsupported and "UnsupportedFormat" or "Skipped", target)
		return
	end
	local realName = target

	local status, value = PropertyParser.decode(ctx.Registry, ctx, prop, info)
	if status == PropertyParser.Status.Unsupported then
		diagnostics:unsupported(info, value)
		return
	elseif status == PropertyParser.Status.Invalid then
		record(ctx, info, "InvalidValue", value)
		return
	elseif status == PropertyParser.Status.NoValue then
		if diagnostics.Debug then
			diagnostics:log("no value to assign for " .. serializedName)
		end
		return
	end

	local marker = type(value) == "table" and rawget(value, "__vLoaderMarker") or nil
	if marker == "Reference" then
		ctx.References:defer(instance, realName, value.Referent, table.clone(info))
		return
	elseif marker == "Deferred" then
		local resolved, err = value.Resolve(instance, realName)
		if resolved == nil then
			record(ctx, info, "InvalidValue", err or "could not resolve value")
			return
		end
		value = resolved
	elseif marker == "Content" then
		local adapted, err = adaptContent(instance, realName, value.Descriptor)
		if adapted == nil then
			record(ctx, info, "InvalidValue", err or "could not convert content")
			return
		end
		value = adapted
	elseif type(value) == "number" and (ptype == "int" or ptype == "int64" or ptype == "float" or ptype == "double") then
		local adapted, err = adaptNumber(instance, realName, value)
		if adapted == nil then
			record(ctx, info, "InvalidValue", err or "could not convert number")
			return
		end
		value = adapted
	end

	if isPackedTags(serializedName, ptype) and type(value) == "string" then
		local ok, err = pcall(applyTags, instance, value)
		if ok then
			diagnostics:increment("PropertiesAssigned")
		else
			record(ctx, info, "AssignmentFailed", tostring(err))
		end
		return
	end

	local ok, err = pcall(writeProperty, instance, realName, value)
	if ok then
		diagnostics:increment("PropertiesAssigned")
	else
		record(ctx, info, PropertyAssigner.classify(err), tostring(err))
	end
end

return PropertyAssigner
