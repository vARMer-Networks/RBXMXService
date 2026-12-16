--!nonstrict
-- Turns a serialized property into a value.
--
--   * XML property (record.Node): dispatched to the handler registered for its
--     type tag. Contains no datatype logic itself; handlers live in
--     Properties/TypeHandlers and are registered into a TypeRegistry.
--   * Binary property (record.Value): already decoded by Binary/TypeDecoder into
--     the same normalized values; only markers that need the load context
--     (SharedString) are resolved here.
--
-- Both paths return the same (status, value-or-message) pair, which is what
-- lets PropertyAssigner and InstanceFactory stay format-independent.

local TypeRegistry = require(script.Parent.Parent.Properties.TypeRegistry)
local Node = require(script.Parent.Parent.XML.Node)
local SharedStrings = require(script.Parent.SharedStrings)
local Handlers = script.Parent.Parent.Properties.TypeHandlers

local PropertyParser = {}

PropertyParser.Status = {
	Ok = "Ok",
	NoValue = "NoValue",
	Invalid = "Invalid",
	Unsupported = "Unsupported",
}

-- A registry holding every built-in handler. Extend it with
-- registry:register(...) and pass it as options.Registry.
function PropertyParser.createRegistry()
	local registry = TypeRegistry.new()
	for _, name in ipairs({ "Primitive", "Vector", "CFrame", "Color", "Sequence", "Geometry", "Miscellaneous" }) do
		require(Handlers[name]).register(registry)
	end
	return registry
end

-- Returns status, value-or-message for an XML property node.
function PropertyParser.parse(registry, node, ctx, info)
	local ptype = node.tag
	local handler = registry:get(ptype)
	if not handler then
		return PropertyParser.Status.Unsupported, "no handler registered for type '" .. tostring(ptype) .. "'"
	end
	local ok, value, err = pcall(handler, node, ctx, info)
	if not ok then
		return PropertyParser.Status.Invalid, "handler for '" .. ptype .. "' raised an error: " .. tostring(value)
	end
	if value == nil then
		return PropertyParser.Status.Invalid, err or "malformed value"
	end
	if value == TypeRegistry.NoValue then
		return PropertyParser.Status.NoValue, nil
	end
	return PropertyParser.Status.Ok, value
end

-- Returns status, value-or-message for a normalized property record
-- ({ Name, Type, Node } for XML, { Name, Type, Value | Error | Unsupported } for
-- binary).
function PropertyParser.decode(registry, ctx, record, info)
	if record.Node ~= nil then
		return PropertyParser.parse(registry, record.Node, ctx, info)
	end
	if record.Unsupported ~= nil then
		return PropertyParser.Status.Unsupported, record.Unsupported
	end
	if record.Error ~= nil then
		return PropertyParser.Status.Invalid, record.Error
	end
	local value = record.Value
	if value == nil then
		return PropertyParser.Status.Invalid, "property has no value"
	end
	if value == TypeRegistry.NoValue then
		return PropertyParser.Status.NoValue, nil
	end
	if type(value) == "table" and rawget(value, "__vLoaderMarker") == "SharedString" then
		local resolved, err = SharedStrings.resolve(ctx, value.Key)
		if resolved == nil then
			return PropertyParser.Status.Invalid, err
		end
		return PropertyParser.Status.Ok, resolved
	end
	return PropertyParser.Status.Ok, value
end

-- True when the property carries no data at all (an empty blob).
function PropertyParser.isEmpty(record): boolean
	if record.Node ~= nil then
		return Node.trimmedText(record.Node) == "" and #record.Node.children == 0
	end
	return record.Empty == true
end

-- The string held by a string-typed property, else nil. Used to read an
-- instance's Name without running the full assignment path.
function PropertyParser.stringValue(record): string?
	if record.Node ~= nil then
		if record.Type == "string" then
			return Node.rawText(record.Node)
		end
		return nil
	end
	if type(record.Value) == "string" and (record.Type == "string" or record.TypeId ~= nil) then
		return record.Value
	end
	return nil
end

return PropertyParser
