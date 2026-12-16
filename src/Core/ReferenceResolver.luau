--!nonstrict
-- Two-phase Instance reference handling. Phase 1 (during construction):
-- register() every created instance by referent and defer() every Ref
-- property. Phase 2: resolveAll() once the whole tree exists, so forward,
-- backward and circular references all work. Nothing is resolved early.

local ReferenceResolver = {}
ReferenceResolver.__index = ReferenceResolver

local function assignReference(instance, property, target)
	instance[property] = target -- nil clears the reference
end

function ReferenceResolver.new(diagnostics)
	return setmetatable({
		_diagnostics = diagnostics,
		_referents = {},
		_pending = {},
	}, ReferenceResolver)
end

function ReferenceResolver:register(referent: string?, instance)
	if referent == nil then
		return
	end
	if self._referents[referent] ~= nil then
		self._diagnostics:warn({ Referent = referent, Class = instance.ClassName }, "DuplicateReferent",
			"referent '" .. referent .. "' is used by more than one Item; later references resolve to the last one")
	end
	self._referents[referent] = instance
end

function ReferenceResolver:isRegistered(referent: string): boolean
	return self._referents[referent] ~= nil
end

function ReferenceResolver:defer(instance, property: string, referent: string, info)
	table.insert(self._pending, { Instance = instance, Property = property, Referent = referent, Info = info })
end

function ReferenceResolver:pendingCount(): number
	return #self._pending
end

function ReferenceResolver:resolveAll()
	local diagnostics = self._diagnostics
	for _, entry in ipairs(self._pending) do
		local info = entry.Info
		local target
		local ok = true
		if entry.Referent ~= "null" then
			target = self._referents[entry.Referent]
			if target == nil then
				ok = false
				diagnostics:increment("ReferencesFailed")
				diagnostics:fail(info, "UnresolvedReference",
					"no Item with referent '" .. entry.Referent .. "' exists in this file")
			end
		end
		if ok then
			local success, err = pcall(assignReference, entry.Instance, entry.Property, target)
			if success then
				diagnostics:increment("ReferencesResolved")
			else
				diagnostics:increment("ReferencesFailed")
				diagnostics:fail(info, "ReferenceAssignment",
					"could not assign reference '" .. entry.Referent .. "': " .. tostring(err))
			end
		end
	end
	self._pending = {}
end

return ReferenceResolver
