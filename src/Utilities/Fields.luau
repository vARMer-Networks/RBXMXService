--!strict
-- Helpers for reading numeric/structured fields out of XML nodes with
-- validation. Used by the datatype handlers.

local Node = require(script.Parent.Parent.XML.Node)

local Fields = {}

-- Parses a serialized number. Roblox writes INF / -INF / NAN for non-finite
-- floats. Returns nil for anything that is not a plain number.
function Fields.parseNumber(text: string?): number?
	if text == nil then
		return nil
	end
	local trimmed = string.gsub(text, "^%s*(.-)%s*$", "%1")
	if trimmed == "" then
		return nil
	end
	local upper = string.upper(trimmed)
	if upper == "INF" or upper == "+INF" then
		return math.huge
	elseif upper == "-INF" then
		return -math.huge
	elseif upper == "NAN" or upper == "-NAN" then
		return 0 / 0
	end
	if string.find(trimmed, "[xXbB_]") then
		return nil
	end
	return tonumber(trimmed)
end

-- Reads <tag>number</tag> from `parent`. Returns value or nil + message.
function Fields.number(parent: Node.Node, tag: string): (number?, string?)
	local child = Node.firstChild(parent, tag)
	if not child then
		return nil, "missing <" .. tag .. "> component"
	end
	local value = Fields.parseNumber(Node.rawText(child))
	if value == nil then
		return nil, "<" .. tag .. "> is not a valid number ('" .. Node.trimmedText(child) .. "')"
	end
	return value, nil
end

-- Reads several numeric children at once; returns an array in tag order.
function Fields.numbers(parent: Node.Node, tags: {string}): ({number}?, string?)
	local out: {number} = {}
	for index, tag in ipairs(tags) do
		local value, err = Fields.number(parent, tag)
		if value == nil then
			return nil, err
		end
		out[index] = value
	end
	return out, nil
end

-- Parses whitespace-separated numbers from the node's own text.
function Fields.numberList(node: Node.Node): ({number}?, string?)
	local out: {number} = {}
	for token in string.gmatch(Node.rawText(node), "%S+") do
		local value = Fields.parseNumber(token)
		if value == nil then
			return nil, "invalid number '" .. token .. "'"
		end
		table.insert(out, value)
	end
	return out, nil
end

-- Parses a packed unsigned integer (0 .. 2^32-1) from the node's own text.
function Fields.packedInteger(node: Node.Node): (number?, string?)
	local value = Fields.parseNumber(Node.rawText(node))
	if value == nil or value ~= math.floor(value) or value < 0 or value > 4294967295 then
		return nil, "expected an unsigned 32-bit integer, got '" .. Node.trimmedText(node) .. "'"
	end
	return value, nil
end

return Fields
