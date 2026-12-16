--!nonstrict
-- Zstandard (RFC 8878) decoder for RBXM chunk payloads, in plain Luau.
--
-- Scope: everything a Zstandard *encoder without a dictionary* produces:
-- multiple frames, skippable frames, raw / RLE / compressed blocks, raw / RLE /
-- Huffman (1 and 4 stream, with table reuse) literals, and FSE-coded sequences
-- (predefined, RLE, compressed and repeated tables, repeat offsets).
-- Not supported: dictionaries (rejected), and the optional content checksum is
-- skipped rather than verified.
--
-- Written for untrusted input: every length, offset and table is validated, the
-- output can never exceed the size the caller declared, and all failures are
-- returned as (nil, message) instead of being raised.

local Zstd = {}

local FRAME_MAGIC = 0xFD2FB528
local SKIPPABLE_MASK, SKIPPABLE_MAGIC = 0xFFFFFFF0, 0x184D2A50
local BLOCK_MAX = 131072

local ZstdError = {}
ZstdError.__index = ZstdError

local function fail(message: string)
	error(setmetatable({ message = message }, ZstdError), 0)
end

----------------------------------------------------------------------
-- Constant tables (RFC 8878 section 3.1.1.3 and appendix A)
----------------------------------------------------------------------

local LL_BASE = {
	[0] = 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512,
	1024, 2048, 4096, 8192, 16384, 32768, 65536,
}
local LL_BITS = {
	[0] = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
}
local ML_BASE = {
	[0] = 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
	35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051, 4099, 8195, 16387, 32771, 65539,
}
local ML_BITS = {
	[0] = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
}

-- Predefined normalized distributions ("default" tables), RFC 8878 section 3.1.1.3.2.2.
-- Each must sum to its table size (counting -1 as 1); buildFse enforces that.
local LL_DEFAULT = {
	[0] = 4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
	2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
	-1, -1, -1, -1,
}
local ML_DEFAULT = {
	[0] = 1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
	-1, -1, -1, -1, -1,
}
local OF_DEFAULT = { [0] = 1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1 }

local LL_MAX_SYMBOL, ML_MAX_SYMBOL, OF_MAX_SYMBOL = 35, 52, 31
local LL_MAX_LOG, ML_MAX_LOG, OF_MAX_LOG = 9, 9, 8

local function highBit(x: number): number
	return 31 - bit32.countlz(x)
end

----------------------------------------------------------------------
-- FSE tables
----------------------------------------------------------------------

-- Builds a decoding table from normalized counts (count -1 = "less than one").
-- Returns { Log, Symbol = {state+1}, NbBits = {state+1}, Base = {state+1} }.
local function buildFse(counts, maxSymbol: number, log: number)
	local size = bit32.lshift(1, log)
	local symbols = table.create(size, 0)
	local nextState = {}
	local high = size - 1
	for s = 0, maxSymbol do
		local c = counts[s] or 0
		if c == -1 then
			symbols[high + 1] = s
			high -= 1
			nextState[s] = 1
		else
			nextState[s] = c
		end
	end
	local step = bit32.rshift(size, 1) + bit32.rshift(size, 3) + 3
	local mask = size - 1
	local pos = 0
	for s = 0, maxSymbol do
		local c = counts[s] or 0
		for _ = 1, c do
			symbols[pos + 1] = s
			pos = bit32.band(pos + step, mask)
			while pos > high do
				pos = bit32.band(pos + step, mask)
			end
		end
	end
	if pos ~= 0 then
		fail("invalid FSE distribution (symbols do not fill the table)")
	end
	local nbBits, base = table.create(size, 0), table.create(size, 0)
	for i = 0, size - 1 do
		local s = symbols[i + 1]
		local x = nextState[s]
		nextState[s] = x + 1
		local nb = log - highBit(x)
		nbBits[i + 1] = nb
		base[i + 1] = bit32.lshift(x, nb) - size
	end
	return { Log = log, Symbol = symbols, NbBits = nbBits, Base = base }
end

local function rleTable(symbol: number)
	return { Log = 0, Symbol = { symbol }, NbBits = { 0 }, Base = { 0 } }
end

local predefined = {}
local function predefinedTable(kind: string)
	local cached = predefined[kind]
	if cached then
		return cached
	end
	local built
	if kind == "LL" then
		built = buildFse(LL_DEFAULT, LL_MAX_SYMBOL, 6)
	elseif kind == "ML" then
		built = buildFse(ML_DEFAULT, ML_MAX_SYMBOL, 6)
	else
		built = buildFse(OF_DEFAULT, 28, 5)
	end
	predefined[kind] = built
	return built
end

-- Reads an FSE table description (a forward little-endian bit stream) at src[ip, limit).
-- Returns the normalized counts, the accuracy log and the position after the description.
local function readDistribution(src: buffer, ip: number, limit: number, maxSymbol: number, maxLog: number)
	local bitPos = 0 -- bits consumed from ip
	local function readBits(n: number): number
		local byte = ip + bit32.rshift(bitPos, 3)
		local shift = bitPos % 8
		if byte >= limit then
			fail("truncated FSE table description")
		end
		local value = 0
		local got = 0
		-- gather up to 4 bytes (n <= 16 here, shift <= 7)
		for k = 0, 3 do
			if byte + k < limit then
				value += buffer.readu8(src, byte + k) * 2 ^ (8 * k)
			end
			got += 8
			if got >= n + shift then
				break
			end
		end
		bitPos += n
		return bit32.band(bit32.rshift(value, shift), bit32.lshift(1, n) - 1)
	end

	local log = readBits(4) + 5
	if log > maxLog then
		fail("FSE accuracy log too large")
	end
	local counts = {}
	local remaining = bit32.lshift(1, log) + 1
	local threshold = bit32.lshift(1, log)
	local nbBits = log + 1
	local symbol = 0
	local previousWasZero = false
	while remaining > 1 and symbol <= maxSymbol do
		if previousWasZero then
			local repeatCount
			repeat
				repeatCount = readBits(2)
				for _ = 1, repeatCount do
					if symbol > maxSymbol then
						fail("FSE table description has too many symbols")
					end
					counts[symbol] = 0
					symbol += 1
				end
			until repeatCount ~= 3
			previousWasZero = false
			if symbol > maxSymbol then
				break
			end
		end
		local max = (2 * threshold - 1) - remaining
		local lowBits = readBits(nbBits - 1)
		local count
		if lowBits < max then
			count = lowBits
		else
			-- one more bit: the value is nbBits wide
			local high = readBits(1)
			count = lowBits + high * bit32.lshift(1, nbBits - 1)
			if count >= threshold then
				count -= max
			end
		end
		count -= 1
		remaining -= (count < 0) and -count or count
		counts[symbol] = count
		symbol += 1
		previousWasZero = count == 0
		while remaining < threshold do
			nbBits -= 1
			threshold = bit32.rshift(threshold, 1)
		end
	end
	if remaining ~= 1 then
		fail("FSE table description is inconsistent")
	end
	return counts, log, ip + bit32.rshift(bitPos + 7, 3), symbol - 1
end

----------------------------------------------------------------------
-- Backward bit streams
----------------------------------------------------------------------

-- A stream stored src[first, last]; bits are consumed from the end. `Pos` is the
-- number of unread bits (below the final marker bit). Reading past the start
-- yields zero bits and leaves Pos negative, which callers treat as an overrun.
local function openBackward(src: buffer, first: number, last: number)
	if last < first then
		fail("empty bit stream")
	end
	local lastByte = buffer.readu8(src, last)
	if lastByte == 0 then
		fail("bit stream is missing its end marker")
	end
	return { Src = src, Len = buffer.len(src), First = first, Pos = (last - first) * 8 + highBit(lastByte) }
end

-- Reads the next n bits (n <= 32); the first bit read is the most significant.
local function readBackward(stream, n: number): number
	if n == 0 then
		return 0
	end
	if n > 24 then
		local high = readBackward(stream, n - 16)
		return high * 65536 + readBackward(stream, 16)
	end
	local src, len, first = stream.Src, stream.Len, stream.First
	local newPos = stream.Pos - n
	stream.Pos = newPos
	local value = 0
	if newPos >= 0 then
		local byte = first + bit32.rshift(newPos, 3)
		if byte + 4 <= len then
			value = buffer.readu32(src, byte)
		else
			for k = 0, 3 do
				if byte + k < len then
					value += buffer.readu8(src, byte + k) * 2 ^ (8 * k)
				end
			end
		end
		return bit32.band(bit32.rshift(value, newPos % 8), bit32.lshift(1, n) - 1)
	end
	local valid = n + newPos -- bits that still exist; the rest read as zero
	if valid > 0 then
		for k = 0, 3 do
			if k * 8 < valid and first + k < len then
				value += buffer.readu8(src, first + k) * 2 ^ (8 * k)
			end
		end
		return bit32.lshift(bit32.band(value, bit32.lshift(1, valid) - 1), -newPos)
	end
	return 0
end

----------------------------------------------------------------------
-- Huffman literals
----------------------------------------------------------------------

-- Returns { MaxBits, Symbol = {index+1}, Bits = {index+1} } (table indexed by the next maxBits bits).
local function buildHuffman(weights: {number}, count: number)
	-- `weights[0..count-1]` are explicit; the last symbol's weight is implied.
	local total = 0
	for s = 0, count - 1 do
		local w = weights[s]
		if w > 11 then
			fail("Huffman weight out of range")
		end
		if w > 0 then
			total += bit32.lshift(1, w - 1)
		end
	end
	if total == 0 then
		fail("Huffman tree has no symbols")
	end
	local maxBits = highBit(total) + 1
	if maxBits > 11 then
		fail("Huffman code too long")
	end
	local left = bit32.lshift(1, maxBits) - total
	if left == 0 or bit32.band(left, left - 1) ~= 0 then
		fail("Huffman weights do not complete a prefix code")
	end
	local lastWeight = highBit(left) + 1
	weights[count] = lastWeight
	count += 1
	if count > 256 then
		fail("too many Huffman symbols")
	end

	local rankCount = {}
	for w = 1, maxBits do
		rankCount[w] = 0
	end
	for s = 0, count - 1 do
		local w = weights[s]
		if w > 0 then
			rankCount[w] += 1
		end
	end
	local rankStart = {}
	local nextStart = 0
	for w = 1, maxBits do
		rankStart[w] = nextStart
		nextStart += rankCount[w] * bit32.lshift(1, w - 1)
	end
	local size = bit32.lshift(1, maxBits)
	local symbolOf, bitsOf = table.create(size, 0), table.create(size, 0)
	for s = 0, count - 1 do
		local w = weights[s]
		if w > 0 then
			local length = bit32.lshift(1, w - 1)
			local start = rankStart[w]
			local nb = maxBits + 1 - w
			for i = start + 1, start + length do
				symbolOf[i] = s
				bitsOf[i] = nb
			end
			rankStart[w] = start + length
		end
	end
	return { MaxBits = maxBits, Symbol = symbolOf, Bits = bitsOf }
end

-- Decodes `n` symbols of one Huffman stream src[first, last] into dst at dstOffset.
local function decodeHuffmanStream(src: buffer, first: number, last: number, huff, dst: buffer, dstOffset: number, n: number)
	local stream = openBackward(src, first, last)
	local pos = stream.Pos
	local maxBits = huff.MaxBits
	local symbolOf, bitsOf = huff.Symbol, huff.Bits
	local srcLen = buffer.len(src)
	local mask = bit32.lshift(1, maxBits) - 1
	for i = 0, n - 1 do
		-- peek maxBits bits ending at `pos` (missing low bits read as zero)
		local start = pos - maxBits
		local value
		if start >= 0 then
			local byte = first + bit32.rshift(start, 3)
			local shift = start % 8
			local word
			if byte + 4 <= srcLen then
				word = buffer.readu32(src, byte)
			else
				word = 0
				for k = 0, 3 do
					if byte + k < srcLen then
						word += buffer.readu8(src, byte + k) * 2 ^ (8 * k)
					end
				end
			end
			value = bit32.band(bit32.rshift(word, shift), mask)
		else
			local have = pos
			if have > 0 then
				local word = 0
				for k = 0, 3 do
					if k * 8 < have and first + k < srcLen then
						word += buffer.readu8(src, first + k) * 2 ^ (8 * k)
					end
				end
				value = bit32.band(bit32.lshift(bit32.band(word, bit32.lshift(1, have) - 1), -start), mask)
			else
				value = 0
			end
		end
		local nb = bitsOf[value + 1]
		buffer.writeu8(dst, dstOffset + i, symbolOf[value + 1])
		pos -= nb
	end
	if pos ~= 0 then
		fail("Huffman stream was not consumed exactly")
	end
end

----------------------------------------------------------------------
-- Frame decoding
----------------------------------------------------------------------

local function decode(src: buffer, start: number, length: number, expectedSize: number): buffer
	local iend = start + length
	local srcLen = buffer.len(src)
	-- A frame that announces more content than the caller expects is rejected
	-- before anything is allocated.
	if length >= 6 and buffer.readu32(src, start) == FRAME_MAGIC then
		local d = buffer.readu8(src, start + 4)
		local single = bit32.band(d, 0x20) ~= 0
		local flag = bit32.rshift(d, 6)
		local at = start + 5 + (single and 0 or 1) + ({ [0] = 0, 1, 2, 4 })[bit32.band(d, 3)]
		local announced = nil
		if (flag == 0 and single) and at < iend then
			announced = buffer.readu8(src, at)
		elseif flag == 1 and at + 2 <= iend then
			announced = buffer.readu16(src, at) + 256
		elseif flag == 2 and at + 4 <= iend then
			announced = buffer.readu32(src, at)
		elseif flag == 3 and at + 8 <= iend then
			announced = buffer.readu32(src, at) + buffer.readu32(src, at + 4) * 4294967296
		end
		if announced ~= nil and announced > expectedSize then
			fail(string.format("frame announces %d bytes of content, more than the %d expected", announced, expectedSize))
		end
	end
	local out = buffer.create(expectedSize)
	local op = 0
	local literals = buffer.create(BLOCK_MAX + 64)
	local ip = start

	while ip < iend do
		if iend - ip < 4 then
			fail("truncated frame")
		end
		local magic = buffer.readu32(src, ip)
		if bit32.band(magic, SKIPPABLE_MASK) == SKIPPABLE_MAGIC then
			if iend - ip < 8 then
				fail("truncated skippable frame")
			end
			local skip = buffer.readu32(src, ip + 4)
			if skip > iend - ip - 8 then
				fail("skippable frame extends past the data")
			end
			ip += 8 + skip
			continue
		end
		if magic ~= FRAME_MAGIC then
			fail("not a Zstandard frame (bad magic number)")
		end
		ip += 4

		-- frame header
		if ip >= iend then
			fail("truncated frame header")
		end
		local descriptor = buffer.readu8(src, ip)
		ip += 1
		local sizeFlag = bit32.rshift(descriptor, 6)
		local singleSegment = bit32.band(descriptor, 0x20) ~= 0
		if bit32.band(descriptor, 0x08) ~= 0 then
			fail("reserved frame header bit is set")
		end
		local hasChecksum = bit32.band(descriptor, 0x04) ~= 0
		local dictionaryFlag = bit32.band(descriptor, 3)
		local headerExtra = (singleSegment and 0 or 1) + ({ [0] = 0, 1, 2, 4 })[dictionaryFlag]
			+ (sizeFlag == 0 and (singleSegment and 1 or 0) or ({ 2, 4, 8 })[sizeFlag])
		if iend - ip < headerExtra then
			fail("truncated frame header")
		end
		local windowSize = 0
		if not singleSegment then
			local wd = buffer.readu8(src, ip)
			ip += 1
			local exponent, mantissa = bit32.rshift(wd, 3), bit32.band(wd, 7)
			local base = 2 ^ (10 + exponent)
			windowSize = base + (base / 8) * mantissa
		end
		if dictionaryFlag ~= 0 then
			local width = ({ 1, 2, 4 })[dictionaryFlag]
			local id = 0
			for k = 0, width - 1 do
				id += buffer.readu8(src, ip + k) * 2 ^ (8 * k)
			end
			ip += width
			if id ~= 0 then
				fail("the frame needs a dictionary, which is not supported")
			end
		end
		local contentSize = nil
		if sizeFlag == 0 then
			if singleSegment then
				contentSize = buffer.readu8(src, ip)
				ip += 1
			end
		elseif sizeFlag == 1 then
			contentSize = buffer.readu16(src, ip) + 256
			ip += 2
		elseif sizeFlag == 2 then
			contentSize = buffer.readu32(src, ip)
			ip += 4
		else
			contentSize = buffer.readu32(src, ip) + buffer.readu32(src, ip + 4) * 4294967296
			ip += 8
		end
		if singleSegment then
			windowSize = contentSize or 0
		end
		local frameStart = op

		-- per-frame state
		local huffman = nil
		local llTable, ofTable, mlTable = nil, nil, nil
		local rep1, rep2, rep3 = 1, 4, 8

		-- blocks
		local lastBlock = false
		while not lastBlock do
			if iend - ip < 3 then
				fail("truncated block header")
			end
			local header = buffer.readu8(src, ip) + buffer.readu8(src, ip + 1) * 256 + buffer.readu8(src, ip + 2) * 65536
			ip += 3
			lastBlock = bit32.band(header, 1) == 1
			local blockType = bit32.band(bit32.rshift(header, 1), 3)
			local blockSize = bit32.rshift(header, 3)
			if blockType == 3 then
				fail("reserved block type")
			end
			if blockSize > BLOCK_MAX then
				fail("block is larger than 128 KiB")
			end

			if blockType == 0 then -- raw
				if blockSize > iend - ip then
					fail("raw block extends past the data")
				end
				if blockSize > expectedSize - op then
					fail("output exceeds the declared size")
				end
				buffer.copy(out, op, src, ip, blockSize)
				ip += blockSize
				op += blockSize
			elseif blockType == 1 then -- RLE
				if ip >= iend then
					fail("truncated RLE block")
				end
				if blockSize > expectedSize - op then
					fail("output exceeds the declared size")
				end
				buffer.fill(out, op, buffer.readu8(src, ip), blockSize)
				ip += 1
				op += blockSize
			else -- compressed
				if blockSize > iend - ip then
					fail("compressed block extends past the data")
				end
				local blockEnd = ip + blockSize
				local p = ip

				------------------------------------------------ literals
				if p >= blockEnd then
					fail("empty compressed block")
				end
				local b0 = buffer.readu8(src, p)
				local literalsType = bit32.band(b0, 3)
				local sizeFormat = bit32.band(bit32.rshift(b0, 2), 3)
				local literalCount, literalHeader
				local litLen = 0 -- bytes in `literals`
				if literalsType <= 1 then
					local regenerated
					if sizeFormat == 0 or sizeFormat == 2 then
						regenerated = bit32.rshift(b0, 3)
						literalHeader = 1
					elseif sizeFormat == 1 then
						if blockEnd - p < 2 then fail("truncated literals header") end
						regenerated = bit32.rshift(b0, 4) + buffer.readu8(src, p + 1) * 16
						literalHeader = 2
					else
						if blockEnd - p < 3 then fail("truncated literals header") end
						regenerated = bit32.rshift(b0, 4) + buffer.readu8(src, p + 1) * 16 + buffer.readu8(src, p + 2) * 4096
						literalHeader = 3
					end
					if regenerated > BLOCK_MAX then
						fail("literals exceed the block size limit")
					end
					p += literalHeader
					if literalsType == 0 then
						if regenerated > blockEnd - p then
							fail("raw literals extend past the block")
						end
						buffer.copy(literals, 0, src, p, regenerated)
						p += regenerated
					else
						if p >= blockEnd then
							fail("truncated RLE literals")
						end
						buffer.fill(literals, 0, buffer.readu8(src, p), regenerated)
						p += 1
					end
					litLen = regenerated
				else
					local headerBytes = (sizeFormat == 0 or sizeFormat == 1) and 3 or (sizeFormat == 2 and 4 or 5)
					if blockEnd - p < headerBytes then
						fail("truncated literals header")
					end
					local h = 0
					for k = 0, headerBytes - 1 do
						h += buffer.readu8(src, p + k) * 2 ^ (8 * k)
					end
					local bits = (sizeFormat <= 1) and 10 or (sizeFormat == 2 and 14 or 18)
					-- (the header can be 40 bits wide, more than bit32 can hold: use arithmetic)
					local range = 2 ^ bits
					local regenerated = (h // 16) % range
					local compressed = (h // (16 * range)) % range
					local streams = (sizeFormat == 0) and 1 or 4
					if regenerated > BLOCK_MAX then
						fail("literals exceed the block size limit")
					end
					p += headerBytes
					if compressed > blockEnd - p then
						fail("compressed literals extend past the block")
					end
					local literalsEnd = p + compressed
					if literalsType == 2 then
						-- Huffman tree description
						local tb = buffer.readu8(src, p)
						p += 1
						local weights = {}
						local weightCount
						if tb >= 128 then
							weightCount = tb - 127
							local bytes = bit32.rshift(weightCount + 1, 1)
							if bytes > literalsEnd - p then
								fail("truncated Huffman weights")
							end
							for i = 0, weightCount - 1 do
								local byte = buffer.readu8(src, p + bit32.rshift(i, 1))
								weights[i] = (i % 2 == 0) and bit32.rshift(byte, 4) or bit32.band(byte, 15)
							end
							p += bytes
						else
							if tb > literalsEnd - p or tb == 0 then
								fail("invalid Huffman weight table size")
							end
							local counts, log, afterTable, maxSymbol = readDistribution(src, p, p + tb, 12, 6)
							local fse = buildFse(counts, maxSymbol, log)
							local stream = openBackward(src, afterTable, p + tb - 1)
							local state1 = readBackward(stream, fse.Log)
							local state2 = readBackward(stream, fse.Log)
							local produced = 0
							while true do
								if produced >= 255 then
									fail("too many Huffman weights")
								end
								weights[produced] = fse.Symbol[state1 + 1]
								produced += 1
								state1 = fse.Base[state1 + 1] + readBackward(stream, fse.NbBits[state1 + 1])
								if stream.Pos < 0 then
									weights[produced] = fse.Symbol[state2 + 1]
									produced += 1
									break
								end
								if produced >= 255 then
									fail("too many Huffman weights")
								end
								weights[produced] = fse.Symbol[state2 + 1]
								produced += 1
								state2 = fse.Base[state2 + 1] + readBackward(stream, fse.NbBits[state2 + 1])
								if stream.Pos < 0 then
									weights[produced] = fse.Symbol[state1 + 1]
									produced += 1
									break
								end
							end
							weightCount = produced
							p += tb
						end
						huffman = buildHuffman(weights, weightCount)
					elseif huffman == nil then
						fail("treeless literals without a previous Huffman table")
					end

					if streams == 1 then
						decodeHuffmanStream(src, p, literalsEnd - 1, huffman, literals, 0, regenerated)
					else
						if literalsEnd - p < 6 then
							fail("truncated Huffman jump table")
						end
						local s1 = buffer.readu16(src, p)
						local s2 = buffer.readu16(src, p + 2)
						local s3 = buffer.readu16(src, p + 4)
						local base = p + 6
						local s4 = literalsEnd - base - s1 - s2 - s3
						if s4 < 1 or s1 < 1 or s2 < 1 or s3 < 1 then
							fail("invalid Huffman stream sizes")
						end
						local segment = bit32.rshift(regenerated + 3, 2)
						local last = regenerated - 3 * segment
						if last < 0 then
							fail("invalid Huffman literal size")
						end
						decodeHuffmanStream(src, base, base + s1 - 1, huffman, literals, 0, segment)
						decodeHuffmanStream(src, base + s1, base + s1 + s2 - 1, huffman, literals, segment, segment)
						decodeHuffmanStream(src, base + s1 + s2, base + s1 + s2 + s3 - 1, huffman, literals, 2 * segment, segment)
						decodeHuffmanStream(src, base + s1 + s2 + s3, literalsEnd - 1, huffman, literals, 3 * segment, last)
					end
					litLen = regenerated
					p = literalsEnd
				end

				------------------------------------------------ sequences
				if p >= blockEnd then
					fail("block has no sequences section")
				end
				local seqCount = buffer.readu8(src, p)
				p += 1
				if seqCount >= 128 then
					if seqCount < 255 then
						if p >= blockEnd then fail("truncated sequence count") end
						seqCount = bit32.lshift(seqCount - 128, 8) + buffer.readu8(src, p)
						p += 1
					else
						if blockEnd - p < 2 then fail("truncated sequence count") end
						seqCount = buffer.readu8(src, p) + buffer.readu8(src, p + 1) * 256 + 0x7F00
						p += 2
					end
				end

				local litPos = 0
				if seqCount == 0 then
					if litLen > expectedSize - op then
						fail("output exceeds the declared size")
					end
					buffer.copy(out, op, literals, 0, litLen)
					op += litLen
				else
					if p >= blockEnd then
						fail("truncated sequences header")
					end
					local modes = buffer.readu8(src, p)
					p += 1
					if bit32.band(modes, 3) ~= 0 then
						fail("reserved sequence mode bits are set")
					end
					local function readTable(mode: number, current, kind: string, maxSymbol: number, maxLog: number)
						if mode == 0 then
							return predefinedTable(kind)
						elseif mode == 1 then
							if p >= blockEnd then
								fail("truncated RLE sequence table")
							end
							local symbol = buffer.readu8(src, p)
							p += 1
							if symbol > maxSymbol then
								fail("RLE symbol out of range")
							end
							return rleTable(symbol)
						elseif mode == 2 then
							local counts, log, nextPosition, lastSymbol = readDistribution(src, p, blockEnd, maxSymbol, maxLog)
							p = nextPosition
							return buildFse(counts, lastSymbol, log)
						end
						if current == nil then
							fail("repeated sequence table without a previous one")
						end
						return current
					end
					llTable = readTable(bit32.rshift(modes, 6), llTable, "LL", LL_MAX_SYMBOL, LL_MAX_LOG)
					ofTable = readTable(bit32.band(bit32.rshift(modes, 4), 3), ofTable, "OF", OF_MAX_SYMBOL, OF_MAX_LOG)
					mlTable = readTable(bit32.band(bit32.rshift(modes, 2), 3), mlTable, "ML", ML_MAX_SYMBOL, ML_MAX_LOG)

					local stream = openBackward(src, p, blockEnd - 1)

					local llState = readBackward(stream, llTable.Log)
					local ofState = readBackward(stream, ofTable.Log)
					local mlState = readBackward(stream, mlTable.Log)
					local llSym, llNb, llBase = llTable.Symbol, llTable.NbBits, llTable.Base
					local ofSym, ofNb, ofBase = ofTable.Symbol, ofTable.NbBits, ofTable.Base
					local mlSym, mlNb, mlBase = mlTable.Symbol, mlTable.NbBits, mlTable.Base

					for sequence = 1, seqCount do
						local ofCode = ofSym[ofState + 1]
						local mlCode = mlSym[mlState + 1]
						local llCode = llSym[llState + 1]
						if ofCode > 31 or mlCode > 52 or llCode > 35 then
							fail("sequence code out of range")
						end
						local offsetValue = bit32.lshift(1, ofCode) + readBackward(stream, ofCode)
						local matchLength = ML_BASE[mlCode] + readBackward(stream, ML_BITS[mlCode])
						local literalLength = LL_BASE[llCode] + readBackward(stream, LL_BITS[llCode])

						if sequence < seqCount then
							llState = llBase[llState + 1] + readBackward(stream, llNb[llState + 1])
							mlState = mlBase[mlState + 1] + readBackward(stream, mlNb[mlState + 1])
							ofState = ofBase[ofState + 1] + readBackward(stream, ofNb[ofState + 1])
						end
						if stream.Pos < 0 then
							fail("sequence bit stream overran its data")
						end

						local offset
						if offsetValue > 3 then
							offset = offsetValue - 3
							rep3, rep2, rep1 = rep2, rep1, offset
						elseif literalLength ~= 0 then
							if offsetValue == 1 then
								offset = rep1
							elseif offsetValue == 2 then
								offset = rep2
								rep2, rep1 = rep1, rep2
							else
								offset = rep3
								rep3, rep2, rep1 = rep2, rep1, rep3
							end
						else
							if offsetValue == 1 then
								offset = rep2
								rep2, rep1 = rep1, rep2
							elseif offsetValue == 2 then
								offset = rep3
								rep3, rep2, rep1 = rep2, rep1, rep3
							else
								offset = rep1 - 1
								rep3, rep2, rep1 = rep2, rep1, offset
							end
						end
						if offset <= 0 then
							fail("match offset is zero")
						end

						-- copy literals
						if literalLength > litLen - litPos then
							fail("sequence uses more literals than the block has")
						end
						if literalLength + matchLength > expectedSize - op then
							fail("output exceeds the declared size")
						end
						if literalLength > 0 then
							buffer.copy(out, op, literals, litPos, literalLength)
							litPos += literalLength
							op += literalLength
						end
						-- copy the match (may overlap itself)
						if offset > op - frameStart or (not singleSegment and offset > windowSize) then
							fail("match offset points outside the window")
						end
						local from = op - offset
						local remaining = matchLength
						while remaining > 0 do
							local piece = remaining
							if piece > op - from then
								piece = op - from
							end
							buffer.copy(out, op, out, from, piece)
							op += piece
							remaining -= piece
						end
					end
					if stream.Pos ~= 0 then
						fail("sequence bit stream was not consumed exactly")
					end
					-- trailing literals
					local rest = litLen - litPos
					if rest > expectedSize - op then
						fail("output exceeds the declared size")
					end
					if rest > 0 then
						buffer.copy(out, op, literals, litPos, rest)
						op += rest
					end
				end
				ip = blockEnd
			end
		end

		if hasChecksum then
			if iend - ip < 4 then
				fail("truncated content checksum")
			end
			ip += 4 -- not verified
		end
		if contentSize ~= nil and op - frameStart ~= contentSize then
			fail(string.format("frame declares %d bytes of content but decodes to %d", contentSize, op - frameStart))
		end
	end

	if op ~= expectedSize then
		fail(string.format("size mismatch: declared %d bytes but the data expands to %d", expectedSize, op))
	end
	return out
end

-- Decodes the Zstandard data in src[start, start + length) into a buffer of exactly
-- `expectedSize` bytes. Returns the buffer, or nil + reason.
function Zstd.decode(src: buffer, start: number, length: number, expectedSize: number): (buffer?, string?)
	local ok, result = pcall(decode, src, start, length, expectedSize)
	if ok then
		return result, nil
	end
	if type(result) == "table" and getmetatable(result) == ZstdError then
		return nil, result.message
	end
	error(result, 0) -- a genuine bug: do not disguise it as bad input
end

return Zstd
