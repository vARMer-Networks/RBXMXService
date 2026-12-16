--!nonstrict
-- Bounds-checked little-endian reader over a Luau `buffer`, plus the array
-- primitives the RBXM format builds on (byte interleaving, zig-zag integers,
-- rotated floats, accumulated referents).
--
-- A Reader is a *view* (start..limit) over a buffer, so slicing a chunk out of
-- the input never copies it. Positions reported to callers are relative to the
-- start of the view. Every read validates that enough bytes remain and raises
-- a BinaryError (see Reader.isError) instead of reading out of bounds.

local Reader = {}
Reader.__index = Reader

export type Reader = typeof(setmetatable({} :: {
	_buf: buffer,
	_start: number,
	_pos: number,
	_limit: number,
	_label: string,
	_maxString: number,
}, Reader))

-- Errors raised by the binary subsystem are tables so callers can tell them
-- apart from genuine bugs and carry a category into the diagnostics.
local ERROR_MARK = "__vLoaderBinaryError"

local ErrorMT = {}
ErrorMT.__index = ErrorMT
ErrorMT.__tostring = function(self)
	return self.Message
end

function Reader.newError(category: string, message: string)
	return setmetatable({ [ERROR_MARK] = true, Category = category, Message = message }, ErrorMT)
end

function Reader.isError(value: any): boolean
	return type(value) == "table" and rawget(value, ERROR_MARK) == true
end

-- Raises a BinaryError.
function Reader.raise(category: string, message: string)
	error(Reader.newError(category, message), 0)
end

local scratch = buffer.create(8)

function Reader.new(buf: buffer, start: number?, limit: number?, label: string?, maxString: number?): Reader
	local first = start or 0
	local last = limit or buffer.len(buf)
	assert(first >= 0 and last <= buffer.len(buf) and first <= last, "invalid reader bounds")
	return setmetatable({
		_buf = buf,
		_start = first,
		_pos = first,
		_limit = last,
		_label = label or "data",
		_maxString = maxString or math.huge,
	}, Reader)
end

function Reader.fromString(data: string, label: string?, maxString: number?): Reader
	return Reader.new(buffer.fromstring(data), nil, nil, label, maxString)
end

function Reader:label(): string
	return self._label
end

function Reader:position(): number
	return self._pos - self._start
end

function Reader:length(): number
	return self._limit - self._start
end

function Reader:remaining(): number
	return self._limit - self._pos
end

function Reader:isAtEnd(): boolean
	return self._pos >= self._limit
end

function Reader:buffer(): buffer
	return self._buf
end

-- Absolute offset in the underlying buffer of the next unread byte.
function Reader:absolutePosition(): number
	return self._pos
end

local function truncated(self: Reader, needed: number, what: string?)
	Reader.raise("Truncated", string.format(
		"%s: unexpected end of data%s (needed %d byte%s at offset %d, %d remaining)",
		self._label, what and (" while reading " .. what) or "", needed, needed == 1 and "" or "s",
		self._pos - self._start, self._limit - self._pos))
end

-- Ensures `count` more bytes are available.
function Reader:need(count: number, what: string?)
	if count < 0 or count ~= count or count > self._limit - self._pos then
		truncated(self, count, what)
	end
end

function Reader:skip(count: number, what: string?)
	self:need(count, what)
	self._pos += count
end

function Reader:seek(position: number)
	if position < 0 or position > self:length() then
		Reader.raise("Truncated", string.format("%s: cannot seek to offset %d (length %d)", self._label, position, self:length()))
	end
	self._pos = self._start + position
end

-- The fixed-size reads check the bound inline (these are called for every
-- field of every chunk, so a separate `need` call per read is measurable).
function Reader:u8(what: string?): number
	local pos = self._pos
	if pos >= self._limit then
		truncated(self, 1, what)
	end
	self._pos = pos + 1
	return buffer.readu8(self._buf, pos)
end

function Reader:u16(what: string?): number
	local pos = self._pos
	if self._limit - pos < 2 then
		truncated(self, 2, what)
	end
	self._pos = pos + 2
	return buffer.readu16(self._buf, pos)
end

function Reader:i16(what: string?): number
	local pos = self._pos
	if self._limit - pos < 2 then
		truncated(self, 2, what)
	end
	self._pos = pos + 2
	return buffer.readi16(self._buf, pos)
end

function Reader:u32(what: string?): number
	local pos = self._pos
	if self._limit - pos < 4 then
		truncated(self, 4, what)
	end
	self._pos = pos + 4
	return buffer.readu32(self._buf, pos)
end

function Reader:i32(what: string?): number
	local pos = self._pos
	if self._limit - pos < 4 then
		truncated(self, 4, what)
	end
	self._pos = pos + 4
	return buffer.readi32(self._buf, pos)
end

function Reader:f32(what: string?): number
	local pos = self._pos
	if self._limit - pos < 4 then
		truncated(self, 4, what)
	end
	self._pos = pos + 4
	return buffer.readf32(self._buf, pos)
end

function Reader:f64(what: string?): number
	local pos = self._pos
	if self._limit - pos < 8 then
		truncated(self, 8, what)
	end
	self._pos = pos + 8
	return buffer.readf64(self._buf, pos)
end

-- Raw bytes as a Lua string.
function Reader:bytes(count: number, what: string?): string
	local pos = self._pos
	if count < 0 or count ~= count or count > self._limit - pos then
		truncated(self, count, what)
	end
	self._pos = pos + count
	return buffer.readstring(self._buf, pos, count)
end

-- u32 length-prefixed string. The length is validated against both the
-- configured string limit and the bytes that actually remain *before* any
-- allocation happens.
function Reader:string(what: string?): string
	local pos = self._pos
	if self._limit - pos < 4 then
		truncated(self, 4, what and (what .. " length") or "string length")
	end
	local length = buffer.readu32(self._buf, pos)
	if length > self._maxString then
		Reader.raise("LimitExceeded", string.format("%s: string of %d bytes exceeds the limit of %d bytes", self._label, length, self._maxString))
	end
	local first = pos + 4
	if length > self._limit - first then
		self._pos = first
		truncated(self, length, what or "string")
	end
	self._pos = first + length
	return buffer.readstring(self._buf, first, length)
end

-- Consumes the next `count` bytes as a new Reader view (no copy).
function Reader:slice(count: number, label: string?): Reader
	self:need(count, "slice")
	local view = Reader.new(self._buf, self._pos, self._pos + count, label or self._label, self._maxString)
	self._pos += count
	return view
end

----------------------------------------------------------------------
-- Array primitives
----------------------------------------------------------------------

-- Bytes of an interleaved array of `count` values of `width` bytes: byte j of
-- value i is stored at (j * count + i). Values are big-endian.
local function interleaved(self: Reader, count: number, width: number, what: string?): number
	local total = count * width
	self:need(total, what)
	local base = self._pos
	self._pos = base + total
	return base
end

-- Big-endian unsigned 32-bit integers (Enum, BrickColor, SharedString indices).
function Reader:interleavedU32(count: number, what: string?): {number}
	local base = interleaved(self, count, 4, what)
	local buf = self._buf
	local out = table.create(count)
	for i = 0, count - 1 do
		out[i + 1] = buffer.readu8(buf, base + i) * 16777216
			+ buffer.readu8(buf, base + count + i) * 65536
			+ buffer.readu8(buf, base + 2 * count + i) * 256
			+ buffer.readu8(buf, base + 3 * count + i)
	end
	return out
end

-- Zig-zag transformed signed 32-bit integers (Int32, UDim offsets, ...).
-- (One pass: no intermediate array of raw words.)
function Reader:interleavedI32(count: number, what: string?): {number}
	local base = interleaved(self, count, 4, what)
	local buf = self._buf
	local out = table.create(count)
	for i = 0, count - 1 do
		local v = buffer.readu8(buf, base + i) * 16777216
			+ buffer.readu8(buf, base + count + i) * 65536
			+ buffer.readu8(buf, base + 2 * count + i) * 256
			+ buffer.readu8(buf, base + 3 * count + i)
		local half = bit32.rshift(v, 1)
		out[i + 1] = (v % 2 == 1) and (-half - 1) or half
	end
	return out
end

-- Referent arrays: zig-zag integers that are accumulated (delta encoded).
function Reader:referents(count: number, what: string?): {number}
	local values = self:interleavedI32(count, what or "referents")
	local last = 0
	for i = 1, count do
		last += values[i]
		values[i] = last
	end
	return values
end

-- "Roblox float format": the sign bit is stored last, i.e. the 32 bits are
-- rotated left by one. Un-rotate, then reinterpret as an IEEE-754 float.
-- (One pass: no intermediate array of raw words.)
function Reader:interleavedF32(count: number, what: string?): {number}
	local base = interleaved(self, count, 4, what)
	local buf = self._buf
	local out = table.create(count)
	for i = 0, count - 1 do
		local v = buffer.readu8(buf, base + i) * 16777216
			+ buffer.readu8(buf, base + count + i) * 65536
			+ buffer.readu8(buf, base + 2 * count + i) * 256
			+ buffer.readu8(buf, base + 3 * count + i)
		buffer.writeu32(scratch, 0, bit32.bor(bit32.rshift(v, 1), bit32.lshift(bit32.band(v, 1), 31)))
		out[i + 1] = buffer.readf32(scratch, 0)
	end
	return out
end

local TWO_POW_53 = 9007199254740992

-- Zig-zag transformed signed 64-bit integers. Luau numbers are doubles, so a
-- value whose magnitude exceeds 2^53 cannot be represented exactly; those are
-- reported per value (second return: index -> message) instead of rounded.
function Reader:interleavedI64(count: number, what: string?): ({number}, {[number]: string}?)
	local base = interleaved(self, count, 8, what)
	local buf = self._buf
	local out = table.create(count)
	local errors: {[number]: string}? = nil
	for i = 0, count - 1 do
		local hi = buffer.readu8(buf, base + i) * 16777216
			+ buffer.readu8(buf, base + count + i) * 65536
			+ buffer.readu8(buf, base + 2 * count + i) * 256
			+ buffer.readu8(buf, base + 3 * count + i)
		local lo = buffer.readu8(buf, base + 4 * count + i) * 16777216
			+ buffer.readu8(buf, base + 5 * count + i) * 65536
			+ buffer.readu8(buf, base + 6 * count + i) * 256
			+ buffer.readu8(buf, base + 7 * count + i)
		local odd = lo % 2 == 1
		local hiHalf = bit32.rshift(hi, 1)
		local loHalf = bit32.bor(bit32.rshift(lo, 1), bit32.lshift(bit32.band(hi, 1), 31))
		local half = hiHalf * 4294967296 + loHalf
		if half >= TWO_POW_53 then
			errors = errors or {}
			errors[i + 1] = "64-bit integer is outside the range (+/-2^53) that Luau numbers represent exactly"
		else
			out[i + 1] = odd and (-half - 1) or half
		end
	end
	return out, errors
end

return Reader
