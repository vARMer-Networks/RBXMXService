--!strict
-- Strict Base64 decoder (RFC 4648, standard alphabet). Whitespace is ignored
-- because RBXMX line-wraps large payloads.

local Base64 = {}

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local LOOKUP: {[number]: number} = {}
for i = 1, #ALPHABET do
	LOOKUP[string.byte(ALPHABET, i)] = i - 1
end

function Base64.decode(data: string): (string?, string?)
	local out: {string} = {}
	local buffer, bits = 0, 0
	local padding = 0
	local count = 0
	for i = 1, #data do
		local byte = string.byte(data, i)
		if byte == 32 or byte == 9 or byte == 10 or byte == 13 then
			continue
		end
		if byte == 61 then -- '='
			padding += 1
			continue
		end
		if padding > 0 then
			return nil, "data after Base64 padding"
		end
		local value = LOOKUP[byte]
		if value == nil then
			return nil, string.format("invalid Base64 character %q at offset %d", string.char(byte), i)
		end
		count += 1
		buffer = bit32.bor(bit32.lshift(bit32.band(buffer, 0xFFFF), 6), value)
		bits += 6
		if bits >= 8 then
			bits -= 8
			table.insert(out, string.char(bit32.band(bit32.rshift(buffer, bits), 0xFF)))
		end
	end
	if padding > 2 or count % 4 == 1 then
		return nil, "truncated Base64 data"
	end
	return table.concat(out), nil
end

function Base64.encode(data: string): string
	local out: {string} = {}
	for i = 1, #data, 3 do
		local a, b, c = string.byte(data, i, i + 2)
		local n = bit32.lshift(a, 16) + bit32.lshift(b or 0, 8) + (c or 0)
		local c1 = bit32.band(bit32.rshift(n, 18), 63)
		local c2 = bit32.band(bit32.rshift(n, 12), 63)
		local c3 = bit32.band(bit32.rshift(n, 6), 63)
		local c4 = bit32.band(n, 63)
		table.insert(out, string.sub(ALPHABET, c1 + 1, c1 + 1))
		table.insert(out, string.sub(ALPHABET, c2 + 1, c2 + 1))
		table.insert(out, b and string.sub(ALPHABET, c3 + 1, c3 + 1) or "=")
		table.insert(out, c and string.sub(ALPHABET, c4 + 1, c4 + 1) or "=")
	end
	return table.concat(out)
end

return Base64
