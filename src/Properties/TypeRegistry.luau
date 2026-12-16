--!nonstrict
-- Registry mapping serialized property type tags (e.g. "Vector3") to handlers.
-- New handlers can be added without touching the central parser:
--
--   registry:register("MyType", function(node, ctx, info)
--       return value        -- success
--       return nil, "why"   -- malformed value
--       return TypeRegistry.NoValue   -- valid, but nothing to assign
--   end)
--
-- A handler receives the property's XML node, the load Context and an `info`
-- table ({Class, Instance, Referent, Property, Type}).

local TypeRegistry = {}
TypeRegistry.__index = TypeRegistry

-- Sentinel: the value was well-formed but means "leave the property alone".
TypeRegistry.NoValue = table.freeze({ __vLoaderMarker = "NoValue" })

-- A value that needs the live instance to be interpreted (enums, BrickColor).
function TypeRegistry.deferred(resolve)
	return { __vLoaderMarker = "Deferred", Resolve = resolve }
end

-- An instance reference, resolved in the second pass by ReferenceResolver.
function TypeRegistry.reference(referent: string)
	return { __vLoaderMarker = "Reference", Referent = referent }
end

function TypeRegistry.markerOf(value): string?
	if type(value) == "table" then
		return rawget(value, "__vLoaderMarker")
	end
	return nil
end

function TypeRegistry.new()
	return setmetatable({ _handlers = {} }, TypeRegistry)
end

function TypeRegistry:register(typeName: string, handler, overwrite: boolean?)
	assert(type(typeName) == "string" and typeName ~= "", "type name must be a non-empty string")
	assert(type(handler) == "function", "handler must be a function")
	if self._handlers[typeName] and not overwrite then
		error(("a handler for '%s' is already registered (pass overwrite = true to replace it)"):format(typeName), 2)
	end
	self._handlers[typeName] = handler
end

function TypeRegistry:unregister(typeName: string)
	self._handlers[typeName] = nil
end

function TypeRegistry:get(typeName: string)
	return self._handlers[typeName]
end

function TypeRegistry:has(typeName: string): boolean
	return self._handlers[typeName] ~= nil
end

function TypeRegistry:list(): {string}
	local names = {}
	for name in pairs(self._handlers) do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

return TypeRegistry
