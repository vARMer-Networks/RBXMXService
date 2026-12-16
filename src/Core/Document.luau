--!nonstrict
-- Format-independent entry point for reading a model file.
--
--   RBXMX text --> XML/Document  (XML Document Adapter)    \
--                                                           >--> normalized document --> Loader
--   RBXM bytes --> Binary/Document (Binary Document Adapter)/
--
-- A normalized document is
--   {
--     Format = "xml" | "binary",
--     Version = string?,
--     Items = { item },                 -- root items
--     SharedStrings = { Values, Errors },
--     Issues = { { Severity, Category?, Message } },
--     ... format-specific inspection data (Document/Root for XML; Header,
--         Metadata, Chunks for binary)
--   }
-- and every item is { Class, Referent, Properties = { record }, Children = { item } }.
-- A property record carries `Name` and `Type` plus either an XML `Node` (decoded
-- by the TypeRegistry handlers) or an already decoded binary `Value`
-- (or `Error` / `Unsupported`). Nothing here creates Roblox Instances.

local XMLDocument = require(script.Parent.Parent.XML.Document)
local Scanner = require(script.Parent.Parent.XML.Scanner)
local Node = require(script.Parent.Parent.XML.Node)
local BinaryDocument = require(script.Parent.Parent.Binary.Document)
local ChunkReader = require(script.Parent.Parent.Binary.ChunkReader)
local Limits = require(script.Parent.Parent.Utilities.Limits)

local Document = {}

-- "binary" when `data` starts with the RBXM magic, "xml" for anything else that
-- is text, nil when it is not a string. (Malformed XML is reported by the XML
-- parser, so the input is not rejected here.)
function Document.detect(data: any): string?
	if type(data) ~= "string" then
		return nil
	end
	if ChunkReader.hasMagic(data) then
		return "binary"
	end
	return "xml"
end

-- options.Format forces a format ("xml" | "binary"); otherwise it is detected.
-- options.Limits are resolved Limits; options.BinaryRegistry a decoder registry;
-- options.FastXml allows the RBXMX scanner (it yields no DOM, so parse() leaves it off).
-- Returns a normalized document, or nil + message + category.
function Document.read(data: any, options: any?)
	options = options or {}
	local format = options.Format or Document.detect(data)
	if format == "xml" then
		if options.FastXml then
			-- Strict fast path for canonical files; nil means "use the generic parser".
			local fast = Scanner.read(data)
			if fast then
				return fast, nil, nil
			end
		end
		local model, err = XMLDocument.read(data)
		if not model then
			return nil, err, "Document"
		end
		return model, nil, nil
	elseif format == "binary" then
		if type(data) ~= "string" then
			return nil, "input must be a string containing RBXM binary data, got " .. type(data), "InvalidInput"
		end
		return BinaryDocument.read(data, options.Limits or Limits.resolve(nil), options.BinaryRegistry)
	end
	return nil, "input must be a string containing RBXMX XML or RBXM binary data, got " .. type(data), "InvalidInput"
end

-- Visits every item depth-first in document order (iteratively).
function Document.walk(items, visit: (any, number) -> ())
	local stackItems, stackDepths = {}, {}
	local top = 0
	for i = #items, 1, -1 do
		top += 1
		stackItems[top], stackDepths[top] = items[i], 1
	end
	while top > 0 do
		local item, depth = stackItems[top], stackDepths[top]
		stackItems[top], stackDepths[top] = nil, nil
		top -= 1
		visit(item, depth)
		local children = item.Children
		for i = #children, 1, -1 do
			top += 1
			stackItems[top], stackDepths[top] = children[i], depth + 1
		end
	end
end

-- Looks up a property record by serialized name (first match).
function Document.findProperty(item, name: string)
	for _, record in ipairs(item.Properties) do
		if record.Name == name then
			return record
		end
	end
	return nil
end

local function describeProperty(record)
	local out = { Name = record.Name, Type = record.Type }
	if record.Node ~= nil then
		out.Text = Node.rawText(record.Node)
		out.Node = record.Node
	else
		out.Value = record.Value
		out.TypeId = record.TypeId
		out.Error = record.Error
		out.Unsupported = record.Unsupported
		out.Empty = record.Empty
	end
	return out
end

local function describeItem(item)
	local properties = table.create(#item.Properties)
	for _, record in ipairs(item.Properties) do
		table.insert(properties, describeProperty(record))
	end
	return {
		Class = item.Class,
		Referent = item.Referent,
		Properties = properties,
		Children = {},
		IsService = item.IsService,
	}
end

-- Plain-table description of an item hierarchy, for vLoader.parse().
function Document.describe(root)
	local described = describeItem(root)
	local stack = { { root, described } }
	while #stack > 0 do
		local top = table.remove(stack)
		local item, out = top[1], top[2]
		for _, child in ipairs(item.Children) do
			local childOut = describeItem(child)
			table.insert(out.Children, childOut)
			table.insert(stack, { child, childOut })
		end
	end
	return described
end

return Document
