--!nonstrict
-- Fast path for reading canonical RBXMX (the way Roblox Studio writes it).
--
-- The generic parser builds a DOM node for every element, so a CFrame (12 numbers)
-- costs 25 tables before a single value is decoded. The scanner instead walks the
-- <Item>/<Properties> structure with anchored pattern matches and decodes the
-- common property types (strings, numbers, booleans, Vector3, CFrame, ...) straight
-- from the text. The result is the same normalized document the XML adapter builds.
--
-- It is an optimization and never a different parser:
--   * It only accepts input it has matched against an explicit, well-formed shape.
--     Anything else - a comment, an unexpected element, single-quoted attributes,
--     a malformed body, an unknown structure - makes `Scanner.read` return nil and
--     the caller uses the generic parser, so malformed documents still fail with
--     the same errors as before.
--   * A property whose type has no direct decoder, or whose text does not decode
--     cleanly, is handed to the generic parser as a small slice and the registered
--     handler decodes it as usual (so error messages are unchanged).
--   * It is only used with the built-in handlers: a custom `Registry` bypasses it.

local Parser = require(script.Parent.Parser)
local Entities = require(script.Parent.Entities)
local Fields = require(script.Parent.Parent.Utilities.Fields)
local Base64 = require(script.Parent.Parent.Serialization.Base64)
local Values = require(script.Parent.Parent.Serialization.Values)
local SharedStrings = require(script.Parent.Parent.Serialization.SharedStrings)

local Scanner = {}

local find, sub, match, gsub = string.find, string.sub, string.match, string.gsub
local tonumber, floor = tonumber, math.floor

-- XML whitespace is exactly these four characters (not Lua's %s).
local WS = "[ \t\r\n]*"
local SKIP_WS = "^[ \t\r\n]*" -- always matches (possibly empty)

local EMPTY = table.freeze({})

----------------------------------------------------------------------
-- Text and numbers
----------------------------------------------------------------------

-- Same result as Fields.parseNumber, with the common case (a plain decimal) first.
-- Text with any letter other than an exponent marker ("INF", "NAN", "0x10", ...) is
-- left to parseNumber: its special cases must stay bit-for-bit what they were
-- (tonumber("NAN") is a NaN with a different sign bit than parseNumber returns).
local function number(text: string): number?
	if not find(text, "[a-df-zA-DF-Z_]") then
		local n = tonumber(text)
		if n ~= nil then
			return n
		end
	end
	return Fields.parseNumber(text)
end

local function trimmed(text: string): string
	return (gsub(text, "^%s*(.-)%s*$", "%1"))
end

-- Reads an element body that holds only text (entities decoded, CDATA included)
-- followed by `close` ("</tag>"). Returns text, position after the close tag, and
-- whether the body was literally empty; or nil if the body holds any other markup.
local function readText(source: string, pos: number, close: string)
	local lt = find(source, "<", pos, true)
	if lt == nil then
		return nil
	end
	local closeLength = #close
	if sub(source, lt, lt + closeLength - 1) == close then
		local raw = sub(source, pos, lt - 1)
		if find(raw, "&", 1, true) then
			local decoded = Entities.decode(raw)
			if decoded == nil then
				return nil
			end
			raw = decoded
		end
		return raw, lt + closeLength, lt == pos
	end

	local parts, count = {}, 0
	while true do
		if lt > pos then
			local raw = sub(source, pos, lt - 1)
			if find(raw, "&", 1, true) then
				local decoded = Entities.decode(raw)
				if decoded == nil then
					return nil
				end
				raw = decoded
			end
			count += 1
			parts[count] = raw
		end
		if sub(source, lt, lt + closeLength - 1) == close then
			return table.concat(parts), lt + closeLength, false
		elseif sub(source, lt, lt + 8) == "<![CDATA[" then
			local finish = find(source, "]]>", lt + 9, true)
			if finish == nil then
				return nil
			end
			count += 1
			parts[count] = sub(source, lt + 9, finish - 1)
			pos = finish + 3
		else
			return nil -- a child element, comment or instruction: not a text body
		end
		lt = find(source, "<", pos, true)
		if lt == nil then
			return nil
		end
	end
end

-- The text up to the element's close tag, for bodies made of child elements.
local function readBody(source: string, pos: number, close: string)
	local start, finish = find(source, close, pos, true)
	if start == nil then
		return nil
	end
	return sub(source, pos, start - 1), finish + 1
end

----------------------------------------------------------------------
-- Direct decoders. Each returns value, position after the close tag, wasEmpty
-- (or nil to hand the property to the generic parser).
----------------------------------------------------------------------

local Decoders = {}

local function stringLike(source, pos, close)
	return readText(source, pos, close)
end
Decoders.string = stringLike
Decoders.ProtectedString = stringLike

Decoders.BinaryString = function(source, pos, close)
	local text, after, empty = readText(source, pos, close)
	if text == nil then
		return nil
	end
	local decoded = Base64.decode(text)
	if decoded == nil then
		return nil
	end
	return decoded, after, empty
end

Decoders.bool = function(source, pos, close)
	local text, after = readText(source, pos, close)
	if text == nil then
		return nil
	end
	if text ~= "true" and text ~= "false" then
		text = trimmed(text)
	end
	if text == "true" then
		return true, after, false
	elseif text == "false" then
		return false, after, false
	end
	return nil
end

local function numeric(source, pos, close)
	local text, after = readText(source, pos, close)
	if text == nil then
		return nil
	end
	local value = number(text)
	if value == nil then
		return nil
	end
	return value, after, false
end
Decoders.int = numeric
Decoders.int64 = numeric
Decoders.float = numeric
Decoders.double = numeric

Decoders.token = function(source, pos, close)
	local text, after = readText(source, pos, close)
	if text == nil then
		return nil
	end
	local value = number(text)
	if value == nil or value ~= floor(value) then
		return nil
	end
	return Values.token(value), after, false
end

Decoders.Ref = function(source, pos, close)
	local text, after = readText(source, pos, close)
	if text == nil then
		return nil
	end
	text = trimmed(text)
	if text == "" then
		text = "null"
	end
	return Values.reference(text), after, false
end

Decoders.Color3uint8 = function(source, pos, close)
	local text, after = readText(source, pos, close)
	if text == nil then
		return nil
	end
	local value = number(text)
	if value == nil or value ~= floor(value) or value < 0 or value > 4294967295 then
		return nil
	end
	return Values.color3Packed(value), after, false
end

local PATTERN_XYZ = "^" .. WS .. "<X>([^<&]*)</X>" .. WS .. "<Y>([^<&]*)</Y>" .. WS .. "<Z>([^<&]*)</Z>" .. WS .. "$"
local PATTERN_XY = "^" .. WS .. "<X>([^<&]*)</X>" .. WS .. "<Y>([^<&]*)</Y>" .. WS .. "$"

Decoders.Vector3 = function(source, pos, close)
	local body, after = readBody(source, pos, close)
	if body == nil then
		return nil
	end
	local x, y, z = match(body, PATTERN_XYZ)
	if x == nil then
		return nil
	end
	x, y, z = number(x), number(y), number(z)
	if x == nil or y == nil or z == nil then
		return nil
	end
	return Vector3.new(x, y, z), after, false
end

Decoders.Vector2 = function(source, pos, close)
	local body, after = readBody(source, pos, close)
	if body == nil then
		return nil
	end
	local x, y = match(body, PATTERN_XY)
	if x == nil then
		return nil
	end
	x, y = number(x), number(y)
	if x == nil or y == nil then
		return nil
	end
	return Vector2.new(x, y), after, false
end

local CFRAME_TAGS = { "X", "Y", "Z", "R00", "R01", "R02", "R10", "R11", "R12", "R20", "R21", "R22" }
local CFRAME_PATTERN = "^" .. WS
for _, tag in ipairs(CFRAME_TAGS) do
	CFRAME_PATTERN ..= "<" .. tag .. ">([^<&]*)</" .. tag .. ">" .. WS
end
CFRAME_PATTERN ..= "$"

local function cframe(source, pos, close)
	local body, after = readBody(source, pos, close)
	if body == nil then
		return nil
	end
	local c = { match(body, CFRAME_PATTERN) }
	if #c ~= 12 then
		return nil
	end
	local n = {}
	for i = 1, 12 do
		local value = number(c[i])
		if value == nil then
			return nil
		end
		n[i] = value
	end
	local value = Values.cframeFromNumbers(n[1], n[2], n[3], n[4], n[5], n[6], n[7], n[8], n[9], n[10], n[11], n[12])
	if value == nil then
		return nil -- non-finite component: let the handler report it
	end
	return value, after, false
end
Decoders.CoordinateFrame = cframe
Decoders.CFrame = cframe

----------------------------------------------------------------------
-- Structure
----------------------------------------------------------------------

-- "</tag>" strings, memoized for the handful of tag names with a direct decoder;
-- other names come from the file and are not cached.
local CLOSE = {}
for tag in pairs(Decoders) do
	CLOSE[tag] = "</" .. tag .. ">"
end
local function closeTag(tag: string): string
	return CLOSE[tag] or ("</" .. tag .. ">")
end

-- Reads name="value" attributes after a tag name at `position`, then ">" or "/>".
-- Returns attributes, position after the tag, selfClosing; or nil if the tag is not
-- in the plain form (double quotes, no entities, no repeated attribute).
local function readTag(source: string, position: number)
	local attributes = nil
	while true do
		local s, e, name, value = find(source, '^[ \t\r\n]+([%a_:][%w_:%.%-]*)="([^"<&]*)"', position)
		if s == nil then
			break
		end
		if attributes == nil then
			attributes = {}
		elseif attributes[name] ~= nil then
			return nil
		end
		attributes[name] = value
		position = e + 1
	end
	local s, e, slash = find(source, "^[ \t\r\n]*(/?)>", position)
	if s == nil then
		return nil
	end
	return attributes or EMPTY, e + 1, slash == "/"
end

local function lineAt(source: string, from: number, to: number, line: number): number
	local position = from
	while true do
		local newline = find(source, "\n", position, true)
		if newline == nil or newline >= to then
			return line
		end
		line += 1
		position = newline + 1
	end
end

-- Returns the normalized document, or nil when the generic parser must be used.
function Scanner.read(source: string)
	if type(source) ~= "string" then
		return nil
	end
	local pos = 1
	if sub(source, 1, 3) == "\239\187\191" then
		pos = 4
	end
	if find(source, "^<%?xml[ \t\r\n]", pos) then
		local finish = find(source, "?>", pos, true)
		if finish == nil then
			return nil
		end
		pos = finish + 2
		local _, wsEnd = find(source, SKIP_WS, pos)
		pos = wsEnd + 1
	end

	local _, rootEnd = find(source, "^<roblox", pos)
	if rootEnd == nil then
		return nil
	end
	local rootAttributes, afterRoot, rootSelfClosing = readTag(source, rootEnd + 1)
	if rootAttributes == nil then
		return nil
	end

	local roots = {}
	local sharedStrings = nil
	-- line tracking, only needed to number generic-parser slices
	local lineFrom, lineNumber = 1, 1

	local stack, top = {}, 0 -- open items
	local seenProperties = {} -- seenProperties[depth]: that item already had its <Properties>
	local current = nil -- the open item
	pos = afterRoot

	-- Reads one <Properties> body at `p` (just after "<Properties>"). Returns the position after
	-- "</Properties>", or nil to give up.
	local function readProperties(p: number, item)
		local list = item.Properties
		while true do
			local _, wsEnd = find(source, SKIP_WS, p)
			p = wsEnd + 1
			if sub(source, p, p + 12) == "</Properties>" then
				return p + 13
			end
			local s, e, tag, name, slash = find(source, '^<([%a_:][%w_:%.%-]*)[ \t\r\n]+name="([^"<&]*)"[ \t\r\n]*(/?)>', p)
			if s == nil then
				return nil
			end
			local record
			if slash == "/" then
				-- an empty element: only the types whose empty body is valid can skip the generic parser
				local decoder = Decoders[tag]
				if decoder == Decoders.string or decoder == Decoders.ProtectedString or decoder == Decoders.BinaryString then
					record = { Name = name, Type = tag, Value = "", Empty = true }
				end
				if record == nil then
					local slice = sub(source, s, e)
					lineNumber = lineAt(source, lineFrom, s, lineNumber)
					lineFrom = s
					local document = Parser.parse(slice, lineNumber)
					if document == nil then
						return nil
					end
					record = { Name = name, Type = tag, Node = document.children[1], Line = lineNumber }
				end
				p = e + 1
			else
				local close = closeTag(tag)
				local decoder = Decoders[tag]
				local value, after, empty
				if decoder then
					value, after, empty = decoder(source, e + 1, close)
				end
				if after ~= nil then
					record = { Name = name, Type = tag, Value = value }
					if empty then
						record.Empty = true
					end
					p = after
				else
					-- generic parser for just this element
					local _, closeEnd = find(source, close, e + 1, true)
					if closeEnd == nil then
						return nil
					end
					local slice = sub(source, s, closeEnd)
					lineNumber = lineAt(source, lineFrom, s, lineNumber)
					lineFrom = s
					local document = Parser.parse(slice, lineNumber)
					if document == nil or #document.children ~= 1 or document.children[1].tag ~= tag then
						return nil
					end
					record = { Name = name, Type = tag, Node = document.children[1], Line = lineNumber }
					p = closeEnd + 1
				end
			end
			list[#list + 1] = record
		end
	end

	-- Top level and item structure.
	if rootSelfClosing then
		return nil
	end
	while true do
		local _, wsEnd = find(source, SKIP_WS, pos)
		pos = wsEnd + 1
		if find(source, "^<Item[ \t\r\n/>]", pos) then
			local attributes, after, selfClosing = readTag(source, pos + 5)
			if attributes == nil then
				return nil
			end
			local item = {
				Class = attributes.class,
				Referent = attributes.referent,
				Properties = {},
				Children = {},
			}
			if current then
				local siblings = current.Children
				siblings[#siblings + 1] = item
			else
				roots[#roots + 1] = item
			end
			pos = after
			if not selfClosing then
				top += 1
				stack[top] = item
				seenProperties[top] = false
				current = item
			end
		elseif current ~= nil and sub(source, pos, pos + 6) == "</Item>" then
			stack[top] = nil
			seenProperties[top] = nil
			top -= 1
			current = stack[top]
			pos += 7
		elseif current ~= nil and find(source, "^<Properties[ \t\r\n/>]", pos) then
			local _, e, slash = find(source, "^<Properties[ \t\r\n]*(/?)>", pos)
			if e == nil then
				return nil
			end
			pos = e + 1
			if seenProperties[top] then
				return nil -- two <Properties> elements: the generic adapter reads only the first
			end
			seenProperties[top] = true
			if slash ~= "/" then
				pos = readProperties(pos, current)
				if pos == nil then
					return nil
				end
			end
		elseif current == nil and sub(source, pos, pos + 8) == "</roblox>" then
			pos += 9
			break
		elseif current == nil and find(source, "^<SharedStrings[ \t\r\n>]", pos) then
			local _, finish = find(source, "</SharedStrings>", pos, true)
			if finish == nil or sharedStrings ~= nil then
				return nil
			end
			lineNumber = lineAt(source, lineFrom, pos, lineNumber)
			lineFrom = pos
			local document = Parser.parse(sub(source, pos, finish), lineNumber)
			if document == nil or #document.children ~= 1 then
				return nil
			end
			sharedStrings = SharedStrings.parse({ tag = "roblox", attrs = EMPTY, children = { document.children[1] } })
			pos = finish + 1
		elseif current == nil and (find(source, "^<External[ \t\r\n/>]", pos) or find(source, "^<Meta[ \t\r\n/>]", pos)) then
			-- elements the loader ignores; the generic parser only has to confirm they are well formed
			local tag = match(source, "^<(%a+)", pos)
			local _, finish = find(source, ">", pos, true)
			if finish == nil then
				return nil
			end
			local selfClosing = sub(source, finish - 1, finish - 1) == "/"
			if not selfClosing then
				local _, closeEnd = find(source, closeTag(tag), finish + 1, true)
				if closeEnd == nil then
					return nil
				end
				finish = closeEnd
			end
			local document = Parser.parse(sub(source, pos, finish))
			if document == nil then
				return nil
			end
			pos = finish + 1
		else
			return nil
		end
	end

	-- only whitespace may follow the root element
	if find(source, "^[ \t\r\n]*$", pos) == nil then
		return nil
	end
	if current ~= nil then
		return nil
	end

	local version = rootAttributes.version
	local issues = {}
	if version ~= nil and version ~= "4" then
		table.insert(issues, { Severity = "Warning", Message = "unexpected <roblox> version '" .. version .. "' (expected 4); loading may be incomplete" })
	end
	if version == nil then
		table.insert(issues, { Severity = "Warning", Message = "<roblox> element has no version attribute" })
	end
	return {
		Format = "xml",
		Version = version,
		Items = roots,
		SharedStrings = sharedStrings or SharedStrings.parse({ tag = "roblox", attrs = EMPTY, children = {} }),
		Issues = issues,
	}
end

return Scanner
