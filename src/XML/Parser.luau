--!strict
-- Small, strict XML parser covering the subset RBXMX uses: elements,
-- attributes (single/double quoted), character data, CDATA, comments,
-- processing instructions and a skipped DOCTYPE. Text is never trimmed.
--!strict
--parser for stuff

local Entities = require(script.Parent.Entities)
local Node = require(script.Parent.Node)

export type Node = Node.Node

local Parser = {}

-- Reads an XML name: [A-Za-z_:][A-Za-z0-9_:.-]*, never past `limit`.
-- Returns the name and the first position after it. One pattern match instead
-- of a function call per byte.
local function readName(
	source: string,
	position: number,
	limit: number
): (string?, number)
	if position >= limit then
		return nil, position
	end

	local _, last = string.find(source, "^[A-Za-z_:][A-Za-z0-9_:%.%-]*", position)

	if not last then
		return nil, position
	end

	if last >= limit then
		last = limit - 1
	end

	return string.sub(source, position, last), last + 1
end

-- First position at or after `position` (and before `limit`) that is not XML
-- whitespace; `position` itself when it is already at or past `limit`.
local function skipWhitespace(source: string, position: number, limit: number): number
	if position >= limit then
		return position
	end

	local _, last = string.find(source, "^[ \t\r\n]*", position)
	local nextPosition = (last :: number) + 1

	if nextPosition > limit then
		return limit
	end

	return nextPosition
end

local function fail(line: number, message: string): (nil, string)
	return nil, string.format("XML error at line %d: %s", line, message)
end

-- Counts newlines only inside a specific range.
-- Used for attribute errors, not for normal parser progression.
local function lineAtRange(
	source: string,
	first: number,
	position: number,
	baseLine: number
): number
	local line = baseLine
	local cursor = first

	while true do
		local nl = string.find(source, "\n", cursor, true)

		if not nl or nl >= position then
			break
		end

		line += 1
		cursor = nl + 1
	end

	return line
end

local function parseAttributes(
	source: string,
	position: number,
	finish: number,
	tagStart: number,
	tagLine: number
): ({[string]: string}?, string?)
	local attrs: {[string]: string}? = nil -- created by the first attribute
	local i = position

	local function attributeError(at: number, message: string): (nil, string)
		return nil, string.format(
			"XML error at line %d: %s",
			lineAtRange(source, tagStart, at, tagLine),
			message
		)
	end

	while true do
		-- Skip whitespace.
		i = skipWhitespace(source, i, finish)

		if i >= finish then
			break
		end

		-- Attribute name.
		local name, nameEnd = readName(source, i, finish)

		if not name then
			return attributeError(i, "invalid attribute name")
		end

		i = nameEnd

		-- Whitespace before '='.
		i = skipWhitespace(source, i, finish)

		if i >= finish or string.byte(source, i) ~= 61 then
			return attributeError(
				i,
				string.format("attribute '%s' has no value", name)
			)
		end

		i += 1

		-- Whitespace after '='.
		i = skipWhitespace(source, i, finish)

		local quoteByte = string.byte(source, i)

		if quoteByte ~= 34 and quoteByte ~= 39 then
			return attributeError(
				i,
				string.format(
					"attribute '%s' value must be quoted",
					name
				)
			)
		end

		local quote = if quoteByte == 34 then '"' else "'"
		local close = string.find(source, quote, i + 1, true)

		if not close or close >= finish then
			return attributeError(
				i,
				string.format(
					"unterminated value for attribute '%s'",
					name
				)
			)
		end

		-- XML does not permit literal '<' inside attribute values.
		local lessThan = string.find(source, "<", i + 1, true)

		if lessThan and lessThan < close then
			return attributeError(
				i,
				string.format(
					"'<' is not allowed in attribute '%s'",
					name
				)
			)
		end

		local raw = string.sub(source, i + 1, close - 1)
		local value, err = Entities.decode(raw)

		if not value then
			return attributeError(
				i,
				string.format(
					"attribute '%s': %s",
					name,
					err or "bad entity"
				)
			)
		end

		if attrs ~= nil and attrs[name] ~= nil then
			return attributeError(
				i,
				string.format("duplicate attribute '%s'", name)
			)
		end

		if attrs == nil then
			attrs = {}
		end
		attrs[name] = value
		i = close + 1
	end

	return attrs or Node.EMPTY_ATTRS, nil
end

-- Finds the end of a start tag while respecting quoted values.
local function findTagEnd(source: string, position: number): number?
	local i = position
	local n = #source
	local quote: number? = nil

	while i <= n do
		local byte = string.byte(source, i)

		if quote then
			if byte == quote then
				quote = nil
			end
		elseif byte == 34 or byte == 39 then
			quote = byte
		elseif byte == 62 then
			return i
		end

		i += 1
	end

	return nil
end

-- Finds the end of a DOCTYPE, respecting quotes and internal subsets.
local function findDoctypeEnd(source: string, position: number): number?
	local i = position
	local n = #source
	local quote: number? = nil
	local bracketDepth = 0

	while i <= n do
		local byte = string.byte(source, i)

		if quote then
			if byte == quote then
				quote = nil
			end
		elseif byte == 34 or byte == 39 then
			quote = byte
		elseif byte == 60 and string.sub(source, i, i + 3) == "<!--" then
			-- Comments inside an internal subset.
			local close = string.find(source, "-->", i + 4, true)

			if not close then
				return nil
			end

			i = close + 3
			continue
		elseif byte == 91 then
			bracketDepth += 1
		elseif byte == 93 and bracketDepth > 0 then
			bracketDepth -= 1
		elseif byte == 62 and bracketDepth == 0 then
			return i
		end

		i += 1
	end

	return nil
end

local function stripInsignificantWhitespace(node: Node)
	local children = node.children
	local hasElement, hasBlank = false, false

	for _, child in ipairs(children) do
		if child.tag ~= nil then
			hasElement = true
		elseif not child.cdata and not string.find(child.text or "", "%S") then
			hasBlank = true
		end
	end

	-- Whitespace between elements is formatting; nothing to rebuild without it.
	if not (hasElement and hasBlank) then
		return
	end

	local kept: {Node} = {}

	for _, child in ipairs(children) do
		if child.tag ~= nil
			or child.cdata
			or string.find(child.text or "", "%S")
		then
			table.insert(kept, child)
		end
	end

	node.children = kept
end

function Parser.parse(source: string, firstLine: number?): (Node?, string?)
	if type(source) ~= "string" then
		return nil, "XML error: input must be a string"
	end

	-- UTF-8 BOM.
	if string.sub(source, 1, 3) == "\239\187\191" then
		source = string.sub(source, 4)
	end

	local document = Node.element("#document", nil, 1)
	local stack: {Node} = { document }
	local elementSeen: {boolean} = {} -- elementSeen[depth]: that open element already has an element child

	local i = 1
	local n = #source
	local line = firstLine or 1

	-- Advances the parser and updates line numbers incrementally.
	-- Every consumed source range is scanned at most once here.
	local function advance(to: number)
		local cursor = i

		while true do
			local nl = string.find(source, "\n", cursor, true)

			if not nl or nl >= to then
				break
			end

			line += 1
			cursor = nl + 1
		end

		i = to
	end

	while i <= n do
		local top = stack[#stack]
		local lt = string.find(source, "<", i, true)

		if lt ~= i then
			-- Character data up to the next tag.
			local stop = (lt or (n + 1)) - 1
			local raw = string.sub(source, i, stop)

			if #stack == 1 then
				if not string.match(raw, "^%s*$") then
					return fail(line, "text outside of the root element")
				end
			elseif elementSeen[#stack] and not string.find(raw, "%S") then
				-- Whitespace after an element child is formatting: it would be
				-- removed when the parent closes, so never create it.
			else
				local text, err = Entities.decode(raw)

				if not text then
					return fail(line, err or "bad entity")
				end

				table.insert(top.children, Node.text(text, line))
			end

			advance(stop + 1)
			continue
		end

		local b2 = string.byte(source, i + 1)
		local b3 = string.byte(source, i + 2)

		-- Comments.
		if string.sub(source, i, i + 3) == "<!--" then
			local close = string.find(source, "-->", i + 4, true)

			if not close then
				return fail(line, "unterminated comment")
			end

			advance(close + 3)

		-- CDATA.
		elseif string.sub(source, i, i + 8) == "<![CDATA[" then
			if #stack == 1 then
				return fail(line, "CDATA outside of the root element")
			end

			local close = string.find(source, "]]>", i + 9, true)

			if not close then
				return fail(line, "unterminated CDATA section")
			end

			local textNode = Node.text(
				string.sub(source, i + 9, close - 1),
				line
			)

			textNode.cdata = true
			table.insert(top.children, textNode)

			advance(close + 3)

		-- Processing instructions.
		elseif b2 == 63 then
			local close = string.find(source, "?>", i + 2, true)

			if not close then
				return fail(line, "unterminated processing instruction")
			end

			advance(close + 2)

		-- DOCTYPE.
		elseif string.sub(source, i, i + 8) == "<!DOCTYPE" then
			local close = findDoctypeEnd(source, i + 9)

			if not close then
				return fail(line, "unterminated DOCTYPE")
			end

			advance(close + 1)

		-- Closing element.
		elseif b2 == 47 then
			local name, nameEnd = readName(source, i + 2, n + 1)

			if not name then
				return fail(line, "malformed closing tag")
			end

			local cursor = nameEnd

			cursor = skipWhitespace(source, cursor, n + 1)

			local closeEnd = cursor

			if string.byte(source, closeEnd) ~= 62 then
				return fail(
					line,
					"malformed closing tag '</" .. name .. "'"
				)
			end

			if #stack == 1 then
				return fail(
					line,
					"unexpected closing tag '</" .. name .. ">' with no open element"
				)
			end

			if top.tag ~= name then
				return fail(
					line,
					string.format(
						"mismatched closing tag: expected '</%s>' (opened at line %d) but found '</%s>'",
						top.tag :: string,
						top.line or 0,
						name
					)
				)
			end

			stripInsignificantWhitespace(top)

			-- O(1) stack pop.
			elementSeen[#stack] = nil
			stack[#stack] = nil

			advance(closeEnd + 1)

		-- Opening element.
		else
			local name, nameEnd = readName(source, i + 1, n + 1)

			if not name then
				return fail(line, "invalid tag name")
			end

			local tagEnd = findTagEnd(source, nameEnd)

			if not tagEnd then
				return fail(
					line,
					"unterminated tag '<" .. name .. "'"
				)
			end

			local selfClosing = string.byte(source, tagEnd - 1) == 47
			local attrEnd = if selfClosing then tagEnd - 1 else tagEnd

			local attrs, err = parseAttributes(
				source,
				nameEnd,
				attrEnd,
				i,
				line
			)

			if not attrs then
				return nil, err
			end

			if #stack == 1 and #document.children > 0 then
				return fail(line, "multiple root elements")
			end

			local element = Node.element(name, attrs, line)
			table.insert(top.children, element)
			elementSeen[#stack] = true

			if not selfClosing then
				table.insert(stack, element)
			end

			advance(tagEnd + 1)
		end
	end

	-- Check for unclosed elements.
	if #stack > 1 then
		local open = stack[#stack]

		return nil, string.format(
			"XML error: element '<%s>' opened at line %d was never closed",
			open.tag :: string,
			open.line or 0
		)
	end

	if #document.children == 0 then
		return nil, "XML error: document is empty"
	end

	return document, nil
end

return Parser
