--!nonstrict
-- Deterministic fingerprint of what vLoader.load produces for an RBXMX file:
-- the instance tree with every assigned property value, the statistics and
-- every diagnostic entry. Used to prove that XML behaviour is unchanged
-- relative to a recorded baseline (see Specs/XmlBaseline.spec).
--
-- Depends only on the original public API, so the baseline can be generated
-- from any revision (tools/gen-xml-baseline.py).

local Mock = require(script.Parent.Parent.Mock.RobloxMock)

local Fingerprint = {}

local function fnv1a(text: string): number
	local hash = 2166136261
	for i = 1, #text do
		hash = bit32.bxor(hash, string.byte(text, i))
		-- 32-bit multiply by the FNV prime without leaving double precision
		local hi, lo = bit32.rshift(hash, 16), bit32.band(hash, 0xFFFF)
		hash = (lo * 16777619 + bit32.lshift(bit32.band(hi * 16777619, 0xFFFF), 16)) % 4294967296
	end
	return hash
end

local function serialize(value, out)
	local kind = type(value)
	if kind == "number" then
		table.insert(out, string.format("%.9g", value))
	elseif kind == "table" then
		local keys = {}
		for key in pairs(value) do table.insert(keys, key) end
		table.sort(keys, function(a, b)
			if type(a) == type(b) then return a < b end
			return tostring(a) < tostring(b)
		end)
		table.insert(out, "{")
		for _, key in ipairs(keys) do
			table.insert(out, tostring(key) .. "=")
			serialize(value[key], out)
			table.insert(out, ",")
		end
		table.insert(out, "}")
	else
		table.insert(out, string.format("%q", tostring(value)))
	end
end

-- Lua prefixes runtime errors with "<file>.luau:<line>: "; the location is
-- irrelevant to behaviour and changes whenever a file is edited.
local function withoutLocation(message: string): string
	return (string.gsub(message, "[%w%-_/%.]+%.luau:%d+: ", ""))
end

local function entryLine(entry)
	return table.concat({ tostring(entry.Category), tostring(entry.Class), tostring(entry.Property), tostring(entry.Type), tostring(entry.Referent), withoutLocation(tostring(entry.Message)) }, "|")
end

-- Text description of an instance tree: classes, hierarchy, every assigned
-- property value and tags. References are described by tree position.
function Fingerprint.tree(roots): string
	local lines = {}
	local index = {}
	local count = 0
	local function number(instance)
		count += 1
		index[instance] = count
		for _, child in ipairs(instance:GetChildren()) do number(child) end
	end
	for _, root in ipairs(roots) do number(root) end

	local function describe(instance, depth)
		local props = rawget(instance, "_props")
		local names = {}
		for key in pairs(props) do
			if string.sub(key, 1, 1) ~= "_" then table.insert(names, key) end
		end
		table.sort(names)
		table.insert(lines, string.rep(" ", depth) .. rawget(instance, "_class") .. " #" .. index[instance])
		for _, name in ipairs(names) do
			local value = props[name]
			local text = {}
			if typeof(value) == "Instance" then
				table.insert(text, "ref#" .. tostring(index[value]))
			else
				serialize(Mock.flatten(value), text)
			end
			table.insert(lines, string.rep(" ", depth + 1) .. name .. " = " .. table.concat(text))
		end
		local tags = instance:GetTags()
		if #tags > 0 then table.insert(lines, string.rep(" ", depth + 1) .. "tags = " .. table.concat(tags, ",")) end
		for _, child in ipairs(instance:GetChildren()) do describe(child, depth + 1) end
	end
	for _, root in ipairs(roots) do describe(root, 0) end
	return table.concat(lines, "\n")
end

-- Returns the dump text of loading `xml`.
function Fingerprint.dump(vLoader, xml: string, options): string
	local ok, roots, report = pcall(vLoader.load, xml, options or { WaitInterval = 0 })
	if not ok then
		return "ERROR " .. tostring(roots)
	end
	local lines = { Fingerprint.tree(roots) }
	table.insert(lines, "success=" .. tostring(report.Success) .. " version=" .. tostring(report.Version))
	local stats = {}
	for name in pairs(report.Statistics) do table.insert(stats, name) end
	table.sort(stats)
	for _, name in ipairs(stats) do table.insert(lines, "stat " .. name .. "=" .. report.Statistics[name]) end
	for _, kind in ipairs({ "Errors", "Warnings", "UnsupportedTypes", "SkippedProperties" }) do
		for _, entry in ipairs(report[kind]) do
			table.insert(lines, kind .. ": " .. entryLine(entry))
		end
	end
	return table.concat(lines, "\n")
end

-- "<hash>:<length>" of the dump.
function Fingerprint.of(vLoader, xml: string, options): string
	local text = Fingerprint.dump(vLoader, xml, options)
	return string.format("%08x:%d", fnv1a(text), #text)
end

return Fingerprint
