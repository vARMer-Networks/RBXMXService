--!nonstrict
-- Reduces a normalized document (from either format) to a plain comparable
-- structure, so an RBXMX file and the RBXM file of the same model can be
-- compared value by value.
--
-- Referents differ between the files, so references are replaced by the
-- depth-first position of their target. Numbers are rounded to float32 by
-- Mock.flatten (RBXMX holds shortened decimals, RBXM holds float32 bits).

local Lib = require(script.Parent.Lib)
local TypeRegistry = require(script.Parent.Parent.Parent.vLoader.Properties.TypeRegistry)
local Status = Lib.PropertyParser.Status

local Canonical = {}

local function describeValue(value, indexOf)
	local marker = TypeRegistry.markerOf(value)
	if marker == "Reference" then
		return { Ref = indexOf[value.Referent] or ("<" .. tostring(value.Referent) .. ">") }
	elseif marker == "Deferred" then
		return { Token = value.Number }
	elseif marker == "Content" then
		-- RBXMX has a Content element, RBXM stores the URI as a plain string; the
		-- assigner turns either into the same string/Content for the live property.
		return value.Descriptor.Kind == "Uri" and value.Descriptor.Uri or ""
	elseif typeof(value) == "BrickColor" then
		-- RBXMX files may store a BrickColor as <int>; the assigner converts by live type.
		return value.Number
	end
	return Lib.Mock.flatten(value)
end

-- Returns { Items = { {Class, Depth, Properties = {name -> {...}}} }, SharedStrings = n }
function Canonical.of(model)
	local ctx = Lib.Context.new({})
	ctx.SharedStrings = model.SharedStrings.Values

	local order, depths = {}, {}
	local indexOf = {}
	Lib.Document.walk(model.Items, function(item, depth)
		table.insert(order, item)
		depths[#order] = depth
		if item.Referent ~= nil then
			indexOf[item.Referent] = #order
		end
	end)

	local items = {}
	for index, item in ipairs(order) do
		local properties = {}
		for _, record in ipairs(item.Properties) do
			local info = { Class = item.Class, Referent = item.Referent, Property = record.Name, Type = record.Type }
			local status, value = Lib.PropertyParser.decode(ctx.Registry, ctx, record, info)
			local entry
			if status == Status.Ok then
				entry = describeValue(value, indexOf)
			elseif status == Status.NoValue then
				entry = { NoValue = true }
			elseif status == Status.Unsupported then
				entry = { Unsupported = true }
			else
				entry = { Invalid = value }
			end
			local key = record.Name
			if key == nil then
				key = "<unnamed>"
			end
			if properties[key] ~= nil then
				properties[key] = { Duplicate = true }
			else
				properties[key] = entry
			end
		end
		items[index] = { Class = item.Class, Depth = depths[index], Properties = properties }
	end
	local shared = 0
	for _ in pairs(model.SharedStrings.Values) do shared += 1 end
	return { Items = items, SharedStrings = shared }
end

-- Lists human-readable differences between two canonical documents.
function Canonical.diff(xml, binary, limit)
	local T = require(script.Parent.Parent.Framework)
	local out = {}
	local function add(message)
		if #out < (limit or 12) then
			table.insert(out, message)
		end
	end
	if #xml.Items ~= #binary.Items then
		add(string.format("item count: xml %d, binary %d", #xml.Items, #binary.Items))
		return out
	end
	if xml.SharedStrings ~= binary.SharedStrings then
		add(string.format("shared string count: xml %d, binary %d", xml.SharedStrings, binary.SharedStrings))
	end
	for index, a in ipairs(xml.Items) do
		local b = binary.Items[index]
		if a.Class ~= b.Class or a.Depth ~= b.Depth then
			add(string.format("item %d: xml %s@%d, binary %s@%d", index, a.Class, a.Depth, b.Class, b.Depth))
		else
			for name, value in pairs(a.Properties) do
				local other = b.Properties[name]
				if other == nil then
					add(string.format("item %d %s.%s: missing in binary (xml %s)", index, a.Class, name, T.show(value)))
				elseif not T.approxEqual(value, other) then
					add(string.format("item %d %s.%s: xml %s, binary %s", index, a.Class, name, T.show(value), T.show(other)))
				end
			end
			for name, value in pairs(b.Properties) do
				if a.Properties[name] == nil then
					add(string.format("item %d %s.%s: missing in xml (binary %s)", index, a.Class, name, T.show(value)))
				end
			end
		end
	end
	return out
end

return Canonical
