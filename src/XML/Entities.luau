--!strict
-- XML entity encoding/decoding for the RBXMX subset.

local Entities = {}

local NAMED: {[string]: string} = {
	amp = "&",
	lt = "<",
	gt = ">",
	quot = '"',
	apos = "'",
}

local function codepointToUtf8(cp: number): string?
	if cp < 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
		return nil
	end
	return utf8.char(cp)
end

-- Decodes entities in `text`. Returns the decoded text, or nil plus an error
-- message when an entity is unknown or malformed.
function Entities.decode(text: string): (string?, string?)
	if not string.find(text, "&", 1, true) then
		return text, nil
	end
	-- Walk the input so a decoded '&' (from &amp;) is never re-examined.
	local out: {string} = {}
	local i = 1
	local n = #text
	while i <= n do
		local amp = string.find(text, "&", i, true)
		if not amp then
			table.insert(out, string.sub(text, i))
			break
		end
		if amp > i then
			table.insert(out, string.sub(text, i, amp - 1))
		end
		local semi = string.find(text, ";", amp + 1, true)
		local body = semi and string.sub(text, amp + 1, semi - 1)
		if not body or string.find(body, "[&%s]") then
			return nil, "unescaped '&' in text"
		end
		local replacement = NAMED[body]
		if not replacement then
			local hex = string.match(body, "^#[xX](%x+)$")
			local dec = string.match(body, "^#(%d+)$")
			local cp: number? = nil
			if hex then
				cp = tonumber(hex, 16)
			elseif dec then
				cp = tonumber(dec, 10)
			end
			if cp then
				replacement = codepointToUtf8(cp)
			end
		end
		if not replacement then
			return nil, "invalid or unsupported entity '&" .. body .. ";'"
		end
		table.insert(out, replacement)
		i = (semi :: number) + 1
	end
	return table.concat(out), nil
end

function Entities.encode(text: string): string
	return (string.gsub(text, "[&<>\"']", function(c)
		if c == "&" then return "&amp;"
		elseif c == "<" then return "&lt;"
		elseif c == ">" then return "&gt;"
		elseif c == '"' then return "&quot;"
		else return "&apos;" end
	end))
end

return Entities
