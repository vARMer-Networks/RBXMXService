--!nonstrict
-- Decodes the chunks of an RBXM file into a raw, format-level record. No
-- Instances are created and no references are resolved; Binary/Document turns
-- the record into the normalized document the shared loader consumes.
--
-- Chunks: META, SSTR, INST, PROP, PRNT and END are decoded. Any other chunk is
-- skipped with a warning (never interpreted as properties).
--
-- Failure model
--   * Fatal  (Parser.read returns nil, message, category): the file cannot be
--     interpreted at all - bad header, truncated/oversized chunks, failed
--     decompression, malformed INST/PRNT, duplicate classes or referents.
--   * Issue  (raw.Issues): the rest of the file is still usable - unknown
--     chunks, PROP chunks for unknown classes, duplicate/ignored chunks,
--     malformed META/SSTR.
--   * Column (raw.Columns[n].Error / .Unsupported): one property of one class
--     could not be decoded; the instances still load without it and the shared
--     assigner reports it per instance.

local Reader = require(script.Parent.Reader)
local ChunkReader = require(script.Parent.ChunkReader)
local TypeDecoder = require(script.Parent.TypeDecoder)

local Parser = {}

local function addIssue(raw, severity: string, category: string, message: string)
	table.insert(raw.Issues, { Severity = severity, Category = category, Message = message })
end

local function warnTrailing(raw, chunk, reader)
	if not reader:isAtEnd() then
		addIssue(raw, "Warning", "TrailingData", string.format("%s chunk has %d unread trailing byte(s)", chunk.Name, reader:remaining()))
	end
end

-- Runs a chunk decoder whose failure should not abort the whole file.
local function recoverable(raw, chunk, decode)
	local ok, err = pcall(decode)
	if ok then
		return
	end
	if Reader.isError(err) then
		addIssue(raw, "Error", "MalformedChunk", string.format("%s chunk is malformed and was ignored: %s", chunk.Name, err.Message))
		return
	end
	error(err, 0)
end

----------------------------------------------------------------------
-- Chunk decoders
----------------------------------------------------------------------

local function decodeMeta(raw, chunk)
	if raw.Metadata ~= nil then
		addIssue(raw, "Error", "DuplicateChunk", "file has more than one META chunk; the later one was ignored")
		return
	end
	recoverable(raw, chunk, function()
		local reader = chunk.Data
		local count = reader:u32("entry count")
		reader:need(count * 8, "entries")
		local entries, map = {}, {}
		for i = 1, count do
			local key = reader:string("metadata key")
			local value = reader:string("metadata value")
			entries[i] = { Key = key, Value = value }
			map[key] = value
		end
		warnTrailing(raw, chunk, reader)
		raw.Metadata = { Entries = entries, Map = map }
	end)
end

local function decodeSharedStrings(raw, chunk)
	if raw.SharedStrings ~= nil then
		addIssue(raw, "Error", "DuplicateChunk", "file has more than one SSTR chunk; the later one was ignored")
		return
	end
	recoverable(raw, chunk, function()
		local reader = chunk.Data
		local version = reader:u32("version")
		if version ~= 0 then
			Reader.raise("UnsupportedVersion", string.format("unsupported SSTR version %d", version))
		end
		local count = reader:u32("string count")
		reader:need(count * 20, "shared strings") -- 16 byte hash + 4 byte length each
		local strings = table.create(count)
		for i = 1, count do
			reader:skip(16, "shared string hash") -- opaque MD5 of the data; not needed to load
			strings[i] = reader:string("shared string")
		end
		warnTrailing(raw, chunk, reader)
		raw.SharedStrings = strings
	end)
end

local function decodeInstances(raw, chunk, limits)
	local reader = chunk.Data
	local classId = reader:u32("class ID")
	local className = reader:string("class name")
	local format = reader:u8("object format")
	local count = reader:u32("instance count")

	if raw.Classes[classId] ~= nil then
		Reader.raise("InvalidClassId", string.format("INST chunk redefines class ID %d (%s)", classId, className))
	end
	if format ~= 0 and format ~= 1 then
		Reader.raise("InvalidChunk", string.format("INST chunk for %s has unknown object format %d", className, format))
	end
	raw.TotalInstances += count
	if raw.TotalInstances > limits.MaxInstances then
		Reader.raise("LimitExceeded", string.format("file defines more than %d instances", limits.MaxInstances))
	end

	local referents = reader:referents(count, "referents of " .. className)
	local isService = format == 1
	if isService then
		reader:need(count, "service markers")
		for _ = 1, count do
			-- 1 marks a service; Studio also writes 0 (an ordinary instance of a service class)
			if reader:u8() > 1 then
				addIssue(raw, "Warning", "InvalidChunk", string.format("INST chunk for %s has an invalid service marker", className))
				break
			end
		end
	end
	warnTrailing(raw, chunk, reader)

	for _, referent in ipairs(referents) do
		if referent < 0 then
			Reader.raise("InvalidReferent", string.format("INST chunk for %s defines invalid referent %d", className, referent))
		end
		if raw.Seen[referent] then
			Reader.raise("DuplicateReferent", string.format("referent %d is defined more than once (class %s)", referent, className))
		end
		raw.Seen[referent] = true
	end

	raw.Classes[classId] = { Id = classId, Name = className, IsService = isService, Referents = referents, Count = count }
	table.insert(raw.ClassOrder, classId)
end

local function decodeProperty(raw, chunk, limits, registry)
	local reader = chunk.Data
	local classId = reader:u32("class ID")
	local class = raw.Classes[classId]
	if class == nil then
		addIssue(raw, "Error", "InvalidClassId", string.format("PROP chunk refers to class ID %d, which no INST chunk defines (chunk ignored)", classId))
		return
	end
	local name = reader:string("property name")
	local typeId = reader:u8("property type")

	local seen = raw.ColumnIndex[classId]
	if seen == nil then
		seen = {}
		raw.ColumnIndex[classId] = seen
	elseif seen[name] then
		addIssue(raw, "Error", "DuplicateProperty", string.format("class %s has more than one PROP chunk for '%s'; the later one was ignored", class.Name, name))
		return
	end
	seen[name] = true

	raw.TotalProperties += class.Count
	if raw.TotalProperties > limits.MaxProperties then
		Reader.raise("LimitExceeded", string.format("file defines more than %d property values", limits.MaxProperties))
	end

	local entry = registry:get(typeId)
	local column = { ClassId = classId, Name = name, TypeId = typeId, TypeName = entry and entry.Name or nil }
	if entry == nil then
		column.Unsupported = string.format("unknown binary property type %s", TypeDecoder.hex(typeId))
		column.Category = "UnknownPropertyType"
	elseif entry.Decode == nil then
		column.Unsupported = entry.Unsupported
		column.Category = "UnsupportedType"
	else
		local ok, values, errors = pcall(entry.Decode, reader, class.Count)
		if ok then
			column.Values = values
			column.Errors = errors
			if not reader:isAtEnd() then
				addIssue(raw, "Warning", "TrailingData", string.format("PROP %s.%s has %d unread trailing byte(s)", class.Name, name, reader:remaining()))
			end
		elseif Reader.isError(values) then
			column.Error = string.format("malformed %s payload: %s", entry.Name, values.Message)
			column.Category = values.Category
		else
			error(values, 0)
		end
	end
	table.insert(raw.Columns, column)
end

local function decodeParents(raw, chunk)
	if raw.Parents ~= nil then
		addIssue(raw, "Error", "DuplicateChunk", "file has more than one PRNT chunk; the later one was ignored")
		return
	end
	local reader = chunk.Data
	local version = reader:u8("version")
	if version ~= 0 then
		Reader.raise("UnsupportedVersion", string.format("unsupported PRNT version %d", version))
	end
	local count = reader:u32("entry count")
	-- (entries that name unknown or repeated instances are reported by the
	-- document adapter; the arrays below are bounded by the chunk's real size)
	local children = reader:referents(count, "child referents")
	local parents = reader:referents(count, "parent referents")
	warnTrailing(raw, chunk, reader)
	raw.Parents = { Children = children, Parents = parents }
end

----------------------------------------------------------------------
-- Entry point
----------------------------------------------------------------------

local function parse(data, limits, registry)
	if type(data) ~= "string" then
		Reader.raise("InvalidInput", "RBXM data must be a string, got " .. type(data))
	end
	if #data > limits.MaxInputSize then
		Reader.raise("LimitExceeded", string.format("input is %d bytes, which exceeds the limit of %d", #data, limits.MaxInputSize))
	end

	local chunks = ChunkReader.new(buffer.fromstring(data), limits)
	local raw = {
		Header = chunks.Header,
		Chunks = chunks.Chunks,
		Issues = chunks.Issues,
		Metadata = nil,
		SharedStrings = nil,
		Classes = {},
		ClassOrder = {},
		Columns = {},
		ColumnIndex = {},
		Parents = nil,
		UnknownChunks = {},
		Seen = {},
		TotalInstances = 0,
		TotalProperties = 0,
	}

	local chunk = chunks:next()
	while chunk do
		local name = chunk.Name
		if name == "META" then
			decodeMeta(raw, chunk)
		elseif name == "SSTR" then
			decodeSharedStrings(raw, chunk)
		elseif name == "INST" then
			decodeInstances(raw, chunk, limits)
		elseif name == "PROP" then
			decodeProperty(raw, chunk, limits, registry)
		elseif name == "PRNT" then
			decodeParents(raw, chunk)
		elseif name == "END" then
			-- validated by ChunkReader
		else
			local shown = ChunkReader.printable(name)
			table.insert(raw.UnknownChunks, shown)
			if name == "SIGN" then
				addIssue(raw, "Warning", "UnsupportedChunk", "SIGN chunk (script signatures) is ignored")
			else
				addIssue(raw, "Warning", "UnsupportedChunk", string.format("unknown chunk '%s' (%d bytes) was skipped", shown, chunk.UncompressedLength))
			end
		end
		chunk = chunks:next()
	end

	-- Cross-checks against the header.
	if #raw.ClassOrder ~= raw.Header.ClassCount then
		addIssue(raw, "Error", "HeaderMismatch", string.format("header declares %d classes but the file defines %d", raw.Header.ClassCount, #raw.ClassOrder))
	end
	if raw.TotalInstances ~= raw.Header.InstanceCount then
		addIssue(raw, "Error", "HeaderMismatch", string.format("header declares %d instances but the file defines %d", raw.Header.InstanceCount, raw.TotalInstances))
	end
	if raw.Parents == nil and raw.TotalInstances > 0 then
		addIssue(raw, "Error", "MissingChunk", "file has no PRNT chunk; every instance is treated as a root")
	end
	return raw
end

-- Returns the raw record, or nil + message + category for a fatal error.
-- Errors that are not BinaryErrors are real bugs and are re-raised.
function Parser.read(data, limits, registry)
	local ok, result = pcall(parse, data, limits, registry or TypeDecoder.default())
	if ok then
		return result, nil, nil
	end
	if Reader.isError(result) then
		return nil, result.Message, result.Category
	end
	error(result, 0)
end

return Parser
