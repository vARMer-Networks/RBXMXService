--!nonstrict
-- Reads the RBXM file header and walks the chunk sequence, decompressing each
-- chunk. It knows the framing only; what a chunk *means* is decided by Parser.
--
--   header (32 bytes): "<roblox!" | 89 FF 0D 0A 1A 0A | u16 version | i32 classes | i32 instances | 8 reserved
--   chunk  (16 bytes): name[4] | u32 compressedLength | u32 uncompressedLength | u32 reserved | data
--
-- compressedLength == 0 means the data is stored as-is (uncompressedLength
-- bytes); otherwise it is an LZ4 block or a Zstandard frame. The END chunk is never
-- compressed. Structural damage raises a BinaryError (see Reader.isError).

local Reader = require(script.Parent.Reader)
local Compression = require(script.Parent.Compression)

local ChunkReader = {}
ChunkReader.__index = ChunkReader

local MAGIC = "<roblox!"
local SIGNATURE = "\137\255\13\10\26\10"
local HEADER_SIZE = 32
local CHUNK_HEADER_SIZE = 16
local END_MAGIC = "</roblox>"

-- True when `data` starts with the RBXM magic number (used for format detection).
function ChunkReader.hasMagic(data: string): boolean
	return string.sub(data, 1, #MAGIC) == MAGIC
end

-- Names every file uses, so the common case needs no string processing.
local KNOWN_NAMES = {
	["META"] = "META", ["SSTR"] = "SSTR", ["INST"] = "INST", ["PROP"] = "PROP", ["PRNT"] = "PRNT", ["END\0"] = "END",
}
local KNOWN_LABELS = {
	META = "META chunk", SSTR = "SSTR chunk", INST = "INST chunk", PROP = "PROP chunk", PRNT = "PRNT chunk", END = "END chunk",
}

-- Printable form of a 4-byte chunk name, for messages.
function ChunkReader.printable(name: string): string
	return (string.gsub(name, "[^%w_ %-]", function(char)
		return string.format("\\x%02X", string.byte(char))
	end))
end

local function issue(self, severity: string, category: string, message: string)
	table.insert(self.Issues, { Severity = severity, Category = category, Message = message })
end

-- Reads and validates the header. `limits` is a resolved Limits table.
function ChunkReader.new(buf: buffer, limits)
	local length = buffer.len(buf)
	if length < HEADER_SIZE then
		Reader.raise("InvalidHeader", string.format("not an RBXM file: %d bytes is too small for the %d byte header", length, HEADER_SIZE))
	end
	local reader = Reader.new(buf, 0, length, "file header", limits.MaxStringSize)
	local self = setmetatable({
		Issues = {},
		Chunks = {},
		_reader = reader,
		_limits = limits,
		_count = 0,
		_decompressed = 0,
		_done = false,
	}, ChunkReader)

	if reader:bytes(#MAGIC) ~= MAGIC then
		Reader.raise("InvalidHeader", "not an RBXM file: bad magic number (expected '<roblox!')")
	end
	if reader:bytes(#SIGNATURE) ~= SIGNATURE then
		Reader.raise("InvalidHeader", "invalid RBXM header: bad signature bytes (the file was probably corrupted or transferred in text mode)")
	end
	local version = reader:u16("version")
	if version ~= 0 then
		Reader.raise("UnsupportedVersion", string.format("unsupported RBXM version %d (only version 0 is supported)", version))
	end
	local classCount = reader:i32("class count")
	local instanceCount = reader:i32("instance count")
	if classCount < 0 then
		Reader.raise("InvalidHeader", "invalid RBXM header: negative class count " .. classCount)
	end
	if instanceCount < 0 then
		Reader.raise("InvalidHeader", "invalid RBXM header: negative instance count " .. instanceCount)
	end
	if instanceCount > limits.MaxInstances then
		Reader.raise("LimitExceeded", string.format("header declares %d instances, which exceeds the limit of %d", instanceCount, limits.MaxInstances))
	end
	if classCount > limits.MaxChunks then
		Reader.raise("LimitExceeded", string.format("header declares %d classes, which exceeds the chunk limit of %d", classCount, limits.MaxChunks))
	end
	local reserved = reader:bytes(8, "reserved header bytes")
	if reserved ~= string.rep("\0", 8) then
		issue(self, "Warning", "InvalidHeader", "reserved header bytes are not zero")
	end
	self.Header = { Version = version, ClassCount = classCount, InstanceCount = instanceCount }
	return self
end

-- Returns the next chunk, or nil once the END chunk has been returned.
-- A chunk is { Name, Data (Reader over the decompressed bytes), Compression,
-- CompressedLength, UncompressedLength, Offset }.
function ChunkReader:next()
	if self._done then
		return nil
	end
	local reader, limits = self._reader, self._limits
	if reader:isAtEnd() then
		Reader.raise("Truncated", "file ended before the END chunk (the file is truncated)")
	end

	self._count += 1
	if self._count > limits.MaxChunks then
		Reader.raise("LimitExceeded", string.format("file has more than %d chunks", limits.MaxChunks))
	end

	local offset = reader:position()
	if reader:remaining() < CHUNK_HEADER_SIZE then
		Reader.raise("Truncated", string.format("truncated chunk header at offset %d (%d bytes remain, %d needed)", offset, reader:remaining(), CHUNK_HEADER_SIZE))
	end
	-- The 16 bytes are known to be there: read the fields directly, advance once.
	local source, at = reader:buffer(), reader:absolutePosition()
	local rawName = buffer.readstring(source, at, 4)
	local compressedLength = buffer.readu32(source, at + 4)
	local uncompressedLength = buffer.readu32(source, at + 8)
	local reserved = buffer.readu32(source, at + 12)
	reader:skip(CHUNK_HEADER_SIZE)
	local name = KNOWN_NAMES[rawName] or string.gsub(rawName, "\0+$", "")
	local label = KNOWN_LABELS[name]
	local shown = label and name or ChunkReader.printable(name)
	label = label or (shown .. " chunk")
	if reserved ~= 0 then
		issue(self, "Warning", "InvalidChunk", string.format("chunk '%s' has a non-zero reserved field", shown))
	end

	if uncompressedLength > limits.MaxChunkSize then
		Reader.raise("LimitExceeded", string.format("chunk '%s' declares %d bytes, which exceeds the chunk size limit of %d", shown, uncompressedLength, limits.MaxChunkSize))
	end
	self._decompressed += uncompressedLength
	if self._decompressed > limits.MaxDecompressedSize then
		Reader.raise("LimitExceeded", string.format("chunks declare more than %d bytes in total after decompression", limits.MaxDecompressedSize))
	end

	local stored = compressedLength == 0 and uncompressedLength or compressedLength
	if stored > reader:remaining() then
		Reader.raise("InvalidChunk", string.format(
			"invalid length in chunk '%s': it declares %d bytes of data but only %d remain in the file",
			shown, stored, reader:remaining()))
	end

	local data, method
	if compressedLength == 0 then
		method = "none"
		data = reader:slice(uncompressedLength, label)
	else
		if name == "END" then
			Reader.raise("InvalidChunk", "the END chunk must not be compressed")
		end
		local start = reader:absolutePosition()
		local isZstd = Compression.isZstd(reader:buffer(), start, compressedLength)
		local out, err, category = Compression.decompress(reader:buffer(), start, compressedLength, uncompressedLength)
		reader:skip(compressedLength)
		if not out then
			Reader.raise(category or "Decompression", string.format("chunk '%s': %s", shown, err or "decompression failed"))
		end
		method = isZstd and "zstd" or "lz4"
		data = Reader.new(out, 0, uncompressedLength, label, limits.MaxStringSize)
	end

	local chunk = {
		Name = name,
		Data = data,
		Compression = method,
		CompressedLength = compressedLength,
		UncompressedLength = uncompressedLength,
		Offset = offset,
	}
	table.insert(self.Chunks, {
		Name = name, Compression = method, CompressedLength = compressedLength,
		UncompressedLength = uncompressedLength, Offset = offset,
	})

	if name == "END" then
		self._done = true
		if data:bytes(data:length()) ~= END_MAGIC then
			Reader.raise("InvalidChunk", "the END chunk does not contain '</roblox>'")
		end
		if not reader:isAtEnd() then
			issue(self, "Warning", "TrailingData", string.format("%d byte(s) after the END chunk were ignored", reader:remaining()))
		end
		data:seek(0)
	end
	return chunk
end

return ChunkReader
