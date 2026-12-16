--!nonstrict
-- Chunk decompression, isolated from the document and instance layers.
--
-- RBXM chunks are LZ4 *block* compressed (no frame) or, in newer files, Zstandard
-- compressed (identified by the frame magic 28 B5 2F FD; see Zstd.luau). Both
-- decoders validate every length, offset and the final size, and cannot write
-- past the declared output size.

local Zstd = require(script.Parent.Zstd)

local Compression = {}

-- An LZ4 stream cannot expand by more than ~255x (each extra length byte adds
-- at most 255 bytes of output). A larger declared ratio is a decompression
-- bomb or corruption and is rejected before any allocation.
local MAX_RATIO = 256
local RATIO_SLACK = 64

function Compression.isZstd(src: buffer, start: number, length: number): boolean
	return length >= 4
		and buffer.readu8(src, start) == 0x28
		and buffer.readu8(src, start + 1) == 0xB5
		and buffer.readu8(src, start + 2) == 0x2F
		and buffer.readu8(src, start + 3) == 0xFD
end

-- Decodes one LZ4 block from src[start, start+length) into a buffer of exactly
-- `expectedSize` bytes. Returns the buffer, or nil + reason.
function Compression.lz4(src: buffer, start: number, length: number, expectedSize: number): (buffer?, string?)
	if expectedSize > length * MAX_RATIO + RATIO_SLACK then
		return nil, string.format("declared size %d is implausible for %d compressed bytes (LZ4 cannot expand that much)", expectedSize, length)
	end
	local out = buffer.create(expectedSize)
	local ip, iend = start, start + length
	local op = 0
	while true do
		if ip >= iend then
			return nil, "compressed data ended before the final literal sequence"
		end
		local token = buffer.readu8(src, ip)
		ip += 1

		local literals = token // 16
		if literals == 15 then
			repeat
				if ip >= iend then
					return nil, "truncated literal length"
				end
				local extra = buffer.readu8(src, ip)
				ip += 1
				literals += extra
				if literals > expectedSize then
					return nil, "literal length exceeds the declared size"
				end
			until extra ~= 255
		end
		if literals > iend - ip then
			return nil, "literal run extends past the end of the compressed data"
		end
		if literals > expectedSize - op then
			return nil, "output exceeds the declared size"
		end
		if literals > 0 then
			buffer.copy(out, op, src, ip, literals)
			ip += literals
			op += literals
		end

		if ip == iend then
			break -- the last sequence holds only literals
		end

		if iend - ip < 2 then
			return nil, "truncated match offset"
		end
		local offset = buffer.readu16(src, ip)
		ip += 2
		if offset == 0 then
			return nil, "invalid match offset 0"
		end
		if offset > op then
			return nil, "match offset points before the start of the output"
		end

		local matchLength = token % 16
		if matchLength == 15 then
			repeat
				if ip >= iend then
					return nil, "truncated match length"
				end
				local extra = buffer.readu8(src, ip)
				ip += 1
				matchLength += extra
				if matchLength > expectedSize then
					return nil, "match length exceeds the declared size"
				end
			until extra ~= 255
		end
		matchLength += 4
		if matchLength > expectedSize - op then
			return nil, "output exceeds the declared size"
		end

		-- Overlapping matches repeat a pattern of `offset` bytes. Copy in
		-- non-overlapping pieces; the available distance doubles each round.
		local from = op - offset
		local remaining = matchLength
		while remaining > 0 do
			local piece = math.min(remaining, op - from)
			buffer.copy(out, op, out, from, piece)
			op += piece
			remaining -= piece
		end
	end
	if op ~= expectedSize then
		return nil, string.format("size mismatch: declared %d bytes but the data expands to %d", expectedSize, op)
	end
	return out, nil
end

-- Returns the decompressed buffer, or nil + reason + category
-- ("UnsupportedCompression" | "Decompression").
-- A Zstandard frame cannot expand by more than ~32,768x (a 4-byte RLE block
-- repeats one byte 128 KiB). A larger declared size is a bomb or corruption.
local ZSTD_MAX_RATIO = 32768 + 64

function Compression.zstd(src: buffer, start: number, length: number, expectedSize: number): (buffer?, string?)
	if expectedSize > length * ZSTD_MAX_RATIO + 1024 then
		return nil, string.format("declared size %d is implausible for %d compressed bytes (Zstandard cannot expand that much)", expectedSize, length)
	end
	return Zstd.decode(src, start, length, expectedSize)
end

function Compression.decompress(src: buffer, start: number, length: number, expectedSize: number): (buffer?, string?, string?)
	if Compression.isZstd(src, start, length) then
		local out, err = Compression.zstd(src, start, length, expectedSize)
		if not out then
			return nil, err, "Decompression"
		end
		return out, nil, nil
	end
	local out, err = Compression.lz4(src, start, length, expectedSize)
	if not out then
		return nil, err, "Decompression"
	end
	return out, nil, nil
end

return Compression
