--!strict
-- Parses the top-level <SharedStrings> section. Entries are Base64 payloads
-- keyed by an identifier attribute (`md5` in current exports). The identifier
-- is only ever used as an opaque lookup key: it is not verified or recomputed.

local Base64 = require(script.Parent.Base64)
local Node = require(script.Parent.Parent.XML.Node)

local SharedStrings = {}

local KEY_ATTRIBUTES = { "md5", "hash", "key", "id" }

export type Result = {
	Values: {[string]: string},
	Errors: {string},
}

function SharedStrings.parse(root: Node.Node): Result
	local result: Result = { Values = {}, Errors = {} }
	local section = Node.firstChild(root, "SharedStrings")
	if not section then
		return result
	end
	for _, entry in ipairs(Node.childrenWithTag(section, "SharedString")) do
		local key: string? = nil
		for _, attribute in ipairs(KEY_ATTRIBUTES) do
			if entry.attrs[attribute] then
				key = entry.attrs[attribute]
				break
			end
		end
		if not key then
			table.insert(result.Errors, string.format("line %d: <SharedString> has no identifier attribute", entry.line or 0))
			continue
		end
		local decoded, err = Base64.decode(Node.rawText(entry))
		if decoded == nil then
			table.insert(result.Errors, string.format("SharedString '%s': %s", key, err or "invalid Base64"))
			continue
		end
		result.Values[key] = decoded
	end
	return result
end

function SharedStrings.lookup(values: {[string]: string}, key: string): string?
	return values[(string.gsub(key, "^%s*(.-)%s*$", "%1"))]
end

-- Resolves `key` against the load context's SharedStrings (filled from the
-- RBXMX <SharedStrings> section or the RBXM SSTR chunk). Returns the value, or
-- nil + a message; an unresolved key is counted in the diagnostics.
function SharedStrings.resolve(ctx: any, key: string): (string?, string?)
	local values = ctx and ctx.SharedStrings
	local value: string? = nil
	if values then
		value = SharedStrings.lookup(values, key)
	end
	if value == nil then
		if ctx and ctx.Diagnostics then
			ctx.Diagnostics:increment("SharedStringsUnresolved")
		end
		return nil, "unresolved SharedString '" .. key .. "'"
	end
	return value, nil
end

return SharedStrings
